module main

import gsadv { AgentRun, EditSession, ReviewDraft }
import crypto.sha256
import os
import os.filelock

fn lock_report_fix(report string) !filelock.FileLock {
	path := os.join_path(gsadv.agent_runs_dir(), 'report-locks', sha256.hexhash(report))
	os.mkdir_all(os.dir(path), mode: 0o700)!
	mut file := os.open_file(path, 'ab', 0o600)!
	file.close()
	mut guard := filelock.new_file(path)
	if !guard.try_acquire() { return error('a fix is already running for ${report}') }
	return guard
}

fn run_detached_workflow(path string, mut run AgentRun, session EditSession) ! {
	dir := run.recovery
	mut guard := filelock.new_file(os.join_path(dir, 'session.json'))
	if !guard.try_acquire() { return error('recovery session is unavailable or in use: ${dir}') }
	defer { guard.release() }
	if session.kind == 'pr-merge' { return run_pr_merge(path, mut run, session) }
	fix := session.kind in ['fix', 'quickfix']
	implementation := session.kind in ['issue-fix', 'follow-up']
	if implementation { verify_implementation_checkout(session)! }
	mut report_guard := if fix { lock_report_fix(session.id)! } else { filelock.FileLock{} }
	defer { if fix { report_guard.release() } }
	wip := if fix { start_wip(session.id, dir) } else { '' }
	draft := checkout_advisory_fallback(session)
	run_agent(path, mut run, AgentInvocation{
		advisory: session.kind in ['new', 'review']
		edits: fix || implementation
		no_commit: session.no_commit
		tee: wip
		add_dir: if fix { os.dir(session.id) } else if session.kind == 'follow-up' {
			os.dir(session.target.all_before_last('#item='))
		} else { '' }
	}) or {
		if err.code() == 130 { return err }
		return error_with_code(ai_error(dir, err.msg()).msg(), err.code())
	}
	match session.kind {
		'classify' {
			prepare_tracker_classification(dir, false, '')!
			println('Label proposal ready. Open the saved result in Agents or run gsadv resume ${os.quoted_path(dir)} to review it.')
		}
		'new' {
			prepare_advisory_edit(dir, session, '', false, '')!
			gsadv.store_review_draft(gsadv.review_draft_path(dir, session)!, ReviewDraft{
				url: session.target, body: os.read_file(os.join_path(dir, 'edit.md'))!, kind: 'new', advisory_label: session.advisory_label
			})!
			println('Advisory draft: ${os.join_path(dir, 'edit.md')}')
		}
		'review', 'pr-review', 'issue-review' {
			result := finish_batch_review(dir, session, false)!
			println('Review draft: ${result.file}')
			if session.kind == 'pr-review' {
				retry := 'gsadv post-review ${os.quoted_path(dir)} --yes'
				if session.post_review {
					if stop_requested(run, path) {
						return error_with_code('Review stopped before posting. To post the saved draft, run ${retry}.', 130)
					}
					url := post_review_comment(dir, session) or {
						return error('Could not post review: ${err}\nDraft saved in Unstaged. To retry posting, run ${retry}.')
					}
					println('Comment posted: ${url}')
				} else {
					println('Open the draft in Unstaged and press p to confirm posting, or run ${retry}.')
				}
			}
		}
		'local-review', 'source-review' {
			file := prepare_comment(dir, session, false, '')!
			if os.read_file(file)!.trim_space() == '' { return ai_error(dir, 'empty review draft') }
			println('Review draft: ${file}')
		}
		'issue-related' {
			plan := prepare_related_issues(dir, session, false, '')!
			api := gsadv.repository_location(session.repo, session.provider, session.host)!
			for i, draft in plan.comments {
				child_dir, child := related_comment_session(api, dir, i, draft)!
				prepare_comment(child_dir, child, false, '')!
			}
			println(plan.summary)
		}
		'fix', 'quickfix', 'similar' {
			if fix { recover_advisory(session.id, draft) }
			reply, _ := finish_workflow_report(dir, session, run)!
			if fix { println(fix_outcome(session, reply)) }
		}
		'issue-fix', 'follow-up' { implementation_summary(dir)! }
		else { return error('unsupported detached workflow: ${session.kind}') }
	}
}
