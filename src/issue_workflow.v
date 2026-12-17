module main

import gsadv { EditSession, Repository }
import json2
import os

fn start_issue_workflow(api Repository, cmd string, input string, ctx string, batch bool) !string {
	s := api.discussion_source(input, .issues)!
	evidence := api.source_text(s, false)!
	prompt := render(match cmd {
		'issue-fix' { prompt_issue_fix }
		'issue-review' { prompt_issue_review }
		else { prompt_issue_related }
	}, {
		'repo':     api.repo
		'cli':      api.cli()
		'project':  api.url()
		'url':      s.url
		'ctx':      ctx
		'evidence': evidence
	})
	return gsadv.start_edit(api, s.url, cmd, evidence, review_prompt(prompt, batch))
}

fn resume_implementation(dir string, session EditSession, run_ai bool, resume string) ! {
	if run_ai {
		verify_implementation_checkout(session)!
		add_dir := if session.kind == 'follow-up' && session.target != '' { os.dir(session.target.all_before_last('#item=')) } else { '' }
		ask_ai(dir, false, true, '', add_dir, resume) or { return ai_error(dir, err.msg()) }
		if session.worktree == '' && session.isolation.kind != 'pmai-box' { record_tui_change('git') }
	}
	report := implementation_summary(dir)!
	view_text(report, .markdown)!
}

fn implementation_summary(dir string) !string {
	path := os.join_path(dir, 'reply.txt')
	report := os.read_file(path)!
	if report.trim_space() == '' { return ai_error(dir, 'empty implementation summary') }
	println('Implementation summary saved in ${path}')
	return report
}

fn verify_implementation_checkout(session EditSession) ! {
	if session.isolation.kind == 'pmai-box' {
		if session.kind == 'issue-fix' {
			verify_issue_checkout_at(gsadv.repository_location(session.repo, session.provider, session.host)!, session.isolation.project)!
		}
		return
	}
	if session.kind == 'follow-up' {
		checkout := if session.worktree == '' { session.id } else { session.worktree }
		root := gsadv.git_checkout_root() or { return error('run follow-up in the saved checkout at ${checkout}') }
		if os.real_path(root) != os.real_path(checkout) {
			return error('run follow-up in the saved checkout at ${checkout}')
		}
	} else {
		verify_issue_checkout(gsadv.repository_location(session.repo, session.provider, session.host)!)!
	}
}

fn verify_issue_checkout(api Repository) ! {
	return verify_issue_checkout_at(api, os.getwd())
}

fn verify_issue_checkout_at(api Repository, checkout string) ! {
	api.checkout_remote(checkout) or { return error('Run issue-fix in a checkout with a remote for ${api.url()}') }
}

struct RelatedIssueComment {
	url string
	body string
}

struct RelatedIssues {
	summary string
	comments []RelatedIssueComment
}

fn prepare_related_issues(dir string, session EditSession, run_ai bool, resume string) !RelatedIssues {
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	plan_path := os.join_path(dir, 'related.json')
	if !os.is_file(plan_path) {
		if run_ai {
			ask_ai(dir, false, false, '', '', resume) or { return ai_error(dir, err.msg()) }
		}
		mut reply := os.read_file(os.join_path(dir, 'reply.txt'))!.trim_space()
		if reply.starts_with('```') && reply.ends_with('```') {
			reply = reply.all_after_first('\n').trim_string_right('```').trim_space()
		}
		plan := json2.decode[RelatedIssues](reply) or { return ai_error(dir, 'invalid related-issue reply: ${err}') }
		if plan.summary.trim_space() == '' { return ai_error(dir, 'related-issue reply has no summary') }
		mut urls := map[string]bool{}
		for draft in plan.comments {
			target := api.source(draft.url) or { return ai_error(dir, 'invalid comment target: ${err}') }
			if target.kind != 'issues' || draft.body.trim_space() == '' || target.url.to_lower() in urls {
				return ai_error(dir, 'invalid or duplicate issue comment for ${draft.url}')
			}
			urls[target.url.to_lower()] = true
		}
		os.write_file(plan_path, json2.encode(plan))!
	}
	return json2.decode[RelatedIssues](os.read_file(plan_path)!)
}

fn resume_related_issues(dir string, session EditSession, run_ai bool, resume string) ! {
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	plan := prepare_related_issues(dir, session, run_ai, resume)!
	println(plan.summary)
	for i, draft in plan.comments {
		path, child := related_comment_session(api, dir, i, draft)!
		println('\nDraft for ${child.id}')
		resume_comment(path, child, false, '')!
	}
}

fn related_comment_session(api Repository, dir string, index int, draft RelatedIssueComment) !(string, EditSession) {
	target := api.discussion_source(draft.url, .issues)!
	path := os.join_path(dir, 'comment-${index + 1}')
	os.mkdir_all(path, mode: 0o700)!
	child := EditSession{repo: api.repo, id: target.url, kind: 'comment', provider: api.provider, host: api.host}
	metadata := os.join_path(path, 'session.json')
	if !os.exists(metadata) {
		os.write_file(os.join_path(path, 'original.md'), draft.body)!
		os.write_file(metadata, json2.encode(child))!
	}
	return path, child
}
