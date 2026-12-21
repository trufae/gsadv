module main

import gsadv
import json2
import os

// Compile as a separate consumer. No application sources, prompts or TTY.
const github_stub = r'#!/bin/sh
case "$*" in
  *security-advisories/GHSA-test*)
    printf "summary: Example\nseverity: high\n---\nBody\n" ;;
  *security-advisories*)
    printf "GHSA-test\tdraft\t-\thigh\tExample\tabcdef1234\thttps://github.com/org/project/issues/7\t\t1.2\tparser: < 1.2\n" ;;
  *releases*) printf "v1.2\treleased\n" ;;
  *"repos/org/project/issues/8 --jq"*) printf "https://github.com/org/project/pull/8\n" ;;
  *"POST repos/org/project/issues/8/comments"*) printf "https://github.com/org/project/pull/8#issuecomment-1\n" ;;
  *"PATCH repos/org/project/pulls/8"*) printf "8\n" ;;
  *"issues?state=open"*)
    printf "https://github.com/org/project/issues/7\t7\tissue\topen\tExample\t3\t2026-01-02\talice\n"
    printf "https://github.com/org/project/pull/8\t8\tPR\topen\tPatch\t0\t2026-01-03\tbob\n" ;;
  *) echo "unexpected request $*" >&2; exit 1 ;;
esac
'

fn test_standalone_repository_api() ! {
	dir := gsadv.create_temp_dir('gsadv-api-')!
	mut previous := map[string]?string{}
	for name in ['PATH', 'XDG_STATE_HOME', 'XDG_CACHE_HOME'] {
		previous[name] = os.getenv_opt(name)
		os.setenv(name, dir, true)
	}
	defer {
		for name, old in previous {
			if value := old { os.setenv(name, value, true) } else { os.unsetenv(name) }
		}
		os.rmdir_all(dir) or {}
	}
	stub := os.join_path(dir, 'gh')
	os.write_file(stub, github_stub)!
	os.chmod(stub, 0o700)!
	repo := gsadv.repository_location('org/project', 'github', '')!
	repo.set_mark('GHSA-test', 'important', 'check release')!
	items := repo.advisories(with_marks: true, with_releases: true)!
	assert items.len == 1
	assert items[0].release == 'released'
	assert (items[0].mark or { return error('missing mark') }).kind == 'important'
	assert !json2.encode(items).contains('"references"')
	links := gsadv.advisory_links(items)
	assert links.find('abcdef123456') == 0
	assert links.find('https://github.com/org/project/issues/7') == 0
	advisory := repo.advisory(items[0].id)!
	assert advisory.description == 'Body'
	assert gsadv.parse_advisory(gsadv.advisory_text(advisory))! == advisory

	query := gsadv.IssueQuery{kind: .issues, state: 'opened'}
	issues := repo.tracker(query)!
	assert issues.len == 1 && issues[0].number == 7 && issues[0].author == 'alice'
	page, more := repo.tracker_page(query, 1)!
	assert !more && page == issues
	if _ := repo.tracker(gsadv.IssueQuery{state: 'merged'}) { assert false }
	other := gsadv.repository_location('org/other', 'github', '')!
	target := other.discussion_source('7', .issues)!
	if _ := repo.comment(target, 'wrong project') {
		assert false, 'accepted a source from another repository'
	} else {
		assert err.msg().contains('does not belong')
	}
	if _ := repo.close_tracker(target, '') {
		assert false, 'closed an issue from another repository'
	} else {
		assert err.msg().contains('does not belong')
	}
	if _ := repo.close_tracker(repo.source('abcdef')!, 'No comment on commits') {
		assert false, 'closed a commit'
	} else {
		assert err.msg().contains('expected an issue or PR/MR')
	}
	if _ := repo.close_tracker(repo.discussion_source('8', .issues)!, 'Wrong type') {
		assert false, 'accepted a PR as an issue'
	} else {
		assert err.msg().contains('https://github.com/org/project/pull/8')
	}
	repo.close_tracker(repo.discussion_source('8', .pulls)!, 'Thanks for the patch.')!
	check_delivery(repo, query)!
	check_draft(repo, dir, issues[0].url)!
}

