module main

import gsadv { AgentIsolation, AgentRun, EditSession, Repository }
import os
import term
import time

// Forge identities are case insensitive. Local checkout paths must match exactly.
fn agent_project_matches(project string, remote string, local string) bool {
	return project != '' && (project == local || project.to_lower() == remote)
}

fn agent_tui_rows(runs []AgentRun) [][]string {
	return runs.map([it.id, it.state, it.kind, it.target, it.project, it.agent, it.isolation.describe(),
		it.cwd, it.started.str(), it.finished.str(), gsadv.agent_draft_id(it), it.recovery, it.isolation.kind, it.source_key,
		term.strip_ansi(it.message.all_before('\n')).replace('\r', ' ')])
}

// A retry gets a new recovery directory. Edits and agent selection leave the
// previous attempt untouched, including when the user cancels this panel.
fn retry_saved_task(id string, cooked_state string) !string {
	previous := gsadv.agent_status(gsadv.agent_run_dir(id)!)!
	if previous.state !in tui_failed_states || previous.kind == 'pr-merge' {
		return error('Select a failed or interrupted task to retry')
	}
	session := gsadv.read_edit_session(previous.recovery)!
	orig := os.read_file(os.join_path(previous.recovery, 'original.md'))!
	saved := os.read_file(os.join_path(previous.recovery, 'prompt.txt'))!
	mut prompt := saved
	mut agent := previous.agent
	mut isolation := session.isolation
	mut post := false
	for {
		mut actions := action_rows('', 'r retry in background', if prompt == saved {
			'e edit saved prompt in $EDITOR'
		} else { 'e edit revised prompt in $EDITOR' })
		if isolation.kind != 'pmai-box' { actions << action_rows('', 'a change agent (${agent})') }
		if session.kind == 'pr-review' {
			actions << action_rows('', if post { 'o post final reply automatically' } else { 'o save draft for confirmation' })
		}
		where := [previous.cwd, isolation.describe()].filter(it != '').join(' · ')
		match action_panel('Retry ${previous.kind} ${previous.target}', where, actions) {
			'e' {
				edited := edit_document(prompt, cooked_state) or { tui_dialog(err.msg()); continue }
				if edited.trim_space() != '' { prompt = edited }
			}
			'a' {
				choice := choose_run_agent(agent) or { continue }
				if isolation.kind in ['codex', 'claude-bash'] {
					if choice !in [gsadv.agents[0], gsadv.agents[1]] {
						tui_dialog('The saved sandbox supports the Claude and Codex presets.')
						continue
					}
					isolation = AgentIsolation{kind: if choice == gsadv.agents[0] { 'claude-bash' } else { 'codex' }}
				}
				agent = choice
			}
			'o' { post = !post }
			'r' {
				retry := EditSession{...session, agent: agent, isolation: isolation, post_review: post}
				run := start_detached_agent(gsadv.start_session(retry, orig, prompt)!, previous.project)!
				return run.id
			}
			else { return '' }
		}
	}
	return ''
}

fn agent_tui_row(entry []string) string {
	started := entry[8].i64()
	date := if started > 0 { time.unix(started).local().get_fmt_date_str(.hyphen, .yyyymmdd) } else { '-' }
	badge := if entry[10] == '' { agent_state_symbol(entry[1]) } else { status_icon('📝', '[draft]') }
	target := entry[3].replace('\x1b', r'\x1b').replace('\n', ' ').replace('\r', ' ')
	label := if entry[2] == 'pr-merge' { '${badge} ${entry[2]} ${target}' } else { '${entry[2]} ${target} ${badge}' }
	accent := match entry[1] {
		'completed' { if entry[10] == '' { '32' } else { '33' } }
		'failed', 'lost' { '31' }
		'interrupting', 'interrupted' { '33' }
		else { '36' }
	}
	return '${date:-10} ${tui_accent('${entry[1]:-12}', accent)} ${label}'
}

fn agent_state_symbol(state string) string {
	return match state {
		'starting', 'running' { status_icon('🤖', '[run]') }
		'completed' { status_icon('✅', '[ok]') }
		'interrupting', 'interrupted' { status_icon('🛑', '[stop]') }
		'failed', 'lost' { status_icon('❌', '[error]') }
		else { '' }
	}
}

