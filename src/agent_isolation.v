module main

import json2
import os
import rand

const claude_sandbox_settings = '{"disableAllHooks":true,"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}'

struct AgentIsolation {
	kind string
	box string
	project string
	engine string
	runner string
	worktree string
}

fn (isolation AgentIsolation) describe() string {
	return match isolation.kind {
		'pmai-box' {
			'pmai box ${isolation.box} (${isolation.project})' + if isolation.worktree == '' { '' } else { ', branch pmai/${isolation.worktree}' }
		}
		'codex' { 'Codex tool sandbox' }
		'claude-bash' { 'Claude Bash sandbox' }
		'external' { isolation.runner }
		else { '' }
	}
}

fn default_pmai_box() string {
	configured := project_setting('pmai_box')
	return if configured == '' { os.dir(settings_path()) } else { configured }
}

fn pmai_sandbox(ai string) bool {
	return ai == agents[2] && os.getenv('GSADV_SANDBOX_RUNNER').trim_space() == ''
}

fn prepare_agent_isolation(dir string, cli Cli) !AgentIsolation {
	ai := setting('AI') or { agents[0] }
	runner := if cli.has('box') { '' } else { os.getenv('GSADV_SANDBOX_RUNNER').trim_space() }
	session := read_edit_session(dir)!
	mut selected := ai
	isolation := if cli.has('box') || pmai_sandbox(ai) {
		if session.kind == 'pr-merge' { return error('pr-merge stages and commits in a local checkout; select a local agent sandbox') }
		selector := cli.options['box'] or { default_pmai_box() }
		if selector.trim_space() == '' { return error('--box requires a pmai project path or box ID') }
		box := pmai_box(selector)!
		selected = agents[2]
		AgentIsolation{
			kind: 'pmai-box'
			box: box.id.to_lower()
			project: box.project
			engine: box.engine
			worktree: if cli.has('worktree') { 'gsadv-${rand.ulid().to_lower()}' } else { '' }
		}
	} else if runner != '' {
		if !os.is_abs_path(runner) || !os.is_executable(runner) || os.is_dir(runner) {
			return error('GSADV_SANDBOX_RUNNER must be the absolute path to an executable sandbox launcher')
		}
		AgentIsolation{kind: 'external', runner: runner}
	} else if ai == agents[0] {
		AgentIsolation{kind: 'claude-bash'}
	} else if ai == agents[1] {
		AgentIsolation{kind: 'codex'}
	} else {
		return error('--sandbox needs a supported preset or an executable GSADV_SANDBOX_RUNNER')
	}
	if isolation.kind == 'pmai-box' && session.kind in ['fix', 'quickfix', 'follow-up'] {
		prompt_path := os.join_path(dir, 'prompt.txt')
		prompt := os.read_file(prompt_path)!
		note := 'This task runs in a pmai project box. Use the supplied evidence and files available in the box. ' +
			'If the task calls for an advisory draft, write ADVISORY.md in the box checkout.\n\n'
		write_private_file(prompt_path, note + prompt)!
	}
	write_private_file(os.join_path(dir, 'session.json'), json2.encode(EditSession{
		...session
		agent: selected
		isolation: isolation
	}))!
	return isolation
}

fn (session EditSession) configured_agent() string {
	return if session.agent == '' { setting('AI') or { agents[0] } } else { session.agent }
}

fn agent_process_args(run AgentRun, invocation AgentInvocation, prompt string, log string) ![]string {
	isolation := run.isolation
	mut values := [prompt, log, invocation.add_dir, invocation.resume]
	command := match isolation.kind {
		'pmai-box' {
			values << [isolation.box, isolation.worktree, pmai_run_marker(run.id)]
			tree := if isolation.worktree == '' { '' } else { ' --worktree "\$6"' }
			'exec pmai --box "\$5"${tree} --outcome-json "\$7" --progress -- "\$(cat)"'
		}
		'codex' {
			policy := if invocation.edits { 'workspace-write' } else { 'read-only' }
			'exec codex --ask-for-approval never exec --sandbox ${policy} -'
		}
		'claude-bash' {
			values << claude_sandbox_settings
			command := agent_command(run.agent, invocation.edits, '', invocation.resume)
			'exec ${command} --setting-sources "" --strict-mcp-config --settings "\$5"'
		}
		'external' {
			values << [isolation.runner, agent_command(run.agent, invocation.edits, '', invocation.resume)]
			'exec "\$5" sh -c "\$6" sh "" "" "" "\$4"'
		}
		'' {
			agent_command(run.agent, invocation.edits, invocation.add_dir, invocation.resume)
		}
		else { return error('unknown agent isolation: ${isolation.kind}') }
	}
	return ['-c', '{ ${command}\n} < "\$1" >> "\$2"', 'sh', ...values]
}
