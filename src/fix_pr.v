module main

import os

// Inspect the commit itself. The summary can contain a proposed commit message
// even when the agent could not verify or commit the change.
fn fix_commit(session EditSession, run AgentRun) !(string, string, string) {
	head := local_commit_sha('HEAD') or { return error('No fix commit in ${run.cwd}') }
	if head == run.base_commit { return error('The agent left no new fix commit in ${run.cwd}') }
	if !is_full_commit_sha(run.base_commit)
		|| pr_merge_git('rev-list', '--parents', '-1', head)! != '${head} ${run.base_commit}' {
		return error('Expected one fix commit on top of the starting revision in ${run.cwd}')
	}
	message := pr_merge_git('log', '-1', '--no-show-signature', '--format=%B', head, '--')!
	lines := message.split_into_lines()
	if lines.len < 3 || lines[1] != '' || lines[2] != '* OSS-SCAN - ${session.pr_report_id}' {
		return error('Commit ${head} does not reference ${session.pr_report_id} on the third line')
	}
	if !['##crash', '##sandbox', '##security', '##vuln'].any(lines[0].ends_with(' ' + it)) {
		return error('Missing fix tag in the subject of commit ${head}')
	}
	root := os.dir(settings_path()) + os.path_separator
	finding := os.dir(session.id) + os.path_separator
	files := pr_merge_git('diff', '--name-only', '--no-relative', '--no-renames', '-z', run.base_commit, head, '--')!
	if files == '' { return error('The fix commit is empty') }
	for file in files.split('\x00').filter(it != '') {
		if os.file_name(file) in ['REPORT.md', 'RESULT.md', 'ADVISORY.md', 'WIP.txt', 'SIMILAR.md']
			|| (finding != root && finding.starts_with(root) && (root + file).starts_with(finding)) {
			return error('Commit ${head} includes a report file: ${file}')
		}
	}
	return head, lines[0], lines[2..].join('\n')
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
	if base == '' || !is_full_commit_sha(tip) || base == branch {
		return error('Could not determine the default branch on ${remote}')
	}
	if tip != start {
		if local_commit_sha(tip) == none { pr_merge_git(...pr_fetch_args(remote, tip))! }
		if os.exec(['git', 'merge-base', '--is-ancestor', start, tip]).exit_code != 0 {
			return error('The starting revision contains commits outside ${remote}/${base}. The fix remains local.')
		}
	}
	return base
}

fn open_fix_pr(session EditSession, run AgentRun) !string {
	api := repository_location(session.repo, session.provider, session.host)!
	head, title, body := fix_commit(session, run)!
	remote := api.fix_push_remote(run.cwd)!
	branch := 'gsadv/fix-${session.pr_report_id.to_lower()}'
	base := fix_pr_base(remote, branch, run.base_commit)!
	if run.detached && run.stop_requested(agent_run_dir(run.id)!) {
		return error_with_code('Fix interrupted before pushing', 130)
	}
	// Push the checked SHA to a dedicated ref, never the current branch or tags.
	pr_merge_git('push', '--no-follow-tags', '--recurse-submodules=no', '--', remote, '${head}:refs/heads/${branch}')!
	if run.detached && run.stop_requested(agent_run_dir(run.id)!) {
		return error_with_code('Fix interrupted after pushing ${branch} to ${remote}', 130)
	}
	url := api.create_fix_pr(base, branch, title, body) or {
		return error('Pushed ${branch} to ${remote}, but PR/MR creation against ${base} failed: ${err}')
	}
	request := api.discussion_source(url, .pulls) or {
		return error('Pushed ${branch} to ${remote}, but the forge returned no valid PR/MR URL. Check ${api.url()}.')
	}
	if run.detached {
		write_private_file(os.join_path(run.recovery, 'posted.txt'), request.url) or {
			eprintln('Could not save PR/MR receipt: ${err}')
		}
	} else {
		record_tui_change('source')
	}
	return request.url
}