fn agent_status_line(entry []string) string {
	end := if entry[9].i64() > 0 { entry[9].i64() } else { time.now().unix() }
	elapsed := format_elapsed(int(end - entry[8].i64()))
	state := if entry[10] != '' { '${status_icon('📝', '[draft]')} Ready for review' } else { '${agent_state_symbol(entry[1])} ${entry[1]}' }
	return [entry[0], '${state} · ${elapsed}', entry[6], entry[7], entry[4]].filter(it != '').join(' | ')
}

fn agent_log_tail(path string, name string) !string {
	file_path := os.join_path(path, name)
	mut log := os.open(file_path)!
	defer { log.close() }
	limit := 65536
	size := os.file_size(file_path)
	start := if size > limit { size - limit } else { u64(0) }
	contents := log.read_bytes_at(limit, start).bytestr().replace('\r\n', '\n').replace('\r', '\n').replace('\t', '    ')
	text := if start == 0 { contents } else {
		'Showing recent output. Use gsadv agent-log for the complete log.\n\n' + contents.all_after_first('\n')
	}
	return text.bytes().filter(it == 10 || it >= 32 && it != 127).bytestr()
}

fn update_agent_doc(mut doc DocumentView, content string) {
	if doc.text == content { return }
	anchor := doc.anchor
	doc.set_text(content, .plain, false)
	doc.anchor = anchor
}

fn agent_preview_text(id string) string {
	path := gsadv.agent_run_dir(id) or { return err.msg() }
	run := gsadv.agent_status(path) or { return err.msg() }
	log := agent_log_tail(path, gsadv.agent_progress) or { return err.msg() }
	return '${run.kind} | ${run.state} | ${run.target}\n\n' + if log == '' { 'Waiting for output...' } else { log }
}

// Runs arrive newest first. Show the newest available saved document for this PR/MR.
fn pr_agent_document(runs []AgentRun, api Repository, target string) ?string {
	project := '${api.provider}:${api.host}/${api.repo}'.to_lower()
	target_key := gsadv.agent_source_key(target)
	for run in runs {
		if run.active() || run.recovery == '' || run.project.to_lower() != project { continue }
		run_target := if run.source_key == '' { run.target } else { run.source_key }
		if gsadv.agent_source_key(run_target) != target_key { continue }
		for name in ['result.md', 'edit.md', 'proposed.md', 'reply.txt'] {
			body := os.read_file(os.join_path(run.recovery, name)) or { continue }
			if body.trim_space() != '' { return '## ${run.kind} · ${run.id}\n\n${body}' }
		}
	}
	return none
}

fn agent_tui_log(id string) ! {
	path := gsadv.agent_run_dir(id)!
	mut screen := TuiScreen{}
	mut doc := DocumentView{}
	mut stdout := false
	mut follow := true
	mut updated := time.now().add(-time.second)
	mut caption := ''
	for {
		if time.since(updated) >= time.second {
			updated = time.now()
			run := gsadv.agent_status(path)!
			caption = '${run.kind} | ${run.state} | ${run.id}'
			name := if stdout { gsadv.agent_stdout } else { gsadv.agent_progress }
			log := agent_log_tail(path, name)!
			content := agent_details(run) + '\n\n' + if log == '' { 'Waiting for output...' } else { log }
			update_agent_doc(mut doc, content)
		}
		w, h := terminal_size()
		switch_hint := if stdout { 'o progress' } else { 'o stdout' }
		mut frame := if h > 1 { [term.bold('${caption}  |  ${switch_hint}  |  G follow')] } else { []string{} }
		height := h - frame.len
		mut body := doc.frame(w, height, false)
		if follow && !doc.entering {
			doc.handle('G')
			body = doc.frame(w, height, false)
		}
		frame << body
		screen.draw(frame, w, h)
		doc.cursor(w, h)
		k := poll_key(false)
		if k == 'o' && !doc.entering {
			stdout = !stdout
			doc = DocumentView{}
			updated = time.now().add(-time.second)
		} else {
			if !doc.entering {
				if k in ['g', 'k', 'K', 'h', 'b', '\x1b[A', '\x1b[5~', '\x1b[D', '\x1b[H', '\x1bOH', '\x1b[1~'] { follow = false }
				if k in ['G', '\x1b[F', '\x1bOF', '\x1b[4~'] { follow = true }
			}
			if doc.handle(k) == .close { return }
		}
	}
}
