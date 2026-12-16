module main

import json2
import os
import os.filelock
import rand
import time

#include "@VMODROOT/agent_signal.h"
#include <unistd.h>

fn C.gsadv_agent_sigint(int)
fn C.gsadv_agent_got_sigint() int
fn C.setsid() int
fn C.getppid() int
fn C.dup2(int, int) int

const agent_poll = 100 * time.millisecond
const agent_manifest = 'run.json'
const agent_progress = 'progress.log'
const agent_stdout = 'stdout.log'
const agent_stop_file = 'interrupt'
const agent_lock = 'active.lock'

struct AgentRun {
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
	started i64
	parent_pid int
	base_commit string
mut:
	pid int
	state string
	finished i64
	exit_code int
	message string
	permission_denials int
}

struct AgentInvocation {
	advisory bool
	edits bool
	tee string
	add_dir string
	resume string
}

fn agent_runs_dir() string {
	configured := os.getenv('XDG_STATE_HOME')
	base := if configured == '' { os.join_path(os.home_dir(), '.local', 'state') } else { configured }
	return os.real_path(os.join_path(base, 'gsadv', 'agents'))
}

fn valid_agent_id(id string) bool {
	return id.len == 26 && id.bytes().all(it.is_alnum())
}

fn agent_run_dir(id string) !string {
	if !valid_agent_id(id) { return error('invalid agent run ID: ${id}') }
	path := os.join_path(agent_runs_dir(), id)
	if !os.is_dir(path) || os.is_link(path) { return error('no agent run ${id}') }
	return path
}

fn read_agent_run(path string) !AgentRun {
	return json2.decode[AgentRun](os.read_file(os.join_path(path, agent_manifest))!)
}

fn (run AgentRun) save(path string) ! {
	write_private_file(os.join_path(path, agent_manifest), json2.encode(run))!
}

fn (run AgentRun) active() bool {
	return run.state in ['starting', 'running', 'interrupting']
}

