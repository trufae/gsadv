module main

import gsadv { AgentRun, EditSession }
import json2
import os
import os.filelock
import rand
import time

#include "@VMODROOT/agent_signal.h"

fn C.gsadv_agent_sigint(int)
fn C.gsadv_agent_got_sigint() int
fn C.gsadv_parent_pid() u32
fn C.dup2(int, int) int

fn agent_parent_pid() int {
	$if windows {
		return int(C.gsadv_parent_pid())
	} $else {
		return os.getppid()
	}
}

const agent_poll = 100 * time.millisecond
struct AgentInvocation {
	advisory bool
	edits bool
	resolving bool
	no_commit bool
	tee string
	add_dir string
	resume string
}

fn create_agent_run(dir string, detached bool, invocation AgentInvocation, retry_project string) !(string, AgentRun) {
	session := gsadv.read_edit_session(dir)!
	base := gsadv.agent_runs_dir()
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
	base_revision := if gsadv.has_local_checkout_diff(session.kind, session.isolation.kind) {
		local_commit_sha_at(session.agent_cwd())
	} else { '' }
	run := AgentRun{
		id: id
		kind: session.kind
		target: if session.target != '' { session.target } else { session.id }
		source_key: session.source_key
		project: if session.repo != '' { '${session.provider}:${session.host}/${session.repo}' }
			else if retry_project != '' { retry_project } else { gsadv.project_root() }
		agent: session.configured_agent()
		cwd: session.agent_cwd()
		worktree: session.worktree
		branch: session.branch
		isolation: session.isolation
		recovery: recovery
		detached: detached
		follow_up_commit: session.follow_up_commit
		follow_up_author: session.follow_up_author
		started: time.now().unix()
		parent_pid: os.getpid()
		base_commit: base_revision
		state: 'starting'
	}
	run.save(staging)!
	gsadv.write_private_file(os.join_path(staging, 'invocation.json'), json2.encode(invocation))!
	for name in [gsadv.agent_lock, gsadv.agent_progress, gsadv.agent_stdout] {
		gsadv.write_private_file(os.join_path(staging, name), '')!
	}
	os.rename(staging, path)!
	ready = true
	if detached { cleanup_session(dir) }
	return path, run
}

fn local_commit_sha_at(checkout string) string {
	result := os.exec(['git', '-C', checkout, 'rev-parse', '--verify', 'HEAD'])
	sha := result.output.trim_space()
	return if result.exit_code == 0 && gsadv.is_full_commit_sha(sha) { sha } else { '' }
}

fn spawn_agent_worker(path string) &os.Process {
	mut process := os.new_process(os.executable())
	process.set_args(['--agent-worker', path])
	process.set_stdin_path(os.path_devnull)
	$if windows {
		process.use_pgroup = true
	} $else {
		process.use_setsid = true
	}
	process.run()
	return process
}

fn launch_detached_agent(dir string, as_json bool) ! {
	run := start_detached_agent(dir, '')!
	if as_json { return cli_json(run) }
	println('Agent run ${run.id} | ${run.state}\nRecovery files: ${run.recovery}\nProgress: gsadv agent-log ${run.id} --follow')
}

fn start_detached_agent(dir string, retry_project string) !AgentRun {
	path, initial := create_agent_run(dir, true, AgentInvocation{}, retry_project)!
	mut process := spawn_agent_worker(path)
	defer { process.close() }
	for {
		alive := process.is_alive()
		mut run := gsadv.read_agent_run(path)!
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

fn ask_ai(dir string, advisory bool, edits bool, tee string, add_dir string, resume string) !AgentRun {
	path, initial := create_agent_run(dir, false, AgentInvocation{advisory: advisory, edits: edits, tee: tee, add_dir: add_dir, resume: resume}, '')!
	mut log := os.open(os.join_path(path, gsadv.agent_progress))!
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
			gsadv.request_agent_interrupt(path)!
			interrupted = true
		}
		offset = copy_agent_progress(log, offset)
		if !alive && offset >= u64(os.file_size(os.join_path(path, gsadv.agent_progress))) { break }
		time.sleep(agent_poll)
	}
	mut run := gsadv.read_agent_run(path) or { initial }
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

// Foreground workers finish before the CLI validates and saves the reply.
// Only change the run started by this process, never an older saved session.
fn record_workflow_failure(dir string, reason string) {
	mut runs := gsadv.agent_runs() or { return }
	for mut run in runs {
		if run.detached || run.parent_pid != os.getpid() || run.recovery != dir || run.state != 'completed' { continue }
		path := gsadv.agent_run_dir(run.id) or { return }
		mut guard := filelock.new_file(os.join_path(path, gsadv.agent_lock))
		if !guard.try_acquire() { return }
		defer { guard.release() }
		run.state = 'failed'
		run.exit_code = 1
		run.message = reason.all_before('\n')
		run.finished = time.now().unix()
		run.save(path) or { eprintln('Could not update failed task: ${err}'); return }
		append_text(os.join_path(path, gsadv.agent_progress), '\n${run.message}\n')
		return
	}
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
	mut guard := filelock.new_file(os.join_path(path, gsadv.agent_lock))
	if !guard.try_acquire() { return error('agent worker could not lock its run directory') }
	defer { guard.release() }
	mut run := gsadv.read_agent_run(path)!
	if run.state != 'starting' || run.id != os.file_name(path) || run.parent_pid != agent_parent_pid() {
		return error('invalid agent worker launch')
	}
	mut output := os.open_append(os.join_path(path, gsadv.agent_progress))!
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
	session := gsadv.read_edit_session(run.recovery)!
	enter_agent_checkout(session)!
	if run.detached { return run_detached_workflow(path, mut run, session) }
	if session.kind == 'pr-merge' { return run_pr_merge(path, mut run, session) }
	invocation := json2.decode[AgentInvocation](os.read_file(os.join_path(path, 'invocation.json'))!)!
	return run_agent(path, mut run, AgentInvocation{...invocation, no_commit: session.no_commit})
}

fn stop_requested(run AgentRun, path string) bool {
	if os.exists(os.join_path(path, gsadv.agent_stop_file)) { return true }
	if run.detached { return false }
	$if windows {
		// Windows retains the original parent ID even after the parent exits.
		return !gsadv.process_alive(run.parent_pid)
	} $else {
		return os.getppid() != run.parent_pid
	}
}