fn check_delivery(repo gsadv.Repository, query gsadv.IssueQuery) ! {
	// Failed delivery must leave the baseline uncommitted.
	mut rejected := false
	repo.watch_tracker(query, 'test', true, false, fn (events []gsadv.TrackerEvent) ! {
		assert events.len == 1
		return error('consumer unavailable')
	}) or { rejected = err.msg() == 'consumer unavailable' }
	assert rejected
	repo.watch_tracker(query, 'test', true, false, fn (events []gsadv.TrackerEvent) ! {
		assert events.len == 1 && events[0].event == 'new'
		assert events[0].item.number == 7
	})!
	repo.watch_tracker(query, 'test', true, false, fn (events []gsadv.TrackerEvent) ! {
		assert events.len == 0
	})!
}

fn check_draft(repo gsadv.Repository, dir string, url string) ! {
	session := gsadv.EditSession{kind: 'issue-review', repo: repo.repo, id: url}
	gsadv.save_review_draft(gsadv.review_draft_path(dir, session)!, url, 'First version')!
	first := repo.review_drafts()![0]
	repo.edit_draft(first.id, first.updated, 'Revised')!
	if _ := repo.submit_draft(first.id, first.updated) {
		assert false, 'submitted a stale selection'
	} else {
		assert err.msg().contains('Draft changed.')
	}
	latest := repo.review_drafts()![0]
	assert latest.id == first.id && latest.updated > first.updated
	assert repo.review_draft(latest.id, latest.updated)!.body == 'Revised'
	repo.discard_draft(latest.id, latest.updated)!
	assert repo.review_drafts()!.len == 0
}

const gitlab_merge_stub = '#!/bin/sh
case "$*" in
  *"--method PUT"*"/merge_requests/8/merge"*)
    for file; do :; done
    cat "$file" > "$MERGE_PAYLOAD"
    printf "{\\"state\\":\\"%s\\"}" "$MERGE_STATE" ;;
  *"/merge_requests/8") printf "{\\"sha\\":\\"abc123\\",\\"target_branch\\":\\"main\\"}" ;;
  *) echo "unexpected request $*" >&2; exit 1 ;;
esac
'

fn test_gitlab_squash_merge_pins_the_confirmed_head() ! {
	dir := gsadv.create_temp_dir('gsadv-merge-')!
	old_path := os.getenv('PATH')
	payload := os.join_path(dir, 'payload.json')
	os.setenv('PATH', dir + os.path_delimiter + old_path, true)
	os.setenv('MERGE_PAYLOAD', payload, true)
	defer {
		os.setenv('PATH', old_path, true)
		os.unsetenv('MERGE_PAYLOAD')
		os.unsetenv('MERGE_STATE')
		os.rmdir_all(dir) or {}
	}
	stub := os.join_path(dir, 'glab')
	os.write_file(stub, gitlab_merge_stub)!
	os.chmod(stub, 0o700)!
	repo := gsadv.repository_location('org/project', 'gitlab', '')!
	source := repo.discussion_source('8', .pulls)!
	target := repo.merge_target(source)!
	assert target.head == 'abc123' && target.base == 'main'
	if _ := repo.merge_pr(source, .rebase, target.head) { assert false, 'accepted a rebase merge on GitLab' }
	if _ := repo.merge_target(repo.discussion_source('8', .issues)!) { assert false, 'accepted an issue' }
	assert !os.exists(payload)
	os.setenv('MERGE_STATE', 'merged', true)
	repo.merge_pr(source, .squash, target.head)!
	assert os.read_file(payload)! == '{"squash":true,"sha":"abc123"}'
	os.setenv('MERGE_STATE', 'opened', true)
	if _ := repo.merge_pr(source, .squash, target.head) { assert false, 'reported an unconfirmed merge' }
}