fn agent_status(path string) !AgentRun {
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

fn agent_runs() ![]AgentRun {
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

fn request_agent_interrupt(path string) ! {
	// No mkdir here. A completed run may have been deleted in another session.
	mut stop := os.open_file(os.join_path(path, agent_stop_file), 'ab', 0o600)!
	stop.close()
}

fn interrupt_agent_run(id string) ! {
	path := agent_run_dir(id)!
	if !agent_status(path)!.active() { return error('agent run ${id} has already stopped') }
	request_agent_interrupt(path)!
}

fn delete_agent_run(id string) ! {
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

fn has_local_checkout_diff(kind string, isolation string) bool {
	return kind in ['issue-fix', 'follow-up', 'pr-merge', 'fix', 'quickfix'] && isolation != 'pmai-box'
}

fn create_agent_run(dir string, detached bool, invocation AgentInvocation) !(string, AgentRun) {
	session := read_edit_session(dir)!
	base := agent_runs_dir()
	os.mkdir_all(base, mode: 0o700)!
	id := rand.ulid()
	path := os.join_path(base, id)
	// Hide incomplete records from other sessions until all files are ready.
	staging := os.join_path(base, '.' + id)
	os.mkdir(staging, mode: 0o700)!
	mut ready := false
	defer { if !ready { os.rmdir_all(staging) or {} } }
	recovery := if detached { os.join_path(path, 'recovery') } else { dir }
	if detached {
		saved := os.join_path(staging, 'recovery')
		os.mkdir(saved, mode: 0o700)!
		os.cp_all(dir, saved, false)!
	}
	base_revision := if has_local_checkout_diff(session.kind, session.isolation.kind) {
		local_commit_sha_at(session.agent_cwd())
	} else { '' }
	run := AgentRun{
		id: id
		kind: session.kind
		target: if session.target != '' { session.target } else { session.id }
		source_key: session.source_key
		project: if session.repo == '' { project_root() } else { '${session.provider}:${session.host}/${session.repo}' }
		agent: session.configured_agent()
		cwd: session.agent_cwd()
		worktree: session.worktree
		branch: session.branch
		isolation: session.isolation
		recovery: recovery
		detached: detached
		started: time.now().unix()
		parent_pid: os.getpid()
		base_commit: base_revision
		state: 'starting'
	}
	run.save(staging)!
	write_private_file(os.join_path(staging, 'invocation.json'), json2.encode(invocation))!
	for name in [agent_lock, agent_progress, agent_stdout] {
		write_private_file(os.join_path(staging, name), '')!
	}
	os.rename(staging, path)!
	ready = true
	if detached { cleanup_session(dir) }
	return path, run
}

fn local_commit_sha_at(checkout string) string {
	result := os.exec(['git', '-C', checkout, 'rev-parse', '--verify', 'HEAD'])
	sha := result.output.trim_space()
	return if result.exit_code == 0 && is_full_commit_sha(sha) { sha } else { '' }
}

fn spawn_agent_worker(path string) &os.Process {
	mut process := os.new_process(os.executable())
	process.set_args(['--agent-worker', path])
	process.set_stdin_path('/dev/null')
	process.run()
	return process
}

fn launch_detached_agent(dir string, as_json bool) ! {
	run := start_detached_agent(dir)!
	if as_json { return cli_json(run) }
	println('Agent run ${run.id} | ${run.state}\nRecovery files: ${run.recovery}\nProgress: gsadv agent-log ${run.id} --follow')
}

fn start_detached_agent(dir string) !AgentRun {
	path, initial := create_agent_run(dir, true, AgentInvocation{})!
	mut process := spawn_agent_worker(path)
	defer { process.close() }
	for {
		alive := process.is_alive()
		mut run := read_agent_run(path)!
		if run.state == 'starting' && !alive {
			run.state = 'failed'
			run.finished = time.now().unix()
			run.exit_code = process.code
			run.message = 'Agent worker failed to start (exit ${process.code})'
			run.save(path)!
		}
		if run.state != 'starting' {
			if run.pid == 0 { return error('${run.message}\nResume without AI: gsadv resume ${os.quoted_path(initial.recovery)}') }
			return run
		}
		time.sleep(agent_poll)
	}
}

fn retry_agent_run(id string) !AgentRun {
	previous := agent_status(agent_run_dir(id)!)!
	if previous.state !in ['failed', 'interrupted', 'lost'] { return error('Select a failed or interrupted run to retry') }
	session := read_edit_session(previous.recovery)!
	orig := os.read_file(os.join_path(previous.recovery, 'original.md'))!
	prompt := os.read_file(os.join_path(previous.recovery, 'prompt.txt'))!
	return start_detached_agent(start_session(EditSession{...session, agent: previous.agent}, orig, prompt)!)
}

fn ask_ai(dir string, advisory bool, edits bool, tee string, add_dir string, resume string) !AgentRun {
	path, initial := create_agent_run(dir, false, AgentInvocation{advisory, edits, tee, add_dir, resume})!
	mut log := os.open(os.join_path(path, agent_progress))!
	defer { log.close() }
	previous := os.signal_opt(.int, note_agent_sigint)!
	defer { os.signal_opt(.int, previous) or {} }
	mut process := spawn_agent_worker(path)
	defer { process.close() }
	mut offset := u64(0)
	mut interrupted := false
	for {
		alive := process.is_alive()
		if !interrupted && C.gsadv_agent_got_sigint() != 0 {
			request_agent_interrupt(path)!
			interrupted = true
		}
		offset = copy_agent_progress(log, offset)
		if !alive && offset >= u64(os.file_size(os.join_path(path, agent_progress))) { break }
		time.sleep(agent_poll)
	}
	mut run := read_agent_run(path) or { initial }
	if run.active() {
		run.state = 'failed'
		run.finished = time.now().unix()
		run.exit_code = process.code
		run.message = 'Agent worker exited without a result (exit ${process.code})'
		run.save(path)!
	}
	if interrupted || run.state == 'interrupted' { interrupt_edit(.int) }
	if run.state != 'completed' { return error(run.message) }
	return run
}

fn note_agent_sigint(sig os.Signal) {
	C.gsadv_agent_sigint(int(sig))
}

fn copy_agent_progress(log os.File, start u64) u64 {
	mut offset := start
	for _ in 0 .. 64 {
		chunk := log.read_bytes_at(8192, offset)
		if chunk.len == 0 { return offset }
		offset += u64(chunk.len)
		os.fd_write(2, chunk.bytestr())
	}
	return offset
}

fn agent_worker(path string) ! {
	mut guard := filelock.new_file(os.join_path(path, agent_lock))
	if !guard.try_acquire() { return error('agent worker could not lock its run directory') }
	defer { guard.release() }
	mut run := read_agent_run(path)!
	if run.state != 'starting' || run.id != os.file_name(path) || run.parent_pid != C.getppid() {
		return error('invalid agent worker launch')
	}
	if C.setsid() < 0 { return error('could not start a separate agent session') }
	mut output := os.open_append(os.join_path(path, agent_progress))!
	redirected := C.dup2(output.fd, 1) >= 0 && C.dup2(output.fd, 2) >= 0
	output.close()
	if !redirected { return error('could not redirect agent progress') }
	run.pid = os.getpid()
	run.state = 'running'
	run.save(path)!
	execute_agent_worker(path, mut run) or {
		run.state = if err.code() == 130 { 'interrupted' } else { 'failed' }
		run.exit_code = if err.code() > 0 { err.code() } else { 1 }
		run.message = err.msg()
		eprintln(run.message)
	}
	if run.state == 'running' { run.state = 'completed' }
	run.finished = time.now().unix()
	os.flush()
	run.save(path)!
}

fn execute_agent_worker(path string, mut run AgentRun) ! {
	session := read_edit_session(run.recovery)!
	enter_agent_checkout(session)!
	if run.detached { return run_detached_workflow(path, mut run, session) }
	if session.kind == 'pr-merge' { return run_pr_merge(path, mut run, session) }
	invocation := json2.decode[AgentInvocation](os.read_file(os.join_path(path, 'invocation.json'))!)!
	return run_agent(path, mut run, invocation)
}

fn (run AgentRun) stop_requested(path string) bool {
	return os.exists(os.join_path(path, agent_stop_file)) || (!run.detached && C.getppid() != run.parent_pid)
}
