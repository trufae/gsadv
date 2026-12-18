module gsadv

import os
import json2
import os.filelock
import time

const agent_manifest = 'run.json'
pub const agent_progress = 'progress.log'
pub const agent_stdout = 'stdout.log'
pub const agent_stop_file = 'interrupt'
pub const agent_lock = 'active.lock'

pub struct AgentRun {
pub:
	id string
	kind string
	target string
	source_key string
	project string
	agent string
	cwd string
	worktree string
	branch string
	isolation AgentIsolation
	recovery string
	detached bool
	follow_up_commit bool
	follow_up_author string
	started i64
	parent_pid int
	base_commit string
pub mut:
	pid int
	state string
	finished i64
	exit_code int
	message string
	permission_denials int
}

pub fn agent_runs_dir() string {
	configured := os.getenv('XDG_STATE_HOME')
	base := if configured == '' { os.join_path(os.home_dir(), '.local', 'state') } else { configured }
	return os.real_path(os.join_path(base, 'gsadv', 'agents'))
}

fn valid_agent_id(id string) bool {
	return id.len == 26 && id.bytes().all(it.is_alnum())
}

pub fn agent_run_dir(id string) !string {
	if !valid_agent_id(id) { return error('invalid agent run ID: ${id}') }
	path := os.join_path(agent_runs_dir(), id)
	if !os.is_dir(path) || os.is_link(path) { return error('no agent run ${id}') }
	return path
}

pub fn read_agent_run(path string) !AgentRun {
	return json2.decode[AgentRun](os.read_file(os.join_path(path, agent_manifest))!)
}

pub fn (run AgentRun) save(path string) ! {
	write_private_file(os.join_path(path, agent_manifest), json2.encode(run))!
}

pub fn (run AgentRun) active() bool {
	return run.state in ['starting', 'running', 'interrupting']
}

pub fn agent_status(path string) !AgentRun {
	mut run := read_agent_run(path)!
	if !run.active() { return run }
	mut guard := filelock.new_file(os.join_path(path, agent_lock))
	if guard.try_acquire() {
		defer { guard.release() }
		run = read_agent_run(path)!
		// During startup the launcher may have written the record before the worker took the lock.
		if run.state == 'running' || (run.state == 'starting' && time.now().unix() - run.started > 5) {
			run.state = 'lost'
			run.message = 'Agent worker exited without recording a result'
		}
	} else if run.state == 'running' && os.exists(os.join_path(path, agent_stop_file)) {
		run.state = 'interrupting'
	}
	return run
}

pub fn agent_runs() ![]AgentRun {
	base := agent_runs_dir()
	if !os.is_dir(base) { return []AgentRun{} }
	mut runs := []AgentRun{}
	for id in os.ls(base)! {
		path := agent_run_dir(id) or { continue }
		run := agent_status(path) or { continue }
		runs << run
	}
	runs.sort(a.id > b.id)
	return runs
}

pub fn request_agent_interrupt(path string) ! {
	// No mkdir here. A completed run may have been deleted in another session.
	mut stop := os.open_file(os.join_path(path, agent_stop_file), 'ab', 0o600)!
	stop.close()
}

pub fn interrupt_agent_run(id string) ! {
	path := agent_run_dir(id)!
	if !agent_status(path)!.active() { return error('agent run ${id} has already stopped') }
	request_agent_interrupt(path)!
}

pub fn delete_agent_run(id string) ! {
	path := agent_run_dir(id)!
	if agent_status(path)!.active() { return error('interrupt the agent and wait for it to stop before deleting it') }
	mut guard := filelock.new_file(os.join_path(path, agent_lock))
	if !guard.try_acquire() { return error('agent run ${id} is still in use') }
	defer { guard.release() }
	run := read_agent_run(path)!
	if run.detached && os.is_file(os.join_path(run.recovery, 'session.json')) {
		mut recovery := filelock.new_file(os.join_path(run.recovery, 'session.json'))
		if !recovery.try_acquire() { return error('agent recovery is open in another session') }
		defer { recovery.release() }
	}
	os.rmdir_all(path)!
}

pub fn has_local_checkout_diff(kind string, isolation string) bool {
	return kind in ['issue-fix', 'follow-up', 'pr-merge', 'fix', 'quickfix'] && isolation != 'pmai-box'
}

pub fn agent_source_key(target string) string {
	return if os.is_abs_path(target) { target } else { target.to_lower() }
}

pub fn agent_source_runs(runs []AgentRun, api Repository, local_project string) map[string]AgentRun {
	mut linked := map[string]AgentRun{}
	project := '${api.provider}:${api.host}/${api.repo}'.to_lower()
	for run in runs {
		if run.target == '' || (run.project != local_project && run.project.to_lower() != project) { continue }
		target_id := agent_source_key(if run.source_key == '' { run.target } else { run.source_key })
		if previous := linked[target_id] {
			if previous.active() || (!run.active() && (run.kind != 'pr-merge' || previous.kind == 'pr-merge')) { continue }
		}
		linked[target_id] = run
	}
	return linked
}

pub fn (run AgentRun) has_checkout_diff() bool {
	return run.id != '' && has_local_checkout_diff(run.kind, run.isolation.kind)
}

pub fn agent_checkout_diff(run AgentRun) !string {
	if !run.has_checkout_diff() { return error('No local checkout changes for this run') }
	git := ['git', '-C', run.cwd]
	commit := (os.read_file(os.join_path(run.recovery, 'result.commit')) or { '' }).trim_space()
	result := if is_full_commit_sha(commit) && run.kind == 'pr-merge' && run.follow_up_commit {
		os.exec([...git, '--no-pager', 'log', '-2', '--reverse', '--patch', '--no-color', commit, '--'])
	} else if is_full_commit_sha(commit) {
		os.exec([...git, '--no-pager', 'show', '--no-color', commit, '--'])
	} else {
		base := if is_full_commit_sha(run.base_commit) { run.base_commit } else { 'HEAD' }
		os.exec([...git, '--no-pager', 'diff', '--no-color', base, '--'])
	}
	if result.exit_code != 0 { return error(result.output.trim_space()) }
	status := os.exec([...git, 'status', '--short'])
	return if status.output.trim_space() != '' { status.output + '\n' + result.output } else if result.output == '' {
		'No tracked edits in the checkout.'
	} else { result.output }
}

pub fn agent_draft_id(run AgentRun) string {
	if run.active() || run.kind !in ['new', 'review', 'pr-review', 'source-review', 'issue-review'] { return '' }
	session := read_edit_session(run.recovery) or { return '' }
	path := review_draft_path(run.recovery, session) or { return '' }
	return if os.is_file(path) { os.file_name(path).trim_string_right('.json') } else { '' }
}

pub fn (run AgentRun) mode() string {
	return if run.detached { 'detached' } else { 'foreground' }
}
