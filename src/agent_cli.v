module main

import gsadv { AgentRun }
import os
import time

fn cli_agents(cli Cli) ! {
	id := cli.target()
	match cli.command {
		'agents' {
			running := cli.has('running')
			detached := cli.has('detached')
			runs := gsadv.agent_runs()!.filter((!running || it.active()) && (!detached || it.detached))
			if cli.has('json') { return cli_json(runs) }
			for run in runs {
				println('${run.id}\t${run.state}\t${run.mode()}\t${run.kind}\t${run.target}\t${run.project}')
			}
		}
		'agent-show' {
			run := gsadv.agent_status(gsadv.agent_run_dir(id)!)!
			if cli.has('json') { return cli_json(run) }
			println(agent_details(run))
		}
		'agent-log' {
			path := gsadv.agent_run_dir(id)!
			name := if cli.has('stdout') { gsadv.agent_stdout } else { gsadv.agent_progress }
			mut log := os.open(os.join_path(path, name))!
			defer { log.close() }
			mut offset := u64(0)
			for {
				active := cli.has('follow') && gsadv.agent_status(path)!.active()
				for {
					chunk := log.read_bytes_at(8192, offset)
					if chunk.len == 0 { break }
					write_cli_output(chunk.bytestr())!
					offset += u64(chunk.len)
				}
				if !active { break }
				time.sleep(agent_poll)
			}
		}
		'agent-stop' {
			gsadv.interrupt_agent_run(id)!
			if cli.has('json') { return cli_json(gsadv.agent_status(gsadv.agent_run_dir(id)!)!) }
			println('Interrupt requested for ${id}')
		}
		'agent-delete' {
			if !cli.has('yes') {
				if os.is_atty(0) == 0 { return error('agent-delete requires --yes in batch use') }
				if os.input('Delete agent run ${id}, its logs and any saved detached recovery? [y/N] ') != 'y' { return }
			}
			gsadv.delete_agent_run(id)!
			if cli.has('json') { return cli_json({'id': id, 'result': 'deleted'}) }
			println('Deleted agent run ${id}')
		}
		else { return error('unknown agent command ${cli.command}') }
	}
}

fn agent_details(run AgentRun) string {
	mut lines := [
		'${run.id} | ${run.state} | ${run.mode()}',
		'Task: ${run.kind} ${run.target}',
		'Project: ${run.project}',
		'Agent: ${run.agent}',
		'PID: ${run.pid}',
		'Started: ${time.unix(run.started).local().format_ss()}',
		'Checkout: ${run.cwd}',
	]
	if run.branch != '' {
		lines << if run.worktree == '' { 'Current branch: ${run.branch}' } else { 'Worktree branch: ${run.branch}' }
	}
	if run.isolation.kind != '' { lines << 'Isolation: ${run.isolation.describe()}' }
	if run.follow_up_author != '' { lines << 'Follow-up author: ${run.follow_up_author}' }
	if run.finished > 0 { lines << 'Finished: ${time.unix(run.finished).local().format_ss()} | Exit: ${run.exit_code}' }
	if run.message != '' { lines << run.message }
	if os.is_file(os.join_path(run.recovery, 'session.json')) { lines << 'Recovery files: ${run.recovery}' }
	return lines.join('\n')
}
