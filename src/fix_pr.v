module main

import gsadv { AgentRun, EditSession }
import os

fn has_fix_tag(subject string) bool {
	return ['##crash', '##sandbox', '##security', '##vuln'].any(subject.ends_with(' ' + it))
}

// Older conversations can suggest just a subject in inline Markdown. Keep a
// usable draft in the summary without inventing test results or staging files.
fn fix_message_fallback(reply string, id string) string {
	ack := '* OSS-SCAN - ${id}'
	lines := reply.split_into_lines()
	mut subject := 'Fix issue reported in ${id} ##vuln'
	for i, line in lines {
		for part in line.split('`') {
			candidate := part.trim_space()
			if !has_fix_tag(candidate) { continue }
			if i + 2 < lines.len && lines[i + 1].trim_space() == '' && lines[i + 2].trim_space() == ack {
				return ''
			}
			if candidate.starts_with('Fix ') { subject = candidate }
		}
	}
	return '\n\nSuggested commit message (review and add verification results before use)\n\n```\n${subject}\n\n${ack}\n```'
}

// A confirmed finding can still have unverified edits. Keep the report and a
// retryable failure in that case, without starting publication.
fn finish_fix_pr(session EditSession, run AgentRun, reply string) !(string, string) {
	head := gsadv.local_commit_sha('HEAD') or { '' }
	if head != '' && head == run.base_commit {
		mut status := 'The agent left no new fix commit in ${run.cwd}. gsadv skipped publication.'
		if run.permission_denials > 0 {
			calls := if run.permission_denials == 1 { '1 tool call' } else { '${run.permission_denials} tool calls' }
			status += '\nClaude denied ${calls}. Check permissions before continuing the saved conversation.'
		}
		mut failure := status
		for line in reply.split_into_lines() {
			detail := line.trim('*_` ')
			if detail.starts_with('Commit blocked:') {
				failure += '\n' + clip_line(detail, 240)
				break
			}
		}
		draft := fix_message_fallback(reply, session.pr_report_id)
		return '${reply}${draft}\n\n${status}\n', failure + '\nReview the suggested commit message in the fix summary.'
	}
	url := open_fix_pr(session, run, head) or {
		if err.code() == 130 { return err }
		failure := 'Could not open PR/MR: ${err}'
		return '${reply}\n\n${failure}\n', failure
	}
	println('PR/MR: ${url}')
	return '${reply}\n\nPR/MR: ${url}\n', ''
}

// Inspect the commit itself. The summary can contain a proposed commit message
// even when the agent could not verify or commit the change.
fn fix_commit(session EditSession, run AgentRun, head string) !(string, string) {
	if head == '' { return error('No fix commit in ${run.cwd}') }
	if !gsadv.is_full_commit_sha(run.base_commit)
		|| pr_merge_git('rev-list', '--parents', '-1', head)! != '${head} ${run.base_commit}' {
		return error('Expected one fix commit on top of the starting revision in ${run.cwd}')
	}
	message := pr_merge_git('log', '-1', '--no-show-signature', '--format=%B', head, '--')!
	lines := message.split_into_lines()
	if lines.len < 3 || lines[1] != '' || lines[2] != '* OSS-SCAN - ${session.pr_report_id}' {
		return error('Commit ${head} does not reference ${session.pr_report_id} on the third line')
	}
	if !has_fix_tag(lines[0]) {
		return error('Missing fix tag in the subject of commit ${head}')
	}
	root := os.dir(gsadv.settings_path()) + os.path_separator
	finding := os.dir(session.id) + os.path_separator
	files := pr_merge_git('diff', '--name-only', '--no-relative', '--no-renames', '-z', run.base_commit, head, '--')!
	if files == '' { return error('The fix commit is empty') }
	for file in files.split('\x00').filter(it != '') {
		if os.file_name(file) in ['REPORT.md', 'RESULT.md', 'ADVISORY.md', 'WIP.txt', 'SIMILAR.md']
			|| (finding != root && finding.starts_with(root) && (root + file).starts_with(finding)) {
			return error('Commit ${head} includes a report file: ${file}')
		}
	}
	return lines[0], lines[2..].join('\n')
}

// Only publish a single change relative to the forge's default branch. The
// checkout can be behind it, but must not contribute other unpublished commits.
fn fix_pr_base(remote string, branch string, start string) !string {
	refs := pr_merge_git('ls-remote', '--symref', '--', remote, 'HEAD', 'refs/heads/${branch}')!
	mut base, mut tip := '', ''
	for line in refs.split_into_lines() {
		if line.ends_with('\trefs/heads/${branch}') {
			return error('Branch ${branch} already exists on ${remote}. Check for an existing PR/MR.')
		}
		if !line.ends_with('\tHEAD') { continue }
		if line.starts_with('ref: refs/heads/') {
			base = line.all_before('\t').all_after_first('ref: refs/heads/')
		} else {
			tip = line.all_before('\t')
		}
	}
	if base == '' || !gsadv.is_full_commit_sha(tip) || base == branch {
		return error('Could not determine the default branch on ${remote}')
	}
	if tip != start {
		if gsadv.local_commit_sha(tip) == none { pr_merge_git(...pr_fetch_args(remote, tip))! }
		if os.exec(['git', 'merge-base', '--is-ancestor', start, tip]).exit_code != 0 {
			return error('The starting revision contains commits outside ${remote}/${base}. The fix remains local.')
		}
	}
	return base
}

fn open_fix_pr(session EditSession, run AgentRun, head string) !string {
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	title, body := fix_commit(session, run, head)!
	remote := api.fix_push_remote(run.cwd)!
	branch := 'gsadv/fix-${session.pr_report_id.to_lower()}'
	base := fix_pr_base(remote, branch, run.base_commit)!
	if run.detached && stop_requested(run, gsadv.agent_run_dir(run.id)!) {
		return error_with_code('Fix interrupted before pushing', 130)
	}
	// Push the checked SHA to a dedicated ref, never the current branch or tags.
	pr_merge_git('push', '--no-follow-tags', '--recurse-submodules=no', '--', remote, '${head}:refs/heads/${branch}')!
	if run.detached && stop_requested(run, gsadv.agent_run_dir(run.id)!) {
		return error_with_code('Fix interrupted after pushing ${branch} to ${remote}', 130)
	}
	url := api.create_fix_pr(base, branch, title, body) or {
		return error('Pushed ${branch} to ${remote}, but PR/MR creation against ${base} failed: ${err}')
	}
	request := api.discussion_source(url, .pulls) or {
		return error('Pushed ${branch} to ${remote}, but the forge returned no valid PR/MR URL. Check ${api.url()}.')
	}
	if run.detached {
		gsadv.write_private_file(os.join_path(run.recovery, 'posted.txt'), request.url) or {
			eprintln('Could not save PR/MR receipt: ${err}')
		}
	} else {
		record_tui_change('source')
	}
	return request.url
}
