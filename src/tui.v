module main

import gsadv { AgentRun, Credit, Mark, PrDocumentKind, PrReviewStatus, Repository, SourceField }
import os
import term
import time
import encoding.utf8.east_asian

#include <signal.h>

// Count terminal cells, keeping combining characters and emoji sequences together.
fn cell_width(grapheme string) int {
	if grapheme.len == 1 && grapheme[0] < 0x80 { return 1 }
	mut width := 0
	for r in grapheme.runes() {
		rune_width := term.printable_len(r.str())
		if rune_width > 0 {
			width = int_max(width, int_max(rune_width, east_asian.display_width(r.str(), 1)))
		}
		// V's width helpers can report one cell for the approval emoji.
		if r == `✅` || r == 0xfe0f || (r >= 0x1f1e6 && r <= 0x1f1ff) { width = 2 }
	}
	return width
}

// Keep only SGR styling, flatten control characters, and never split a grapheme.
// Every list entry occupies exactly one physical row, even with Unicode text.
fn clip_line(text string, width int) string {
	if width <= 0 { return '' }
	mut out := ''
	mut used := 0
	mut styled := false
	mut i := 0
	for i < text.len {
		if text[i] == 0x1b {
			start := i
			i++
			if i < text.len && text[i] == `[` {
				i++
				for i < text.len && (text[i] < 0x40 || text[i] > 0x7e) { i++ }
				if i < text.len {
					if text[i] == `m` && text[start + 2..i].bytes().all(it.is_digit() || it in [`;`, `:`]) {
						out += text[start..i + 1]
						styled = true
					}
					i++
				}
			} else if i < text.len && text[i] in [`]`, `P`, `X`, `^`, `_`] {
				i++
				for i < text.len && text[i] != 7 && text[i] != 0x1b { i++ }
				if i < text.len {
					i += if text[i] == 0x1b && i + 1 < text.len && text[i + 1] == `\\` { 2 } else { 1 }
				}
			} else {
				for i < text.len && text[i] >= 0x20 && text[i] <= 0x2f { i++ }
				if i < text.len { i++ }
			}
			continue
		}
		start := i
		for i < text.len && text[i] != 0x1b { i++ }
		for g in text[start..i].graphemes() {
			part := if g.runes().any(line_control(it)) { ' ' } else { g }
			cells := cell_width(part)
			if used + cells > width {
				return out + if styled { '\x1b[0m' } else { '' }
			}
			out += part
			used += cells
		}
	}
	return out + if styled { '\x1b[0m' } else { '' }
}

fn terminal_size() (int, int) {
	w, h := term.get_terminal_size()
	return int_max(1, w), int_max(1, h)
}

fn line_width(w int) int {
	return int_max(1, w - 1)
}

struct TuiLayout {
	head int
	page int
	foot int
}

// Sacrifice chrome before list space; even a one-row terminal has a selection.
fn tui_layout(height int, headers int, footers int) TuiLayout {
	h := int_max(1, height)
	head := if h >= headers + footers + 1 { headers } else if h >= 3 { int_min(1, headers) } else { 0 }
	foot := int_min(footers, h - head - 1)
	return TuiLayout{head, h - head - foot, foot}
}

fn list_move(k string, pos int, count int, step int) ?int {
	next := match k {
		'j', '\x1b[B', preview_scroll_down { pos + 1 }
		'k', '\x1b[A', preview_scroll_up { pos - 1 }
		'J', '\x1b[6~' { pos + step }
		'K', '\x1b[5~' { pos - step }
		'g' { 0 }
		'G' { count - 1 }
		else { return none }
	}
	return int_max(0, int_min(next, count - 1))
}

fn list_top(top int, sel int, count int, page int) int {
	return int_min(int_max(0, count - page), int_max(0, int_min(int_max(top, sel - page + 1), sel)))
}

fn list_frame(layout TuiLayout, headers []string, body []string, footers []string) []string {
	mut lines := headers[..layout.head].clone()
	for i in 0 .. layout.page { lines << if i < body.len { body[i] } else { '' } }
	lines << footers[footers.len - layout.foot..]
	return lines
}

struct TuiScreen {
mut:
	lines []string
	clipped map[string]string
	width int
}

// Address rows explicitly: no newlines, terminal wrapping, or full-screen clears.
// Updating only changed rows also makes a no-op reload produce no screen traffic.
fn (mut screen TuiScreen) render(lines []string, width int, height int) string {
	w, h := int_max(1, width), int_max(1, height)
	mut next := []string{len: h}
	mut clipped := map[string]string{}
	mut out := ''
	for i in 0 .. h {
		line := if i < lines.len { lines[i] } else { '' }
		// Reuse clipping even when scrolling moves a row to a different position.
		next[i] = if screen.width == w {
			screen.clipped[line] or { clip_line(line, line_width(w)) }
		} else { clip_line(line, line_width(w)) }
		clipped[line] = next[i]
		if screen.width != w || screen.lines.len != h || next[i] != screen.lines[i] {
			out += '\x1b[${i + 1};1H\x1b[0m${next[i]}\x1b[0m\x1b[K'
		}
	}
	screen.lines = next
	// Bound the cache to the current frame; old views and widths are discarded.
	screen.clipped = clipped
	screen.width = w
	// Disable autowrap during painting, including when a resize races this frame.
	return if out == '' { '' } else { '\x1b[?7l${out}\x1b[?7h' }
}

fn (mut screen TuiScreen) draw(lines []string, w int, h int) {
	out := screen.render(lines, w, h)
	nw, nh := terminal_size()
	if nw != w || nh != h {
		// A slow dialog may finish formatting after a resize. Discard that frame.
		screen.width = 0
		return
	}
	if out != '' {
		print(out)
		os.flush()
	}
}

const tui_enter = '\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h'
const tui_leave = '\x1b[0m\x1b[?7h\x1b[?1000l\x1b[?1006l\x1b[?25h\x1b[?1049l'

fn enter_tui_screen() {
	os.setenv('_GSADV_ALT_SCREEN', '1', true)
	print(tui_enter)
}

fn leave_tui_screen() {
	os.setenv('_GSADV_ALT_SCREEN', '0', true)
	print(tui_leave)
}

// Temporarily restore the invoking terminal before stopping for shell job control.
fn suspend_tui() {
	$if windows { return }
	cooked := os.getenv('_GSADV_TERMINAL_STATE')
	raw := os.exec(['stty', '-g'])
	if cooked == '' || raw.exit_code != 0 { return }
	alt := os.getenv('_GSADV_ALT_SCREEN') == '1'
	if alt {
		// Mode 47 switches buffers without clearing the cached alternate screen.
		print('\x1b[?25s\x1b[?1000s\x1b[?1006s\x1b[?1000l\x1b[?1006l\x1b[?25h\x1b[?47l')
		os.flush()
	}
	os.system_args(['stty', cooked])
	$if !windows { C.kill(C.getpid(), C.SIGSTOP) }
	os.system_args(['stty', raw.output.trim_space()])
	if alt {
		print('\x1b[?47h\x1b[?25r\x1b[?1000r\x1b[?1006r')
		os.flush()
	}
}

fn wrap_text(text string, width int) []string {
	mut lines := []string{}
	for line in text.split('\n') {
		mut part := ''
		mut used := 0
		for g in term.strip_ansi(clip_line(line, line.len)).graphemes() {
			cells := cell_width(g)
			if used + cells > width && part != '' {
				lines << part
				part, used = '', 0
			}
			part += if cells > width { '?' } else { g }
			used += int_min(cells, width)
		}
		lines << part
	}
	return lines
}

// Menus and confirmations can be read a page at a time at any terminal size.
fn tui_dialog(text string) string {
	mut screen := TuiScreen{}
	mut top := 0
	for {
		w, h := terminal_size()
		lines := wrap_text(text, line_width(w))
		page := int_max(1, h - 1)
		top = int_min(int_max(0, top), int_max(0, lines.len - page))
		mut frame := lines[top..int_min(lines.len, top + page)].clone()
		if h > 1 {
			for frame.len < page { frame << '' }
			frame << 'j/k: scroll; choose key; Enter/Esc: cancel'
		}
		screen.draw(frame, w, h)
		k := key(w, h)
		match k {
			'' {}
			'j', '\x1b[B' { top++ }
			'k', '\x1b[A' { top-- }
			'J', '\x1b[6~', ' ' { top += page }
			'K', '\x1b[5~' { top -= page }
			else { return k }
		}
	}
	return ''
}

fn tui_choice(title string, choices []string, current string) ?string {
	mut actions := []TuiAction{cap: choices.len}
	for i, option in choices { actions << TuiAction{key: choice_key(i), label: option} }
	pressed := action_panel(title, '', actions, choices.index(current))
	if pressed == '' { return none }
	return choices[actions.map(it.key).index(pressed)]
}

// Suggested actions depend on the advisory lifecycle, independently of CVE assignment.
fn advisory_actions(api Repository, a []string) []string {
	if a.len < 5 { return []string{} }
	mut actions := []string{}
	gitlab := api.provider == 'gitlab'
	if api.suggests_cve(a[1], a[2]) {
		actions << if gitlab { 'c CVE request instructions' } else { 'c request CVE' }
	}
	for action in api.suggested_actions(a[1]) {
		actions << match action {
			.draft { 'd accept as draft' }
			.reopen { if gitlab { 'd reopen issue' } else { 'd reopen as draft' } }
			.publish { 'p publish' }
			.close { if gitlab { 'x close issue' } else { 'x close' } }
		}
	}
	return actions
}

fn key_hints(items []string, width int) string {
	mut out := ''
	mut used := 0
	for item in items {
		space := if used == 0 { '' } else { ' ' }
		if used + space.len + term.printable_len(item) > width {
			break
		}
		out += space + term.bold(term.cyan(item.all_before(' '))) + ' ' +
			term.dim(item.all_after_first(' '))
		used += space.len + term.printable_len(item)
	}
	return out
}

// Catch SIGINT while the CLI child handles the operation. Unlike SIG_IGN, a caught
// handler resets on exec, so the child and its AI/editor still receive Ctrl+C.
fn wait_for_workflow(_ os.Signal) {}

fn tui_workflow(api Repository, launch WorkflowLaunch) !string {
	args := launch.args
	options := [...launch.initial, ...launch.settings.options()]
	terminal := os.exec(['stty', '-g'])
	if terminal.exit_code != 0 { return error('workflow requires an interactive terminal') }
	previous := os.signal_opt(.int, wait_for_workflow)!
	defer { os.signal_opt(.int, previous) or {} }
	dir := gsadv.create_temp_dir('gsadv-error-')!
	defer { os.rmdir_all(dir) or {} }
	failure := os.join_path(dir, 'error.txt')
	change_file := os.join_path(dir, 'change')
	mut env := os.environ()
	env['_GSADV_TUI_CHANGE'] = change_file
	env['GSADV_ERROR_FILE'] = failure
	if launch.agent != '' { env['GSADV_AI'] = launch.agent }
	if args[0] == 'pr-merge' { env['_GSADV_MERGE_BRANCH'] = launch.branch }
	repo_args := if api.repo == '' { []string{} } else { ['--provider', api.provider, '-r', api.url()] }
	mut process := os.new_process(os.executable())
	if launch.cwd != '' { process.set_work_folder(launch.cwd) }
	process.set_args([...repo_args, args[0], ...options, '--', ...args[1..]])
	process.set_environment(env)
	process.wait()
	code := process.code
	process.close()
	// An interrupted editor may leave echo/canonical input disabled.
	os.system_args(['stty', terminal.output.trim_space()])
	if code == 130 {
		return error_with_code('cancelled; recovery files, if created, are at the path printed above', 130)
	}
	if code != 0 {
		msg := (os.read_file(failure) or { '' }).trim_space()
		return error_with_code(if msg == '' { 'exited with status ${code}' } else { msg }, code)
	}
	return os.read_file(change_file) or { '' }
}

// The error of an action that was already shown with failure_prompt.
const shown_failure = 125

enum WorkflowState {
	cancelled
	finished
	detached
}

struct WorkflowResult {
	state WorkflowState
	change string
}

// Run a workflow and, with pause, keep its output on screen until it is acknowledged.
// On failure the user can edit the launch, retry or resume saved work.
fn workflow_pause(api Repository, pause bool, args ...string) !WorkflowResult {
	return workflow_pause_options(api, pause, [], ...args)
}

fn workflow_pause_options(api Repository, pause bool, initial []string, args ...string) !WorkflowResult {
	launch := workflow_launch(api, WorkflowLaunch{args: args, initial: initial}, '') or { return WorkflowResult{} }
	return run_workflow_launch(api, launch, pause)
}

fn run_workflow_launch(api Repository, first WorkflowLaunch, pause bool) !WorkflowResult {
	mut launch := first
	for {
		name := launch.args[0]
		change := tui_workflow(api, launch) or {
			if err.code() == 130 { return err }
			msg := err.msg()
			resume := resume_dir(msg)
			saved := resume != '' && (gsadv.agent_runs() or { []AgentRun{} }).any(it.recovery == resume && it.state in tui_failed_states)
			if retry := retry_workflow(api, launch, msg, resume, saved) {
				launch = retry
				continue
			}
			hint := if saved { 'L Failed · r resume | ' } else if resume != '' { 'gsadv resume ${os.quoted_path(resume)} | ' } else { '' }
			return error_with_code('${hint}${name} failed: ${msg.all_before('\n')}', shown_failure)
		}
		if launch.settings.background { return WorkflowResult{state: .detached} }
		if pause { pause_key(term.green('${name} done.') + ' Press Enter to return: ') }
		return WorkflowResult{state: .finished, change: change}
	}
	return WorkflowResult{}
}

// The recovery directory named by a "Resume without AI" hint, unquoted.
fn resume_dir(msg string) string {
	for line in msg.split_into_lines() {
		if !line.starts_with('Resume without AI: gsadv resume ') { continue }
		dir := line.all_after('gsadv resume ').trim_space()
		if dir.len >= 2 && dir[0] == `'` && dir[dir.len - 1] == `'` {
			return dir[1..dir.len - 1].replace("'\\''", "'")
		}
		return dir
	}
	return ''
}

// Keep the failed launch intact until the user confirms a new attempt.
fn retry_workflow(api Repository, launch WorkflowLaunch, msg string, resume string, saved bool) ?WorkflowLaunch {
	name := launch.args[0]
	merge := name == 'pr-merge'
	agent := if launch.agent == '' { gsadv.project_setting('ai') } else { launch.agent }
	keep := !merge && resume != '' && agent == gsadv.agents[0]
		&& claude_session(os.join_path(resume, 'claude.jsonl')) != ''
	committed := merge && resume != '' && os.is_file(os.join_path(resume, 'squash.commit'))
	separate := merge && !committed && !launch.settings.worktree
	unfinished := separate && launch.unfinished_squash()
	mut hints := if committed { []string{} } else { ['r retry'] }
	if unfinished { hints[0] = 'r retry after reviewing the destination' }
	if separate { hints << 'w retry in new worktree (separate branch)' }
	if resume != '' { hints << if merge { 'u inspect squash' } else { 'u resume without AI' } }
	if keep { hints << 'c continue with the AI' }
	if !committed && launch.configurable() {
		hints << 'T retry options'
		if merge { hints << 'c choose merge destination' }
		if launch.settings.isolation != 'box' { hints << 'a change agent' }
		hints << 'e edit context'
		if merge { hints << if launch.settings.follow_up_commit { 'o switch to one squash commit' } else { 'o select a separate follow-up commit' } }
	}
	for {
		pressed := failure_prompt(name, msg, hints, saved)
		match pressed {
			'r', 'T', 'a', 'e', 'o' {
				if pressed == 'r' && !unfinished { return launch }
				if changed := workflow_launch(api, launch, pressed) { return changed }
			}
			'w' { return WorkflowLaunch{...launch, settings: LaunchSettings{...launch.settings, worktree: true}} }
			'u', 'c' {
				if merge && pressed == 'c' {
					if changed := workflow_launch(api, launch, 'c') { return changed }
					continue
				}
				recovery := WorkflowLaunch{args: [if pressed == 'u' { 'resume' } else { 'continue' }, resume], agent: launch.agent}
				if !merge { return recovery }
				tui_workflow(api, recovery) or { println(err.msg()) }
				pause_key('Press Enter to return to retry options: ')
			}
			else { return none }
		}
	}
	return none
}

// Keep each shortcut visible even if the terminal cannot fit them on one line.
fn failure_prompt(name string, msg string, hints []string, saved bool) string {
	println('')
	println(term.bold(term.red('✗ ${name} failed')))
	for line in msg.split_into_lines() {
		if !saved || !line.starts_with('Resume without AI:') { println(line) }
	}
	if saved {
		println(term.cyan('Later: L opens Failed · r resume or inspect' +
			if hints.any(it.starts_with('T ')) { ' · T retry' } else { '' }))
	}
	for hint in hints {
		println(term.bold(term.cyan(hint.all_before(' '))) + ' ' + hint.all_after_first(' '))
	}
	println('Enter return')
	return pause_key('> ', ...hints.map(it.all_before(' ')))
}

// Read one key; Enter, Esc and Ctrl+C return an empty string.
fn pause_key(prompt string, allowed ...string) string {
	terminal := os.exec(['stty', '-g'])
	if terminal.exit_code != 0 { return '' }
	os.system_args(['stty', '-icanon', '-echo', '-isig', 'min', '0', 'time', '2'])
	defer {
		os.system_args(['stty', terminal.output.trim_space()])
		println('')
	}
	print(prompt)
	os.flush()
	for {
		w, h := terminal_size()
		k := key(w, h)
		if k in ['\n', '\r', '\x1b', '\x03', '\x04'] || (allowed.len > 0 && k == 'q') { return '' }
		if k != '' && (allowed.len == 0 || k in allowed) { return k }
	}
	return ''
}

// A cancellable line prompt, with the same key handling as the TUI forms.
fn action_input(prompt string) ?string {
	terminal := os.exec(['stty', '-g'])
	if terminal.exit_code != 0 || os.system_args(['stty', '-icanon', '-echo', '-isig', 'min', '0', 'time', '2']) != 0 {
		return none
	}
	defer {
		os.system_args(['stty', terminal.output.trim_space()])
		println('')
	}
	mut input := LineInput{}
	for {
		w, h := terminal_size()
		line, column := input.render(prompt, line_width(w))
		print('\x1b[?7l\r${line}\x1b[K\x1b[${int_min(w, column)}G\x1b[?7h')
		os.flush()
		match input.handle(key(w, h)) {
			.cancel { return none }
			.accept { return input.text }
			.editing {}
		}
	}
	return none
}

// Interactive actions start in cooked mode; input is a commit or URL.
fn run_tui_action(k string, api Repository, id string, input string, cached TuiPreviewResult) !WorkflowResult {
	match k {
		'V' { return advisory_tui(api, id, 'v') }
		'Y' { return advisory_tui(api, id, 'r') }
		'C' {
			credits_tui(api, id)!
			return WorkflowResult{state: .finished, change: 'advisory'}
		}
		'e' {
			return advisory_tui(api, id, k)
		}
		'r' {
			if input == '' { return advisory_tui(api, id, k) }
			return workflow_pause(api, true, 'review', input)
		}
		'R' {
			command := if api.source(input)!.kind == 'issues' { 'issue-review' } else { 'pr-review' }
			return workflow_pause(api, true, command, input)
		}
		'M' {
			return workflow_pause(api, true, 'pr-merge', input)
		}
		'Z' {
			return workflow_pause_options(api, true, ['--diff'], 'pr-chat', input)
		}
		'A' {
			return workflow_pause(api, true, 'pr-chat', input)
		}
		'D' {
			return workflow_pause(api, true, 'comment', input)
		}
		'Q' {
			return workflow_pause_options(api, true, ['--quick'], 'pr-review', input)
		}
		'f' {
			return workflow_pause(api, true, 'issue-fix', input)
		}
		'B' {
			return workflow_pause(api, true, 'issue-related', input)
		}
		'T' { return workflow_pause(api, true, 'classify', input) }
		'b' {
			if input == '' {
				return advisory_tui(api, id, k)
			} else {
				return similar_tui(api, input)
			}
		}
		'import' {
			return workflow_pause(api, true, 'import', input)
		}
		'N' {
			return workflow_pause(api, true, 'new')
		}
		'n' {
			args := if input != '' {
				input
			} else {
				action_input('commit or issue/PR URL [context] (Ctrl+C/Esc cancels): ') or { return WorkflowResult{} }
			}
			trimmed := args.trim_space()
			if trimmed == '' { return WorkflowResult{} }
			ctx := if trimmed.contains(' ') { trimmed.all_after_first(' ') } else { '' }
			return workflow_pause(api, true, 'new', trimmed.all_before(' '), ctx)
		}
		'v' {
			if input == '' {
				return advisory_tui(api, id, 'v', cached.text)
			}
			if cached.text != '' {
				view_text(cached.text, cached.vf)!
				return WorkflowResult{state: .finished}
			}
			if !input.starts_with('https://') {
				view_text(gsadv.local_commit_text(input)!, .diff)!
				return WorkflowResult{state: .finished}
			}
			s := api.source(input)!
			if s.kind in ['pull', 'merge_requests'] {
				diff := api.pr_diff(s.ref)!
				view_text(if diff.trim_space() == '' { 'No changes in this diff.' } else { diff }, .diff)!
			} else {
				view_text(api.source_text(s, false)!, .markdown)!
			}
		}
		else { return error('Unknown action ${k}') }
	}
	return WorkflowResult{state: .finished}
}

fn similar_tui(api Repository, input string) !WorkflowResult {
	return workflow_pause(api, true, 'similar', input)
}

// Stay on the same advisory while viewing, editing, reviewing and finding related bugs.
fn advisory_tui(api Repository, id string, first string, supplied ...string) !WorkflowResult {
	mut action := first
	mut content := supplied[0] or { '' }
	mut impact := ''
	for {
		match action {
			'v' {
				text := if content == '' { api.advisory_document(id)! } else { content }
				view_text(text, .advisory)!
				content = ''
			}
			'e' {
				edited := workflow_pause(api, false, 'edit', id)!
				if edited.change != '' { impact = edited.change }
			}
			'b' {
				result := similar_tui(api, id)!
				if result.state != .finished { return WorkflowResult{...result, change: impact} }
			}
			'r' {
				result := workflow_pause(api, false, 'review', id)!
				if result.state != .finished { return WorkflowResult{...result, change: impact} }
				if result.change != '' { impact = result.change }
			}
			else {}
		}
		action = action_input('[v]iew advisory, [r] AI review, [b] similar bugs, [e]dit. Press Enter to return: ') or { '' }
		if action !in ['v', 'r', 'b', 'e'] { break }
	}
	return WorkflowResult{state: .finished, change: impact}
}

// Poll one event against the painted size, including resizes during rendering.
fn key(w int, h int) string {
	for {
		s := poll_key(false)
		if s != '' { return s }
		nw, nh := terminal_size()
		if nw != w || nh != h { return '' }
	}
	return ''
}

const preview_scroll_up = 'wheel up'
const preview_scroll_down = 'wheel down'

// A terminal read timeout also wakes the list to collect background results.
fn poll_key(split bool) string {
	for {
		mut s, _ := os.fd_read(0, 1)
		if s == '\x1a' {
			suspend_tui()
			return ''
		}
		if s == '\x1b' {
			// Read one complete escape sequence, leaving queued events for the next call.
			for s.len < 64 {
				c, _ := os.fd_read(0, 1)
				if c == '' {
					break
				}
				s += c
				if s in ['\x1b[', '\x1bO'] {
					continue
				}
				if s.starts_with('\x1b[M') {
					// Legacy mouse reports have three bytes after CSI M.
					if s.len < 6 {
						continue
					}
				} else if s.starts_with('\x1b[') && (c[0] < 0x40 || c[0] > 0x7e) {
					continue
				}
				break
			}
		}
		if s.starts_with('\x1b[<') || s.starts_with('\x1b[M') {
			mut button := -1
			if s.starts_with('\x1b[M') && s.len == 6 {
				button = int(s[3]) - 32
			} else if s.starts_with('\x1b[<') && s.ends_with('M') {
				fields := s[3..s.len - 1].split(';')
				if fields.len == 3 {
					button = fields[0].int()
				}
			}
			// Ignore clicks, releases and horizontal scrolling; strip Shift/Alt/Ctrl.
			match button & ~28 {
				64 { return if split { preview_scroll_up } else { 'k' } }
				65 { return if split { preview_scroll_down } else { 'j' } }
				else { continue }
			}
		}
		if s != '' {
			if s.len == 1 && s[0] >= 0xc2 && s[0] <= 0xf4 {
				length := if s[0] < 0xe0 { 2 } else if s[0] < 0xf0 { 3 } else { 4 }
				for s.len < length {
					c, _ := os.fd_read(0, 1)
					if c == '' { break }
					s += c
				}
			}
			return s
		}
		return ''
	}
	return ''
}

// These forms stay in raw mode: Escape/Ctrl+C cancels a form, preserving staged edits.
fn tui_input(title string, prompt string, current string, ascii_only bool) ?string {
	print('\x1b[?25h\x1b[?1000l\x1b[?1006l')
	defer { print('\x1b[?25l\x1b[?1000h\x1b[?1006h') }
	mut screen := TuiScreen{}
	mut input := new_line_input(current, ascii_only)
	for {
		w, h := terminal_size()
		layout := tui_layout(h, 1, 1)
		line, column := input.render(prompt, line_width(w))
		screen.draw(list_frame(layout, [title], [line],
			['Enter: next   Esc/Ctrl+C: cancel   Ctrl+W: delete word   Ctrl+U: clear']), w, h)
		print('\x1b[${layout.head + 1};${int_min(w, column)}H')
		os.flush()
		match input.handle(key(w, h)) {
			.cancel { return none }
			.accept { return input.text }
			.editing {}
		}
	}
	return none
}

fn tui_edit_source(api Repository, input string, field SourceField, cooked_state string) !bool {
	s := api.source(input)!
	current := api.source_field(s, field)!
	value := if field == .title {
		title := tui_input('Edit title for ${s.url}', 'Title: ', current, false) or { return false }
		if title == current { return false }
		trimmed := title.trim_space()
		if trimmed == '' { return error('Title cannot be empty.') }
		trimmed
	} else {
		edit_document(current, cooked_state)!
	}
	if value == current { return false }
	mut confirmation := match field {
		.title { 'Save title for ${s.url}? [y/N]\n\n${value}' }
		.description {
			verb := if value.trim_space() == '' { 'Clear' } else { 'Save' }
			'${verb} description for ${s.url}? [y/N]'
		}
	}
	for tui_dialog(confirmation) == 'y' {
		api.update_source_field(s, field, value) or {
			confirmation = 'Could not save ${field}. Press y to retry or Esc to cancel.\n\n${err}'
			continue
		}
		return true
	}
	return false
}

fn credit_login(current string) ?string {
	login := tui_input('Credit a GitHub user', 'Username: ', current, true)?
	if login.trim_space() == '' { return none }
	return login
}

fn credit_role_picker(current string) ?string {
	mut options := []TuiAction{cap: gsadv.credit_roles.len}
	for i, role in gsadv.credit_roles {
		options << TuiAction{key: choice_key(i), label: '${role.typ:-23} ${role.description}', detail: role.description}
	}
	selected := action_panel('Available credit roles', '', options, gsadv.credit_roles.map(it.typ).index(current))
	i := options.map(it.key).index(selected)
	if i < 0 { return none }
	return gsadv.credit_roles[i].typ
}

fn credits_tui(api Repository, id string) ! {
	terminal := os.exec(['stty', '-g'])
	if terminal.exit_code != 0 { return error('credits screen requires an interactive terminal') }
	mut credits := api.credits(id)!
	mut saved := credits.clone()
	// Read Ctrl+C as a key so exiting with unsaved changes offers save/discard/cancel.
	os.system_args(['stty', '-icanon', '-echo', '-isig', 'min', '0', 'time', '2'])
	enter_tui_screen()
	defer {
		leave_tui_screen()
		os.flush()
		os.system_args(['stty', terminal.output.trim_space()])
	}
	mut sel := 0
	mut top := 0
	mut status := ''
	mut screen := TuiScreen{}
	for {
		w, h := terminal_size()
		width := line_width(w)
		layout := tui_layout(h, 3, 4)
		page := layout.page
		sel = int_min(int_max(0, sel), int_max(0, credits.len - 1))
		top = list_top(top, sel, credits.len, page)
		dirty := credits != saved
		headers := [term.bold('Credits | ${api.repo} | ${id}'),
			'${credits.len} entries' + if dirty { ' | unsaved changes' } else { ' | saved' },
			'${'GITHUB USER':-24} ROLE']
		mut body := []string{}
		for i in top .. int_min(credits.len, top + page) {
			line := if w < 50 { '@${credits[i].login} ${credits[i].typ}' } else {
				'${'@' + credits[i].login:-24} ${credits[i].typ}'
			}
			body << if i == sel { term.inverse(line) } else { line }
		}
		if credits.len == 0 { body << 'No credits yet. Press a to add a person.' }
		description := if credits.len > 0 {
			gsadv.credit_description(credits[sel].typ)
		} else {
			'One person can have several roles.'
		}
		screen.draw(list_frame(layout, headers, body, [description, status,
			key_hints(['a add', 'e edit', 'd delete', 's save', '? roles', 'q back'], width),
			key_hints(['q back', 'j/k move', 'enter edit', 'u undo all', 'Esc back'], width)]), w, h)
		mut k := key(w, h)
		mut leave := false
		if k == '' { continue }
		status = ''
		if k in ['q', '\x1b', '\x03'] {
			if !dirty { return }
			screen.width = 0
			match tui_dialog('Unsaved credits: [s]ave and exit, [d]iscard, [c]ancel: ') {
				'd' { return }
				's' {
					k = 's'
					leave = true
				}
				else { continue }
			}
		}
		if next := list_move(k, sel, credits.len, 10) { sel = next; continue }
		match k {
			'?' {
				screen.width = 0
				credit_role_picker('') or {}
			}
			'a', 'e', '\n', '\r' {
				if k != 'a' && credits.len == 0 { continue }
				index := if k == 'a' { -1 } else { sel }
				old := if index < 0 { Credit{} } else { credits[index] }
				screen.width = 0
				login := credit_login(old.login) or { continue }
				typ := credit_role_picker(old.typ) or { continue }
				credits = gsadv.change_credit(credits, index, Credit{login, typ}) or {
					status = err.msg()
					continue
				}
				if index < 0 { sel = credits.len - 1 }
				status = 'Credit staged; press s to save to GitHub.'
			}
			'd', 'x' {
				if credits.len > 0 {
					credits.delete(sel)
					status = 'Credit removed locally; s saves, u undoes all changes.'
				}
			}
			'u' {
				credits = saved.clone()
				status = 'Unsaved changes undone.'
			}
			's' {
				if !dirty {
					status = 'No changes to save.'
					continue
				}
				api.update_credits(id, credits) or {
					status = 'Save failed; edits kept: ' + err.msg().replace('\n', ' ')
					continue
				}
				saved = credits.clone()
				status = 'Credits saved.'
				if leave { return }
			}
			else {}
		}
	}
}

const tui_background_run_hint = '🤖 Started background run | W run · L Failed'

fn list_tabs(api Repository, lists []TuiList, loaded []bool, project_only []bool, repo_pending bool) []TuiTab {
	records_title := if api.provider == 'gitlab' { 'disclosures' } else { 'advisories' }
	prs_title := if api.provider == 'gitlab' { 'MRs' } else { 'PRs' }
	mut tabs := [
		TuiTab{records_title, '🛡️', 'S', '${lists[0].visible.len} (${lists[0].state})'},
		TuiTab{'commits', '📜', 'C', '${lists[1].visible.len}'},
		TuiTab{'issues', '🐛', 'I', '${lists[2].visible.len} (${lists[2].state})'},
		TuiTab{prs_title, '🔀', 'P', '${lists[3].visible.len} (${lists[3].state})'},
		TuiTab{'Reports', '📋', 'R', '${lists[4].visible.len} (${lists[4].state})'},
		TuiTab{'Follow-ups', '📌', 'F', '${lists[tui_follow_ups].visible.len} (${lists[tui_follow_ups].state})'},
		TuiTab{'Unstaged', '✏️', 'U', '${lists[tui_unstaged].visible.len}'},
		TuiTab{'Agents', '🤖', 'A', '${lists[tui_agents].visible.len} (${lists[tui_agents].state})'},
		TuiTab{'Failed', '❌', '!', '${lists[tui_failed].visible.len} (${lists[tui_failed].state})'},
	]
	for v in tui_run_tabs {
		if !project_only[v] { tabs[v].details += ' · all projects' }
	}
	for v in 0 .. tabs.len {
		if !loaded[v] { tabs[v].details += if v !in [1, 4, tui_follow_ups] && api.repo == '' && !repo_pending { ' unavailable' } else { ' loading...' } }
	}
	return tabs
}

fn show_key_help(api Repository, entry_actions []TuiAction, view int, split bool, title string) {
	action_help := tui_action_help(entry_actions, view, split)
	review_help := if view == 3 && api.provider == 'github' {
		'\n\n' + [PrReviewStatus.waiting, .feedback, .changes, .rereview, .approved, .draft, .merged, .closed]
			.map(review_symbol(it) + ' ' + review_hint(it)).join('\n')
	} else { '' }
	preview_up := if view == tui_unstaged { '' } else { ' · p scrolls up' }
	tui_dialog('Keys for ${title}\n\n${action_help}\n\n' +
		'List navigation · Tab/Shift-Tab or h/l change tabs · j/k or arrows move · J/K jump ten rows · g/G first/last\n' +
		'H Commits · L Failed · Enter opens a preview · / filters the list\n' +
		'In a preview, Enter/n scroll down${preview_up}.\n' +
		if view == 3 { 'Inside a PR/MR preview, Tab/Shift-Tab cycle Description, Comments, Diff and Agent.\n' } else { '' } +
		'a actions · q back or quit\n\nAgent: ${gsadv.project_setting('ai')}${review_help}')
}

fn list_key_hints(entry_actions []TuiAction, view int, project_only bool, selected int, active_entries [][]string, state_count int) []string {
	mut list_hints := ['a actions', 'Tab tabs', '/ filter']
	if entry_actions.any(it.key == 'f') { list_hints << 'f fix' }
	if entry_actions.any(it.key == 'F') { list_hints << 'F quickfix' }
	if view == tui_failed {
		if entry_actions.any(it.key == 'r') { list_hints << if active_entries[selected][2] == 'pr-merge' { 'r inspect squash' } else { 'r resume' } }
		if entry_actions.any(it.key == 'T') { list_hints << 'T retry' }
	}
	if view in [0, 1, 4] { list_hints << 'P progress' }
	if view in tui_run_tabs { list_hints << if project_only { 'P all projects' } else { 'P this project' } }
	if view in [0, 1, 4] && selected >= 0 { list_hints << 'O links' }
	if view in [0, 4] { list_hints << 'S sort' }
	if selected >= 0 { list_hints << 'Enter preview' }
	if state_count > 1 { list_hints << '= state' }
	list_hints << ['? help', 'q quit']
	return list_hints
}

fn tui_columns(view int, w int) string {
	return if view == 0 {
		advisory_columns(w)
	} else if view == 4 {
		report_columns(w)
	} else if view == tui_follow_ups {
		if w < 60 { 'ITEM' } else { '${"SOURCE FINDING":-20} ITEM' }
	} else if view == tui_unstaged {
		'SOURCE / REVIEW'
	} else if view in tui_run_tabs {
		'${'DATE':-10} ${'STATE':-12} TASK / TARGET'
	} else if view == 1 {
		commit_columns(w)
	} else {
		tracker_columns(w)
	}
}

fn tui(label_override ?string) {
	mut api := Repository{}
	mut label := label_override or { '' }
	mut label_known := label_override != none
	saved := os.exec(['stty', '-g']).output.trim_space()
	raw := fn () {
		os.system_args(['stty', '-icanon', '-echo', '-isig', 'min', '0', 'time', '1'])
		enter_tui_screen()
	}
	cooked := fn [saved] () {
		leave_tui_screen()
		os.flush()
		os.system_args(['stty', saved])
	}
	defer { cooked() }
	mut advs := [][]string{}
	mut cms := [][]string{}
	mut items := [][]string{}
	mut prs := [][]string{}
	mut reports := [][]string{}
	mut progress := TuiProgress{}
	mut follow_ups := [][]string{}
	mut drafts := [][]string{}
	mut drafts_checked := time.now()
	mut agent_rows := [][]string{}
	mut local_project := ''
	mut source_runs := map[string]AgentRun{}
	mut pending_drafts_by_run := map[string]bool{}
	mut pr_preview_runs := []AgentRun{}
	mut agents_checked := time.now().add(-time.second)
	mut agent_focus := ''
	mut agent_reveal := ''
	mut project_only := []bool{len: tui_tab_order.len}
	mut linked_project := ''
	mut job_started := false
	mut draft_source := ''
	mut draft_focus := ''
	mut reports_dir := ''
	mut report_dirs := 0
	mut report_revision := 0
	mut git_status := 'loading...'
	mut loader := TuiLoader{}
	mut sources := TuiSourceLoader{}
	mut pr_reviews := TuiPrReviews{}
	mut source_revisions := [-1, -1]
	action_results := chan TuiActionResult{cap: 1}
	mut pending_action := ''
	mut loaded := []bool{len: tui_tab_order.len}
	for v in tui_run_tabs {
		loaded[v] = true
		project_only[v] = true
	}
	mut lists := []TuiList{len: tui_tab_order.len}
	mut changed := []bool{len: tui_tab_order.len, init: true}
	mut links := TuiLinks{}
	mut view := 4 // 0 advisories, 1 git, 2 issues, 3 PRs/MRs, 4 reports
	mut view_chosen := false
	mut sel := []int{len: tui_tab_order.len}
	mut top := []int{len: tui_tab_order.len}
	mut status := ''
	mut marks := map[string]Mark{}
	mut marks_stamp := ''
	mut marks_checked := time.now()
	mut states_checked := time.now()
	mut state_filters := []int{len: tui_tab_order.len}
	mut queries := []string{len: tui_tab_order.len}
	mut grep := ''
	mut screen := TuiScreen{}
	mut preview := TuiPreview{}
	mut content_cache := map[string]TuiPreviewResult{}
	mut split := false
	raw()
	loader.request(api, .reports, false)
	loader.request(api, .follow_ups, false)
	loader.request(api, .commits, false)
	loader.request(api, .git_status, false)
	loader.request(api, .repository, false)
	if !label_known { loader.request(api, .issue_label, false) }
	for {
		mut agents_refreshed := false
		if pr_reviews.poll() { lists[3].formatted.clear() }
		if job_started {
			status = if view == tui_failed { '🤖 Started background run | Shift-Tab Agents' }
				else if view == tui_agents { '🤖 Started background run' } else { tui_background_run_hint }
			agents_checked = time.now().add(-time.second)
			job_started = false
		}
		focus_agent := agent_focus != ''
		// Track identity across refreshes that can change the display order.
		keep := {
			0: lists[0].selected_id(advs, sel[0])
			4: if view_chosen { lists[4].selected_id(reports, sel[4]) } else { '' }
			tui_follow_ups: lists[tui_follow_ups].selected_id(follow_ups, sel[tui_follow_ups])
			tui_agents: if focus_agent { agent_focus } else { lists[tui_agents].selected_id(agent_rows, sel[tui_agents]) }
			tui_failed: lists[tui_failed].selected_id(agent_rows, sel[tui_failed])
			tui_unstaged: draft_focus
		}
		if focus_agent {
			agent_reveal, agent_focus = agent_focus, ''
			view = tui_agents
			split = false
			preview = TuiPreview{}
			agents_checked = time.now().add(-time.second)
		}
		mut completed := TuiActionResult{}
		if action_results.try_pop(mut completed) == .success {
			pending_action = ''
			status = completed.message
			if source := completed.source {
				if completed.state != '' {
					if source.kind == 'issues' {
						if mark_tracker_state(mut items, source.url, completed.state) { changed[2] = true }
					} else if mark_tracker_state(mut prs, source.url, completed.state) { changed[3] = true }
				}
				// A comment may have succeeded even if the close failed.
				sources.request(api, label, state_filters, true)
				if api.provider == 'gitlab' && source.kind == 'issues' {
					content_cache.delete('0:GL-${source.ref}:')
					loader.request(api, .advisories, true)
				}
				continue
			}
			content_cache.delete('0:${completed.id}:')
			if status.starts_with('CVE request accepted;') || status.starts_with('advisory updated;') {
				// Apply confirmed changes by ID even if the subsequent refresh fails.
				for mut a in advs {
					if a.len >= 5 && a[0] == completed.id {
						match completed.key {
							'a', 'c' { a[2] = 'requested*' }
							'd', 'p', 'x' { a[1] = completed.state }
							else {}
						}
					}
				}
				changed = []bool{len: tui_tab_order.len, init: true}
				if status.starts_with('CVE request accepted;') {
					status = 'CVE request accepted. Assignment is asynchronous. Press . to reload or s for status'
				}
			}
			loader.request(api, .advisories, true)
		}
		for {
			result := loader.poll(api) or { break }
			// A late load failure must not hide an action result or cancellation.
			if result.error != '' && status == '' {
				status = '${result.kind}: ' + result.error.replace('\n', ' ')
				if result.kind == .repository { status += '. Use -r owner/repo or GSADV_REPO. Press . to retry.' }
			}
			match result.kind {
				.repository {
					if result.error == '' {
						api = result.repository
						state_filters[0], state_filters[2], state_filters[3] = 0, 0, 0
						loader.request(api, .advisories, false)
						if label_known { sources.request(api, label, state_filters, false) }
						marks = api.marks() or { status = 'local marks: ${err}'; map[string]Mark{} }
						marks_stamp = api.marks_stamp()
						changed = []bool{len: tui_tab_order.len, init: true}
					}
				}
				.advisories {
					if result.error == '' && result.rows != advs {
						advs = result.rows
						links = advisory_links(advs)
						links.index_commits(cms)
						changed = []bool{len: tui_tab_order.len, init: true}
					} else if result.error != '' && !loaded[0] {
						advs = [['error:', result.error]]
						changed[0] = true
					}
					loaded[0] = true
				}
				.commits {
					grep = result.text
					if result.error == '' && (result.rows != cms || result.tags != lists[1].tags) {
						cms, changed[1] = result.rows, true
						links.index_commits(cms)
						changed[0] = true
						lists[1].tags = result.tags
					} else if result.error != '' && !loaded[1] {
						cms, changed[1] = [['error:', result.error]], true
					}
					loaded[1] = true
				}
				.git_status { git_status = result.text }
				.reports {
					reports_dir = result.text
					if result.partial {
						report_dirs = result.dirs
						if !loaded[4] && result.rows.len > 0 {
							reports << result.rows
							sort_reports(mut reports)
							changed[4] = true
						}
						continue
					}
					if result.rows != reports {
						reports, changed[4] = result.rows, true
					}
					if !loaded[4] && !view_chosen && reports.len == 0 { view = 0 }
					loaded[4] = true
					report_dirs = 0
					report_revision++
					states_checked = time.now()
				}
				.follow_ups {
					if result.rows != follow_ups {
						follow_ups, changed[tui_follow_ups] = result.rows, true
					}
					loaded[tui_follow_ups] = true
				}
				.report_states {
					if result.report_revision == report_revision {
						mut resort := false
						for index, entry in result.report_updates {
							resort = resort || reports[index][1] != entry[1]
							reports[index] = entry
							changed[4] = true
						}
						if resort { sort_reports(mut reports) }
					}
				}
				.issue_label {
					if !label_known { label, label_known = result.text, true }
					if api.repo != '' { sources.request(api, label, state_filters, false) }
				}
			}
		}
		if api.repo != '' {
			if view == 3 { sources.refresh_prs(api, issue_query(api, label, view, state_filters[view])) }
			failure := sources.poll(api)
			if failure != '' && status == '' { status = failure }
			for v in [2, 3] {
				list := sources.list(issue_query(api, label, v, state_filters[v])) or { continue }
				loaded[v] = list.done || list.retain
				if source_revisions[v - 2] != list.revision {
					source_revisions[v - 2], changed[v] = list.revision, true
					if v == 2 {
						items = list.rows.filter(it.len >= 5 && it[2] == 'issue')
					} else {
						prs = list.rows.filter(it.len >= 5 && it[2] in ['PR', 'MR'])
					}
				}
			}
		}
		// Other gsadv processes share the marks; pick up their changes.
		if time.since(marks_checked) >= time.second {
			marks_checked = time.now()
			if api.repo != '' {
				stamp := api.marks_stamp()
				if stamp != marks_stamp {
					marks_stamp = stamp
					marks = api.marks() or { status = 'local marks: ${err}'; marks.clone() }
					changed = []bool{len: tui_tab_order.len, init: true}
				}
			}
		}
		if api.repo != '' && (view in [3, tui_unstaged] || !loaded[tui_unstaged])
			&& time.since(drafts_checked) >= time.second {
			drafts_checked = time.now()
			fresh := review_rows(api) or {
				if status == '' { status = 'review drafts: ${err}' }
				drafts
			}
			if fresh != drafts { drafts, changed[tui_unstaged] = fresh.clone(), true }
			loaded[tui_unstaged] = true
		}
		run_project := '${api.provider}:${api.host}/${api.repo}'.to_lower()
		if time.since(agents_checked) >= time.second {
			agents_checked = time.now()
			agents_refreshed = true
			if runs := gsadv.agent_runs() {
				pr_preview_runs = runs.clone()
				if local_project == '' && runs.any(os.is_abs_path(it.project)) { local_project = gsadv.project_root() }
				fresh := agent_tui_rows(runs)
				if fresh != agent_rows || linked_project != api.url() {
					if linked_project == api.url() {
						mut refresh_tracker := false
						for run in runs {
							if !run.detached || run.kind !in ['pr-review', 'fix'] || run.state != 'completed'
								|| run.project.to_lower() != run_project
								|| agent_rows.any(it[0] == run.id && it[1] == 'completed')
								|| !os.is_file(os.join_path(run.recovery, 'posted.txt')) { continue }
							refresh_tracker = true
							if view == 3 && split && preview.ref == run.target && preview.pr_kind == .comments {
								preview = start_preview(view, preview.seen_row, content_cache, .comments) or { TuiPreview{} }
							}
						}
						if refresh_tracker { sources.request(api, label, state_filters, true) }
					}
					linked_project = api.url()
					new_runs := gsadv.agent_source_runs(runs, api, local_project)
					for target_url, old in source_runs {
						if old.active() && !new_runs[target_url].active() {
							if old.kind in ['fix', 'quickfix', 'similar'] && os.is_abs_path(old.target) {
								loader.request(api, .reports, true)
								if old.kind != 'similar' { loader.request(api, .follow_ups, true) }
							}
							if old.worktree == '' && old.isolation.kind != 'pmai-box' &&
								old.kind in ['fix', 'quickfix', 'pr-merge', 'issue-fix', 'follow-up'] {
								loader.request(api, .git_status, true)
								if old.kind in ['fix', 'quickfix', 'pr-merge'] { loader.request(api, .commits, true) }
							}
						}
					}
					source_runs = new_runs.clone()
					pending_drafts_by_run.clear()
					for entry in fresh {
						if entry[10] != '' { pending_drafts_by_run[entry[0]] = true }
					}
					for v in [0, 1, 2, 3, 4, tui_follow_ups] { lists[v].formatted.clear() }
					agent_rows = fresh.clone()
					for v in tui_run_tabs { changed[v] = true }
				}
			} else {
				status = 'Agent runs: ${err}'
			}
		}
		// Fix runs, here or in other terminals, change a report's state.
		if view == 4 && loaded[4] && time.since(states_checked) >= time.second {
			states_checked = time.now()
			loader.request_report_states(reports, report_revision)
		}
		filters := tui_states(api, view)
		w, h := terminal_size()
		width := line_width(w)
		list_h := if split { int_min(int_max(1, h / 3), h - 1) } else { h }
		layout := if list_h == 0 { TuiLayout{} } else if split { tui_layout(list_h, 2, 0) } else { tui_layout(h, 3, 2) }
		entries_by_view := [advs, cms, items, prs, reports, follow_ups, drafts, agent_rows, agent_rows]
		refresh_progress := progress.active && (changed[view] || progress.rows.len == 0)
		for v, entries in entries_by_view {
			if changed[v] {
				lists[v].rebuild(entries, advs, links, v)
				lists[v].mark(entries, marks, v)
				if v in [0, 1, 4] { lists[v].prepare_work(entries, advs, links) }
				if v in [2, 3] && api.repo != '' { lists[v].mark_unread(entries, api.seen()) }
			}
			lists[v].filter(entries, if v == tui_unstaged && draft_source != '' { '' } else { queries[v] }, tui_states(api, v)[state_filters[v]],
				if v == tui_unstaged { draft_source } else { '' },
				if v in tui_run_tabs && project_only[v] { '${run_project}\n${local_project}' } else { '' },
				if v == tui_agents { agent_reveal } else { '' })
			if changed[v] || (v == tui_agents && focus_agent) || (v == tui_unstaged && draft_focus != '') {
				if keep[v] != '' {
					for pos, index in lists[v].visible {
						if tui_entry_id(v, entries[index]) == keep[v] { sel[v] = pos; break }
					}
				}
				changed[v] = false
			}
		}
		draft_focus = ''
		visible := lists.map(it.visible)
		advisory_matches := lists[0].matches
		page := layout.page
		n := visible[view].len
		sel[view] = if n == 0 { 0 } else { int_min(int_max(sel[view], 0), n - 1) }
		active_entries := entries_by_view[view]
		mut selected := if n > 0 { visible[view][sel[view]] } else { -1 }
		if split && preview.ref == '' && selected >= 0 {
			if loaded_preview := start_preview(view, active_entries[selected], content_cache, preview.pr_kind) {
				preview = loaded_preview
			}
		}
		if split && preview.ref != '' && selected >= 0 && tui_entry_id(view, active_entries[selected]) != preview.ref {
			// A refresh or a shared mark can move the item while its preview is open.
			selected = -1
			for i, index in visible[view] {
				if tui_entry_id(view, active_entries[index]) == preview.ref {
					sel[view], selected = i, index
					break
				}
			}
		}
		if split && view == 3 && selected >= 0 && preview.cache_key != preview_cache_key(view, active_entries[selected], preview.pr_kind) {
			if mut updated := start_preview(view, active_entries[selected], content_cache, preview.pr_kind) {
				if preview.doc.can_save {
					updated.doc = preview.doc
					updated.refreshing = true
				}
				preview = updated
			}
		}
		if view in tui_run_tabs && split && preview.ref != '' && agents_refreshed {
			if selected >= 0 {
				update_agent_doc(mut preview.doc, agent_preview_text(preview.ref))
			} else {
				preview = TuiPreview{}
			}
		}
		if view == 3 && split && preview.ref != '' && preview.pr_kind == .agent
			&& (agents_refreshed || preview.doc.text == '') {
			document := pr_agent_document(pr_preview_runs, api, preview.ref)
			body := document or { 'No saved agent document for this PR/MR.' }
			if preview.doc.text != body {
				preview.doc.set_text(body, if document == none { .plain } else { .markdown }, document != none)
			}
		}
		rows := lists[view].rows
		selected_row := lists[view].positions[sel[view]] or { 0 }
		list_top_row := list_top(if sel[view] == 0 { 0 } else { top[view] }, selected_row, rows.len, page)
		if !split { top[view] = list_top_row }
		input := if view in [1, 2, 3] && selected >= 0 && active_entries[selected].len >= 3 {
			active_entries[selected][0]
		} else { '' }
		ai := if selected >= 0 { lists[view].links[selected] } else { -1 }
		id := if ai >= 0 && ai < advs.len && advs[ai].len >= 5 { advs[ai][0] } else { '' }
		target := if input != '' { input } else { id }
		report := if view == 4 && selected >= 0 && reports[selected].len >= 9 { reports[selected] } else { []string{} }
		follow_up := if view == tui_follow_ups && selected >= 0 { follow_ups[selected] } else { []string{} }
		follow_up_name := if follow_up.len > 0 { follow_up_title(follow_up) } else { '' }
		source_id := if report.len > 0 { report[0] } else if follow_up.len > 0 { follow_up[0] } else { target }
		mut linked_run := source_runs[gsadv.agent_source_key(source_id)]
		if linked_run.id == '' && follow_up.len > 0 { linked_run = source_runs['${follow_up[1]}#item=${follow_up[4]}'] }
		if linked_run.id == '' && id != '' { linked_run = source_runs[gsadv.agent_source_key(id)] }
		run_badge := if pending_drafts_by_run[linked_run.id] { status_icon('📝', '[draft]') } else { agent_state_symbol(linked_run.state) }
		mut mark_target := if report.len > 0 { 'report:' + report[3] } else if follow_up.len > 0 { follow_up[0] } else { target }
		mut mark_name := if report.len > 0 { report[3] } else if follow_up_name != '' { follow_up_name } else { target }
		mut current := if view == 4 { marks[mark_key(report, 4)] or { Mark{} } } else { marks[gsadv.invalid_key(mark_target)] or { Mark{} } }
		mut reason := if current.kind == 'invalid' { current.reason } else { '' }
		lifecycle := if id != '' {
			advisory_actions(api, advs[ai])
		} else {
			[]string{}
		}
		repo_pending := loader.running(.repository)
		tabs := list_tabs(api, lists, loaded, project_only, repo_pending)
		repo_name := if api.repo != '' { '${api.provider}:${api.host}/${api.repo}' } else if repo_pending {
			'Detecting Git repository (${loader.seconds(.repository)}s)'
		} else { 'repository unavailable' }
		git_summary := if loader.running(.git_status) && (git_status == 'loading...' || loader.seconds(.git_status) > 0) {
			'checking status (${loader.seconds(.git_status)}s)'
		} else { git_status }
		header := 'gsadv | ${repo_name} | local git: ${git_summary}'
		mut loading := ''
		if view == 4 && loader.running(.reports) {
			loading = if reports_dir == '' { 'Reading report settings' } else { 'Scanning local reports | ${report_dirs} folders checked' }
			loading += ' (${loader.seconds(.reports)}s)'
		} else if view == tui_follow_ups && loader.running(.follow_ups) {
			loading = 'Scanning RESULT.md files (${loader.seconds(.follow_ups)}s)'
		} else if view == 1 && loader.running(.commits) {
			loading = 'Reading Git history (${loader.seconds(.commits)}s)'
		} else if view !in [1, 4, tui_follow_ups, tui_agents, tui_failed] && repo_pending {
			loading = repo_name
		} else if view == 0 && loader.running(.advisories) {
			loading = 'Fetching ${tabs[0].title} and release status (${loader.seconds(.advisories)}s)'
		} else if view in [2, 3] && api.repo != '' {
			if loader.running(.issue_label) && !label_known {
				loading = 'Reading the issue label (${loader.seconds(.issue_label)}s)'
			} else if list := sources.list(issue_query(api, label, view, state_filters[view])) {
				if !list.done {
					name := tabs[view].title
					elapsed := time.since(list.started).milliseconds() / 1000
					loading = 'Fetching ${name} | page ${list.page} (${elapsed}s)'
				}
			}
		}
		tab := tui_tab_order.index(view)
		tab_line := tui_tabs(tui_tab_order.map(tabs[it]), tab, width)
		columns := tui_columns(view, w)
		mut body := []string{}
		displayed_rows := rows[list_top_row..int_min(rows.len, list_top_row + page)]
		if view == 3 { pr_reviews.request(api, active_entries, displayed_rows, selected) }
		for entry in displayed_rows {
			if entry.index < 0 {
				body << commit_tag_row(entry.tag, w)
			} else {
				agent_badge := if view in [0, 1, 2, 3, 4, tui_follow_ups] {
					run := source_runs[gsadv.agent_source_key(active_entries[entry.index][0])]
					if pending_drafts_by_run[run.id] { status_icon('📝', '[draft]') } else { agent_state_symbol(run.state) }
				} else { '' }
				review_badge := if view == 3 { review_symbol(pr_reviews.stamps[active_entries[entry.index][0]].status) } else { '' }
				body << lists[view].line(entry.index, active_entries, advs, view, w, entry.index == selected,
					TuiRowBadges{task: agent_badge, review: review_badge})
			}
		}
		if n == 0 {
			body << term.dim(if !loaded[view] && view !in [1, 4, tui_follow_ups] && api.repo == '' && !repo_pending {
				'Cannot find repository. Use -r owner/repo or GSADV_REPO. Press . to retry.'
			} else if loading != '' {
				'Loading... ${loading}'
			} else if !loaded[view] {
				'Loading... You can switch tabs or quit while requests run.'
			} else if queries[view] != '' {
				'No matches. Press / to change or clear the text filter.'
			} else if view == 4 {
				'No REPORT.md files under ${reports_dir}. Press , to change antfind/attic or . to reload.'
			} else if view == tui_follow_ups {
				'No follow-up items in this filter. Press = to change it or . to reload RESULT.md files.'
			} else if view == tui_failed {
				'No failed, interrupted or lost runs in this view. Press h for Agents.'
			} else if view == tui_agents {
				'No agent runs in this view. Start an AI task or change the state filter with =.'
			} else if view == tui_unstaged && draft_source != '' {
				'No drafts for this source. Press O to return to it or / to browse other drafts.'
			} else if view == tui_unstaged {
				'No unsubmitted drafts. Background reviews and advisory proposals appear here.'
			} else if view == 0 {
				'No entries. Press = to change the filter or . to reload.'
			} else if view == 1 && grep != '' {
				'No commits match ${grep}. Press , to change the grep setting (empty shows all) or n to enter a commit/URL.'
			} else if view >= 2 {
				'No entries. Press , to change the label setting, = for state or . to reload.'
			} else {
				'No entries. Press . to reload or n to enter a commit/URL.'
			})
		}
		mark_note := if current.kind == '' { '' } else { '${mark_symbol(current.kind)} ${current.describe()}' }
		hint := if pending_action != '' {
			'Updating ${pending_action}... You can keep browsing; other changes and quitting wait for completion.'
		} else if status != '' {
			status
		} else if view == 4 && loading != '' && (!loaded[4] || loader.seconds(.reports) > 0) {
			loading
		} else if report.len > 0 && linked_run.id == '' {
			report_hint(report)
		} else if follow_up.len > 0 && linked_run.id == '' {
			'${follow_up_name} | ${follow_up[1]}'
		} else if view == tui_follow_ups && linked_run.id == '' {
			'Check antfind and attic in settings (,)'
		} else if view == tui_unstaged {
			if selected >= 0 { active_entries[selected][0] } else { 'Review drafts for this repository' }
		} else if view in tui_run_tabs {
			if selected >= 0 {
				entry := active_entries[selected]
				[if view == tui_failed { entry[14] } else { '' }, agent_status_line(entry)].filter(it != '').join(' | ')
			} else if project_only[view] { 'Agent runs for this project' } else { 'Agent runs across all projects' }
		} else if linked_run.id != '' {
			agent_name := term.strip_ansi(linked_run.agent).replace('\n', ' ').replace('\r', ' ')
			merge_state := if pending_drafts_by_run[linked_run.id] { 'ready for review' } else if linked_run.state == 'running' { 'in progress' } else { linked_run.state }
			job_label := if linked_run.kind == 'pr-merge' { 'Merge' } else { linked_run.kind }
			destination := if linked_run.kind != 'pr-merge' { '' } else if linked_run.worktree != '' {
				' · separate worktree'
			} else if linked_run.branch != '' { ' · ${linked_run.branch}' } else { '' }
			'${run_badge} ${job_label} ${merge_state}${destination} | W agent | ${agent_name}'
		} else if id != '' {
			cve := match advs[ai][2] {
				'requested*' { 'CVE request recorded locally. Press . to reload or s for status' }
				'-' { if api.provider == 'gitlab' { 'no CVE referenced' } else { if lifecycle.any(it.starts_with('c ')) { 'c request CVE · s status' } else { 'no CVE assigned' } } }
				else { if api.provider == 'gitlab' { 'CVE references: ' + advs[ai][2] } else { advs[ai][2] } }
			}
			visibility := if advs[ai].len > 7 && advs[ai][7] != '' { advs[ai][7] + ' | ' } else { '' }
			'${id} | ${advs[ai][1]} | ${visibility}${cve}' + if view == 0 { ' | ' + release_hint(advs[ai]) } else { '' }
		} else if !loaded[view] && loading != '' {
			loading
		} else {
			''
		}
		draft_hint := if target != '' && drafts.any(it[0] == target) {
			'Pending draft · u opens drafts'
		} else { '' }
		mut status_parts := []string{}
		if w < commit_details_width && view == 1 && selected >= 0 && status == '' && pending_action == '' {
			author := active_entries[selected][5] or { '' }
			if author != '' { status_parts << author }
		}
		if w < tracker_details_width() && view in [2, 3] && selected >= 0 && status == '' && pending_action == '' {
			date, author := tracker_row_details(active_entries[selected])
			status_parts << '${date} ${author}'
		}
		if draft_hint != '' && status in ['', tui_background_run_hint] && pending_action == '' {
			status_parts << draft_hint
		}
		if view == 3 && selected >= 0 && status == '' && pending_action == '' {
			entry := active_entries[selected]
			review := pr_reviews.stamps[entry[0]]
			if review.status != .unknown {
				hint_text := if review.revision == tracker_entry(entry).revision() { review_hint(review.status) } else { 'Last known review status' }
				status_parts << '${review_symbol(review.status)} ${hint_text}'
			}
		}
		filter_label := if view == tui_unstaged && draft_source != '' { draft_source } else { queries[view] }
		if filter_label != '' { status_parts << '/${filter_label}' }
		if status == '' && pending_action == '' && mark_note != '' { status_parts << mark_note }
		if hint != '' { status_parts << hint }
		mode := lists[view].sort_mode
		if mode != '' { status_parts.prepend('Sort ${mode}') }
		date_header := if mode == 'recent' && w >= 60 { '${"UPDATED (UTC)":-16} ' } else { '' }
		column_line := term.dim(marked_row(date_header + columns, '', w))
		mut headers := if split {
			[term.bold(tab_line), column_line]
		} else {
			[term.bold(header), term.bold(tab_line), column_line]
		}
		// Keep the active view visible when a short terminal only has one header.
		if !split && layout.head == 1 { headers[0] = headers[1] }
		entry_actions := tui_actions(api, TuiActionContext{
			view: view, split: split, input: input, id: id, lifecycle: lifecycle, linked_run: linked_run,
			selected: if selected >= 0 { active_entries[selected] } else { []string{} },
			mark: current, draft_source: draft_source, state_count: filters.len,
		})
		list_hints := list_key_hints(entry_actions, view, project_only[view], selected, active_entries, filters.len)
		mut frame := list_frame(layout, headers, body, [tui_status_style(status_parts.join(' | ')), key_hints(list_hints, width)])
		if split {
			if preview.ref == '' {
				message := if loaded[view] { 'No item to preview' } else { 'Waiting for items...' }
				if preview.doc.text != message { preview.doc.set_text(message, .plain, false) }
			} else {
				preview.request(api, view)
				if preview.poll(mut content_cache) && view == 3 && preview.pr_kind in [.description, .comments] {
					api.mark_seen(tracker_entry(preview.seen_row)) or { status = 'seen state: ${err}' }
					changed[2], changed[3] = true, true
					continue
				}
				preview_header_min := if view == 3 { 3 } else { 2 }
				if h - frame.len > preview_header_min {
					badge := if run_badge == '' || view in [2, 3] { '' } else { ' ' + run_badge }
					refreshing := if preview.refreshing && preview.requested { ' · refreshing…' } else { '' }
					title := ' Preview ${preview.title}${badge}${refreshing} '
					frame << term.inverse(if draft_hint == '' { title } else {
						clip_line(title, width - tui_text_width(draft_hint) - 2) + '· ' + draft_hint
					})
				}
				if view == 3 && h - frame.len > 1 { frame << pr_preview_tab_line(preview.pr_kind, width) }
			}
			frame << preview.doc.frame(w, h - frame.len, true)
		}
		mut progress_wait := ''
		if progress.active && view != 4 {
			progress_wait = if api.repo == '' && !repo_pending {
				'Repository unavailable. Press . to retry.'
			} else if !loaded[0] || !loaded[1] {
				'Loading commits and advisories...'
			} else if (advs.len > 0 && advs[0].len < 5) || (cms.len > 0 && cms[0].len < 3) {
				'Link counts unavailable. Press . to retry.'
			} else { '' }
		}
		if progress_wait != '' {
			frame = [progress_wait, 'Esc back']
		} else if progress.active {
			if refresh_progress { progress.update(active_entries, lists[view]) }
			frame = progress.frame(w, h, lists[view], loading)
		}
		screen.draw(frame, w, h)
		if split && !progress.active { preview.doc.cursor(w, h) }
		mut k := ''
		for {
			if loader.results.len > 0 || sources.results.len > 0 || pr_reviews.results.len > 0 || action_results.len > 0 || (preview.ref != '' && (preview.result.len > 0 || preview.due())) { break }
			k = poll_key(split)
			nw, nh := terminal_size()
			if k != '' || nw != w || nh != h || time.since(marks_checked) >= time.second { break }
		}
		if k == '' || (!split && k in ['\x1b[C', '\x1b[D', '\x1bOC', '\x1bOD']) { continue }
		view_chosen = true
		if !split || !preview.doc.entering { k = normalize_action_key(entry_actions, k) }
		if progress.active && k != '.' {
			if progress_wait != '' && k !in ['q', 'P', '\x1b', '\x03', '\x04'] { continue }
			if query := progress.handle(k) {
				queries[view] = query
				sel[view], top[view] = 0, 0
				preview = TuiPreview{}
			}
			continue
		}
		if split && view == 3 && !preview.doc.entering && k in ['\t', '\x1b[Z'] {
			if selected >= 0 {
				step := if k == '\t' { 1 } else { pr_preview_tabs.len - 1 }
				next := (pr_preview_tabs.index(preview.pr_kind) + step) % pr_preview_tabs.len
				preview = start_preview(view, active_entries[selected], content_cache, pr_preview_tabs[next]) or { continue }
			}
			continue
		}
		list_action := k in ['a', 'H', 'L', '\t', '\x1b[Z'] ||
			(!scrolls_preview(view, k) && entry_actions.any(it.accepts(k)))
		if split && (preview.doc.entering || !list_action) {
			if !preview.doc.entering && k in ['j', 'k', '\x1b[A', '\x1b[B'] {
				step := if k in ['j', '\x1b[B'] { 1 } else { -1 }
				next := if selected < 0 { sel[view] } else { sel[view] + step }
				if next >= 0 && next < n {
					preview = start_preview(view, active_entries[visible[view][next]], content_cache, preview.pr_kind) or { continue }
					sel[view] = next
				}
			} else {
				if !preview.doc.entering && k in ['n', 'p', preview_scroll_down, preview_scroll_up] {
					k = if k in ['n', preview_scroll_down] { 'j' } else { 'k' }
				}
				match preview.doc.handle(k) {
					.close {
						preview = TuiPreview{}
						split = false
					}
					.edit {
						preview.doc.edit(saved)
						screen.width = 0
					}
					.stay {}
				}
			}
			continue
		}
		status = ''
		if next := list_move(k, sel[view], n, 10) { sel[view] = next; continue }
		mut show_input := input
		if k == 'a' {
			screen.width = 0
			name := if report.len > 0 { report[3] } else if follow_up_name != '' { follow_up_name } else { target }
			k = action_panel(if name == '' { 'Actions' } else { 'Actions for ${name}' },
				if mark_note != '' { mark_note } else { hint }, entry_actions)
			if k == '' { continue }
		}
		follow_up_fix := view == tui_follow_ups && k == 'f'
		fix_command := if view == 4 && k == 'f' { 'fix' } else if view == 4 && k == 'F' { 'quickfix' } else { '' }
		if view in [0, 4] && k == 'S' {
			screen.width = 0
			lists[view].sort_mode = work_sort(view, mode) or { continue }
			lists[view].prepare_work(active_entries, advs, links)
			sel[view], top[view] = 0, 0
			preview = TuiPreview{}
			continue
		}
		if view in [0, 1, 4] && k == 'O' && selected >= 0 {
			related := links.targets(view, selected, entries_by_view)
			if related.len == 0 {
				status = 'No links in loaded records. Check commit grep, attic or . to reload.'
				continue
			}
			screen.width = 0
			dest := choose_work_link(related, entries_by_view, if view == 4 { report[3] } else { target }) or { continue }
			view = dest.view
			if dest.index !in visible[view] {
				queries[view], state_filters[view] = '', 0
				lists[view].filter(entries_by_view[view], '', 'all')
			}
			sel[view] = lists[view].visible.index(dest.index)
			preview = TuiPreview{}
			continue
		}
		if view in [0, 1, 4] && k == 'P' {
			progress = TuiProgress{active: true, view: view, gitlab: api.provider == 'gitlab',
				crash: view != 4 && (queries[view].starts_with('##crash') || (view == 1 && queries[view] == ''))}
			continue
		}
		if view in tui_run_tabs && k == 'P' {
			project_only[view] = !project_only[view]
			agent_reveal = ''
			sel[view], top[view] = 0, 0
			preview = TuiPreview{}
			continue
		}
		if view == tui_follow_ups && k == 'O' && follow_up.len > 0 {
			parent := os.join_path(os.dir(follow_up[1]), 'REPORT.md')
			next_view, next_sel := tui_locate_source(parent, entries_by_view, visible) or {
				cooked()
				view_text(os.read_file(parent) or { err.msg() }, .markdown) or { status = err.msg() }
				raw()
				continue
			}
			view, sel[next_view] = next_view, next_sel
			preview = TuiPreview{}
			continue
		}
		if view in tui_run_tabs && k in ['v', 'x', 'd', 'r', 'C', 'z', 'u', 'O', 'T'] {
			if selected < 0 { status = 'Select an agent run'; continue }
			entry := active_entries[selected]
			id_run := entry[0]
			screen.width = 0
			match k {
				'T' {
					if !entry_actions.any(it.key == 'T') { status = 'No saved task to retry'; continue }
					if pending_action != '' { continue }
					if entry[2] == 'pr-merge' {
						cooked()
						outcome := retry_saved_merge(id_run) or { status = err.msg(); WorkflowResult{} }
						raw()
						job_started = outcome.state == .detached
						if outcome.change == 'git' {
							loader.request(api, .git_status, true)
							loader.request(api, .commits, true)
						}
						agents_checked = time.now().add(-time.second)
						continue
					}
					agent_focus = retry_saved_task(id_run, saved) or { status = err.msg(); continue }
					if agent_focus != '' && project_only[tui_agents] && !agent_project_matches(entry[4], run_project, local_project) {
						status = 'Started ${agent_focus} in another project | h then P to view all runs'
						agent_focus = ''
					}
				}
				'O' {
					next_view, next_sel := tui_locate_source(if entry[13] == '' { entry[3] } else { entry[13] }, entries_by_view, visible) or {
						status = 'Source is outside the current lists or filters: ${entry[3]}'
						continue
					}
					view, sel[next_view] = next_view, next_sel
					preview = TuiPreview{}
				}
				'u' {
					if entry[10] == '' { status = 'No pending draft for this run'; continue }
					drafts = review_rows(api) or { status = err.msg(); continue }
					if !drafts.any(it[3] == entry[10]) { status = 'Draft belongs to another project or has been submitted'; continue }
					loaded[tui_unstaged], changed[tui_unstaged] = true, true
					draft_source = entry[3]
					draft_focus = entry[10]
					view = tui_unstaged
					sel[view], top[view] = 0, 0
					preview = TuiPreview{}
				}
				'z' {
					run := gsadv.agent_status(gsadv.agent_run_dir(id_run) or { status = err.msg(); continue }) or { status = err.msg(); continue }
					diff := gsadv.agent_checkout_diff(run) or { status = err.msg(); continue }
					cooked()
					view_text(diff, .diff) or { status = err.msg() }
					raw()
				}
				'v' { agent_tui_log(id_run) or { status = err.msg() } }
				'x' {
					if tui_dialog('Interrupt agent run ${id_run}? [y/N]') == 'y' {
						status = 'Interrupt requested for ${id_run}'
						gsadv.interrupt_agent_run(id_run) or { status = err.msg() }
					}
				}
				'd' {
					if tui_dialog('Delete agent run ${id_run} and its logs and recovery? [y/N]') == 'y' {
						status = 'Deleted agent run ${id_run}'
						gsadv.delete_agent_run(id_run) or { status = err.msg() }
					}
				}
				'r', 'C' {
					if k == 'C' && !entry_actions.any(it.key == 'C') { status = 'No continuable conversation'; continue }
					if pending_action != '' { continue }
					record := gsadv.agent_status(gsadv.agent_run_dir(id_run) or { status = err.msg(); continue }) or {
						status = err.msg()
						continue
					}
					if record.active() { status = 'Wait for the agent to stop before resuming'; continue }
					if !os.is_file(os.join_path(record.recovery, 'session.json')) { status = 'No recovery files for ${id_run}. Press v for the log.'; continue }
					cooked()
					outcome := workflow_pause(api, true, if k == 'C' { 'continue' } else { 'resume' }, record.recovery) or { status = err.msg(); WorkflowResult{} }
					raw()
					if outcome.change == 'source' { sources.request(api, label, state_filters, true) }
				}
				else {}
			}
			agents_checked = time.now().add(-time.second)
			continue
		}
		if view in tui_run_tabs && k in ['a', 'm', 'i', 'I', 'c', 'p', 'e', 'b', 'n', 'N', 's', 'C', 'M', 'R', 'f', 'B'] {
			continue
		}
		if k == 'u' && api.repo != '' && view in [0, 1, 2, 3] && target != '' {
			drafts = review_rows(api) or { status = err.msg(); continue }
			loaded[tui_unstaged], changed[tui_unstaged] = true, true
			drafts_checked = time.now()
			view = tui_unstaged
			draft_source = target
			sel[view], top[view] = 0, 0
			preview = TuiPreview{}
			continue
		}
		if view == tui_unstaged && k == 'O' && (selected >= 0 || draft_source != '') {
			source_ref := if selected >= 0 { active_entries[selected][0] } else { draft_source }
			next_view, next_sel := tui_locate_source(source_ref, entries_by_view, visible) or {
				status = 'Source is outside the current lists or filters: ${source_ref}'
				continue
			}
			view, sel[next_view] = next_view, next_sel
			draft_source = ''
			preview = TuiPreview{}
			continue
		}
		if view == tui_unstaged && selected >= 0 && k in ['v', 'e', 'p', 'd'] {
			entry := active_entries[selected]
			screen.width = 0
			draft := api.review_draft(entry[3], entry[2].i64()) or { status = err.msg(); continue }
			advisory := draft.kind in ['new', 'review']
			match k {
				'v' {
					text, format := review_draft_view(entry) or { status = err.msg(); continue }
					cooked()
					view_text(text, format) or { status = err.msg() }
					raw()
				}
				'e' {
					edited := edit_document(draft.body, saved) or { status = err.msg(); continue }
					if edited != draft.body {
						api.edit_draft(draft.id, draft.updated, edited) or { status = err.msg(); continue }
						status = 'Draft saved in Unstaged'
						draft_focus = entry[3]
					}
				}
				'p' {
					if pending_action != '' { continue }
					verb := if advisory { 'Apply advisory draft' } else { 'Post comment' }
					submission, _ := review_draft_view(entry) or { status = err.msg(); continue }
					if tui_dialog('${verb} for ${draft.url}? [y/N]\n\n${submission}') != 'y' { continue }
					outcome := api.submit_draft(draft.id, draft.updated) or { status = err.msg(); continue }
					status = if advisory { 'Advisory: ${outcome.result}' } else { 'Comment posted: ${outcome.result}' }
					if outcome.warnings.len > 0 { tui_dialog(outcome.warnings.join('\n')) }
					if advisory {
						loader.request(api, .advisories, true)
					} else {
						sources.request(api, label, state_filters, true)
					}
				}
				'd' {
					if tui_dialog('Discard draft for ${draft.url}? [y/N]') != 'y' { continue }
					api.discard_draft(draft.id, draft.updated) or { status = err.msg(); continue }
					status = 'Discarded draft for ${draft.url}'
				}
				else {}
			}
			preview = TuiPreview{}
			drafts_checked = time.now().add(-time.second)
			continue
		}
		if view == tui_unstaged && k in ['a', 'm', 'i', 'I', 'c', 'd', 'p', 'x', 'v', 'e', 'r', 'b', 'n', 'N', 's', 'C', 'M', 'R', 'f', 'B'] {
			continue
		}

		if k == 'z' && linked_run.has_checkout_diff() {
			diff := gsadv.agent_checkout_diff(linked_run) or { status = err.msg(); continue }
			screen.width = 0
			cooked()
			view_text(diff, .diff) or { status = err.msg() }
			raw()
			continue
		}
		if k == 'W' && view in [0, 1, 2, 3, 4, tui_follow_ups] {
			if linked_run.id == '' { status = 'No agent run for this item' }
			agent_focus = linked_run.id
			continue
		}
		if api.repo != '' && k in ['m', 'i', 'I'] && report_offloaded(report) {
			screen.width = 0
			downloaded := tui_download_report(api, report) or { status = err.msg(); continue }
			mark_name = downloaded[3]
			mark_target = 'report:' + mark_name
			current = marks[mark_key(downloaded, 4)] or { Mark{} }
			reason = if current.kind == 'invalid' { current.reason } else { '' }
		}
		if k == 'm' {
			if api.repo == '' || mark_target == '' {
				status = 'select an item in a loaded repository first; marks are stored per repository'
				continue
			}
			screen.width = 0
			mut kinds := {
				'*': 'important'
				'w': 'wip'
				'p': 'pin'
				'-': 'ignore'
				'i': 'invalid'
			}
			mut options := action_rows('', '* important', 'w @ work in progress', 'p 📌 pin to the top of the list',
				'- ignore (dim, sort last)', 'i ! invalid (requires a reason)')
			if view in [0, tui_follow_ups] {
				kinds['f'] = 'fixed'
				options << action_rows('', 'f ✓ fixed')
			}
			if current.kind != '' { options << action_rows('', 'u remove the mark') }
			choice := action_panel('Mark ${mark_name} for everyone using gsadv on ${api.repo}',
				if current.kind == '' { '' } else { 'Current: ${current.describe()}' }, options)
			if choice == 'u' {
				api.clear_mark(mark_target) or { status = 'error: ${err}'; continue }
				status = 'Removed the mark from ${mark_name}'
			} else if kind := kinds[choice] {
				example := match kind {
					'invalid' { '\nExample: No tagged release shipped vulnerable code.' }
					'wip' { '\nExample: drafting the advisory' }
					else { '' }
				}
				note := tui_input('Mark ${mark_name} ${kind}. Enter saves; Esc cancels.${example}',
					if kind == 'invalid' { 'Reason: ' } else { 'Note (optional): ' }, if current.kind == kind { current.reason } else { '' }, false) or { continue }
				api.set_mark(mark_target, kind, note) or { status = 'error: ${err}'; continue }
				status = 'Marked ${mark_name} ${kind}' + if note.trim_space() == '' { '' } else { ': ${note.trim_space()}' }
			} else {
				continue
			}
			marks = api.marks() or { status = 'error: ${err}'; continue }
			marks_stamp = api.marks_stamp()
			changed = []bool{len: tui_tab_order.len, init: true}
			continue
		}
		if pending_action != '' && k in ['q', '\x03', 'c', 'd', 'p', 'x', 'X', 't', 'E', 'e', 'r', 'n', 'N', '+', 'C', 'M', 'S', 'F', 'Q', 'A', 'Z', 'D', 'R', 'f', 'B', 'T', 'b', 'v'] {
			continue
		}
		if view == 3 && k in ['S', 'B'] {
			if !entry_actions.any(it.key == k) { status = 'action unavailable for this PR/MR; press a for actions'; continue }
			source := api.discussion_source(input, .pulls) or { status = err.msg(); continue }
			dest := api.merge_target(source) or { status = 'error: ' + err.msg().replace('\n', ' '); continue }
			method, verb := if k == 'S' { gsadv.MergeMethod.squash, 'Squash and merge' } else { gsadv.MergeMethod.rebase, 'Rebase and merge' }
			screen.width = 0
			if tui_dialog('${verb} ${source.url} into ${dest.base}? [y/N]\n\nHead: ${dest.head}') != 'y' { continue }
			split = false
			preview = TuiPreview{}
			content_cache.delete(preview_cache_key(view, active_entries[selected]))
			pending_action = source.url
			spawn tui_merge_pr(api, source, method, dest.head, action_results)
			continue
		}
		if view == tui_follow_ups && (follow_up_fix || k in ['v', 'o']) {
			if follow_up.len == 0 {
				status = 'no follow-up selected'
				continue
			}
			screen.width = 0
			cooked()
			if follow_up_fix {
				outcome := workflow_pause(api, true, 'follow-up', follow_up[1], gsadv.follow_up_digest(follow_up[3])) or { status = err.msg(); WorkflowResult{} }
				job_started = outcome.state == .detached
				if outcome.change == 'git' { loader.request(api, .git_status, true) }
			} else {
				shown := if k == 'o' { os.read_file(follow_up[1]) or { 'error: ${err}' } } else { follow_up_text(follow_up) }
				view_text(shown, .markdown) or { status = 'error: ${err}' }
			}
			raw()
			continue
		}
		if view == 4 && (fix_command != '' || k in ['v', 'e', 'o', 'w', 'V', 'b', 's', 't']) {
			if report.len == 0 {
				status = 'no report selected'
				continue
			}
			path := report[0]
			screen.width = 0
			if k == 't' {
				if tui_dialog('Move ${os.dir(path)} to the attic? [y/N] ') == 'y' {
					dest := gsadv.move_to_attic(path, reports_dir, gsadv.project_setting('attic')) or {
						status = 'error: ${err}'
						continue
					}
					status = 'Moved ${report[3]} to ${dest}'
					loader.request(api, .reports, true)
					loader.request(api, .follow_ups, true)
				}
				continue
			}
			if k == 'o' && !os.exists(gsadv.result_path(path)) {
				status = 'no RESULT.md yet; press f to fix or F for quickfix'
				continue
			}
			if k == 'V' && !os.exists(gsadv.advisory_path(path)) {
				status = 'no ADVISORY.md yet; press f to fix or F for quickfix'
				continue
			}
			if k == 'w' && !os.exists(gsadv.wip_path(path)) {
				status = 'no fix is running for this report'
				continue
			}
			if k == 's' && !os.exists(gsadv.similar_path(path)) {
				status = 'no SIMILAR.md yet; press b to search for similar bugs'
				continue
			}
			if (fix_command != '' || k == 'b') && api.repo == '' {
				status = 'Repository unavailable. Wait for loading or press . to retry.'
				continue
			}
			cooked()
			if k == 'e' {
				sh('${os.getenv_opt('EDITOR') or { 'vi' }} "\$1"', path)
				loader.request(api, .reports, true)
			} else if fix_command != '' {
				outcome := workflow_pause(api, true, fix_command, path) or { status = err.msg(); WorkflowResult{} }
				job_started = outcome.state == .detached
				if outcome.change in ['report', 'source'] {
					loader.request(api, .reports, true)
					loader.request(api, .follow_ups, true)
					loader.request(api, .git_status, true)
					loader.request(api, .commits, true)
					if outcome.change == 'source' { sources.request(api, label, state_filters, true) }
				}
			} else if k == 'b' {
				outcome := similar_tui(api, path) or { status = err.msg(); WorkflowResult{} }
				job_started = outcome.state == .detached
				if outcome.change == 'report' { loader.request(api, .reports, true) }
			} else {
				shown := match k {
					'o' { gsadv.result_path(path) }
					'w' { gsadv.wip_path(path) }
					'V' { gsadv.advisory_path(path) }
					's' { gsadv.similar_path(path) }
					else { path }
				}
				vf := match k {
					'w' { ViewFormat.plain }
					'V' { ViewFormat.advisory }
					else { ViewFormat.markdown }
				}
				view_text(os.read_file(shown) or { 'error: ${err}' }, vf) or { status = 'error: ${err}' }
			}
			raw()
			continue
		}
		if view == 3 && k == 'o' && selected >= 0 {
			kind := if split { preview.pr_kind } else { PrDocumentKind.description }
			text := if split && (preview.doc.can_save || kind == .agent) {
				preview.doc.text
			} else {
				api.pr_document(tracker_entry(active_entries[selected]), kind) or { status = err.msg(); continue }
			}
			screen.width = 0
			cooked()
			view_text(text, pr_document_format(kind)) or { status = err.msg() }
			raw()
			continue
		}
		match k {
			'q', '\x03' {
				break
			}
			'\n', '\r' {
				if selected < 0 {
					status = 'no item selected to preview'
					continue
				}
				preview = start_preview(view, active_entries[selected], content_cache) or {
					status = 'no item selected to preview'
					continue
				}
				split = true
			}
			'\t', '\x1b[Z', 'l', 'h', 'H', 'L' {
				// Jump to a linked entry in the destination view when there is one.
				step := if k in ['\t', 'l'] { 1 } else { tabs.len - 1 }
				next_tab := match k {
					'H' { 0 }
					'L' { tabs.len - 1 }
					else { (tab + step) % tabs.len }
				}
				next := tui_tab_order[next_tab]
				if next == 0 && ai in advisory_matches {
					if ai !in visible[0] {
						state_filters[0] = 0
						sel[0] = advisory_matches.index(ai)
					} else {
						sel[0] = visible[0].index(ai)
					}
				} else if next in [1, 2, 3] && ai >= 0 {
					entries := entries_by_view[next]
					for c, index in visible[next] {
						entry := entries[index]
						if entry.len < 3 { continue }
						if (next == 1 && ai in links.advisories[index])
							|| (next != 1 && ai in links.matches(entry[0], '')) {
							sel[next] = c
							break
						}
					}
				}
				if next == tui_unstaged && api.repo != '' {
					drafts = review_rows(api) or { status = err.msg(); drafts }
					loaded[next], changed[next] = true, true
					drafts_checked = time.now()
				}
				view = next
				if split { preview = TuiPreview{} }
				if next in tui_run_tabs {
					agents_checked = time.now().add(-time.second)
				}
			}
			'>', '<', '=' {
				if filters.len <= 1 { continue }
				if k == '=' {
					screen.width = 0
					state := tui_choice('State for ${tabs[view].title}', filters, filters[state_filters[view]]) or { continue }
					state_filters[view] = filters.index(state)
				} else {
					step := if k == '>' { 1 } else { filters.len - 1 }
					state_filters[view] = (state_filters[view] + step) % filters.len
				}
				if view == tui_agents { agent_reveal = '' }
				sel[view], top[view] = 0, 0
				preview = TuiPreview{pr_kind: preview.pr_kind}
				if view in [2, 3] && api.repo != '' && label_known { sources.request(api, label, state_filters, false) }
			}
			'/' {
				screen.width = 0
				if query := tui_input('Text filter: Enter applies; empty clears; Esc cancels. Current: ${queries[view]}',
					'Filter text: ', '', false) {
					if view == tui_unstaged { draft_source = '' }
					if view == tui_agents { agent_reveal = '' }
					queries[view] = query.trim_space()
					sel[view], top[view] = 0, 0
					preview = TuiPreview{pr_kind: preview.pr_kind}
				}
			}
			',' {
				screen.width = 0
				if !loaded[1] { grep = gsadv.commit_grep() }
				if !label_known {
					label, label_known = gsadv.project_setting('label'), true
				}
				mut live := {
					'grep':  grep
					'label': label
				}
				updated := settings_tui(mut live)
				if 'grep' in updated && live['grep'] != grep {
					grep = live['grep']
					os.setenv('GSADV_GREP', grep, true)
					cms, loaded[1], changed[1] = [][]string{}, false, true
					links.index_commits(cms)
					changed[0] = true
					lists[1].tags = []
					sel[1], top[1] = 0, 0
					loader.request(api, .commits, true)
				}
				if 'label' in updated && live['label'] != label {
					label = live['label']
					os.setenv('GSADV_LABEL', label, true)
					for v in [2, 3] {
						sel[v], top[v] = 0, 0
					}
					if api.repo != '' { sources.request(api, label, state_filters, false) }
				}
				if 'antfind' in updated || 'attic' in updated {
					reports, loaded[4], changed[4] = [][]string{}, false, true
					follow_ups, loaded[tui_follow_ups], changed[tui_follow_ups] = [][]string{}, false, true
					reports_dir, report_dirs = '', 0
					report_revision++
					sel[4], top[4] = 0, 0
					sel[tui_follow_ups], top[tui_follow_ups] = 0, 0
					loader.request(api, .reports, true)
					loader.request(api, .follow_ups, true)
				}
			}
			'.' {
				content_cache.clear()
				if split && (view != 3 || !preview.doc.can_save) { preview = TuiPreview{pr_kind: preview.pr_kind} }
				agents_checked = time.now().add(-time.second)
				loader.request(api, .reports, false)
				loader.request(api, .follow_ups, true)
				if api.repo != '' {
					drafts = review_rows(api) or { status = err.msg(); drafts }
					loaded[tui_unstaged], changed[tui_unstaged] = true, true
					drafts_checked = time.now()
					marks = api.marks() or { status = 'local marks: ${err}'; marks.clone() }
					marks_stamp = api.marks_stamp()
					changed = []bool{len: tui_tab_order.len, init: true}
				}
				loader.request(api, .commits, false)
				loader.request(api, .git_status, false)
				if api.repo == '' {
					loader.request(api, .repository, false)
				} else {
					loader.request(api, .advisories, false)
					if label_known { sources.request(api, label, state_filters, true) }
				}
			}
			'i', 'I' {
				if api.repo == '' || mark_target == '' {
					status = 'select an item in a loaded repository first'
					continue
				}
				screen.width = 0
				if k == 'i' {
					if reason != '' && tui_dialog('Saved local invalid tag for ${mark_name}\n\nReason:\n${reason}\n\ne: edit reason; Enter/Esc: back') != 'e' {
						continue
					}
					text := tui_input('Mark ${mark_name} invalid locally. Enter saves; Esc cancels.\nExample: No tagged release shipped vulnerable code.',
						'Reason: ', reason, false) or { continue }
					api.mark_invalid(mark_target, text) or { status = 'error: ${err}'; continue }
					status = 'Marked ${mark_name} invalid locally: ${text.trim_space()}'
				} else {
					if current.kind != 'invalid' { status = 'No invalid tag on ${mark_name}'; continue }
					api.clear_mark(mark_target) or { status = 'error: ${err}'; continue }
					status = 'Removed local invalid tag from ${mark_name}'
				}
				marks = api.marks() or { status = 'error: ${err}'; continue }
				marks_stamp = api.marks_stamp()
				changed = []bool{len: tui_tab_order.len, init: true}
			}
			'X' {
				if !entry_actions.any(it.key == 'X') { continue }
				source := api.discussion_source(input, if view == 2 { .issues } else { .pulls }) or {
					status = err.msg()
					continue
				}
				screen.width = 0
				comment := tui_input('Close ${source.url}', 'Comment (optional): ', '', false) or { continue }
				text := comment.trim_space()
				prompt := if text == '' { 'Close ${source.url} without a comment? [y/N]' } else {
					'Post this comment and close ${source.url}? [y/N]\n\n${text}'
				}
				if tui_dialog(prompt) != 'y' { continue }
				split = false
				preview = TuiPreview{}
				content_cache.delete(preview_cache_key(view, active_entries[selected]))
				pending_action = source.url
				spawn tui_close_tracker(api, source, text, action_results)
			}
			't', 'E' {
				if view !in [2, 3] { continue }
				if api.repo == '' || input == '' {
					status = 'select an issue or PR/MR to edit'
					continue
				}
				screen.width = 0
				field := if k == 't' { SourceField.title } else { SourceField.description }
				updated := tui_edit_source(api, input, field, saved) or { status = err.msg(); continue }
				status = if updated { 'Updated ${field}.' } else { 'Edit cancelled.' }
				if updated {
					sources.request(api, label, state_filters, true)
					if api.provider == 'gitlab' && view == 2 { loader.request(api, .advisories, true) }
				}
			}
			'v', 'V', 'Y', 'e', 'r', 'b', 'n', 'N', '+', 's', 'C', 'M', 'Q', 'A', 'Z', 'D', 'R', 'f', 'B', 'T', '?' {
				if view == tui_follow_ups && k != '?' { continue }
				if api.repo == '' && k != '?' && !(view == 1 && k in ['v', 'r']) {
					status = 'Repository unavailable. Wait for loading or press . to retry.'
					continue
				}
				if k in ['D', 'R'] && (view !in [2, 3] || input == '') { status = 'select an issue or PR/MR'; continue }
				if k in ['M', 'Q', 'A', 'Z'] && (view != 3 || input == '') { status = 'select a PR/MR'; continue }
				if k in ['f', 'B'] && (view != 2 || input == '') { status = 'select an issue'; continue }
				if k == 'T' && (view !in [2, 3] || input == '' || api.provider != 'github') {
					status = 'Select a GitHub issue or PR to classify'
					continue
				}
				if id == '' && (k in ['e', 's', 'C', 'V', 'Y'] || (k in ['v', 'b', 'r'] && input == '')) {
					status = 'no advisory selected; press N for a manual draft or n for AI'
					continue
				}
				screen.width = 0
				if k == '?' {
					show_key_help(api, entry_actions, view, split, tabs[view].title)
					continue
				}
				if k in ['n', '+'] {
					draft := if selected >= 0 { tui_import_path(view, active_entries[selected]) } else { '' }
					if k == '+' {
						if draft == '' { status = 'No advisory file to import for the selected item'; continue }
						k, show_input = 'import', draft
					} else {
						from := if input == '' { 'a commit, issue or PR/MR' } else { input }
						mut choices := action_rows('', 'a generate with AI', 'N write manually from the template')
						if draft != '' { choices << action_rows('', '+ import ${draft}') }
						choice := action_panel('New advisory', 'Source: ${from}', choices)
						if choice == 'N' {
							k = 'N'
						} else if choice == '+' && draft != '' {
							k = 'import'
							show_input = draft
						} else if choice != 'a' {
							continue
						}
					}
				}
				if k == 'C' && api.provider == 'gitlab' {
					tui_dialog('GitLab credits are text in the disclosure description. Use e to edit attribution.')
					continue
				}
				if k == 's' {
					tui_details(api, id, false, release_hint(advs[ai]))
					continue
				}
				mut cached := TuiPreviewResult{}
				if k == 'v' && view in [0, 1, 2, 3] && selected >= 0 {
					document := preview_cache_key(view, active_entries[selected])
					if view == 3 {
						cached = tui_pr_diff(api, active_entries[selected]) or { status = err.msg(); continue }
						if cached.err != '' { status = 'Diff refresh failed · opened cached diff' }
					} else {
						cached = content_cache[document]
					}
				}
				cooked()
				mut viewed := k == 'v' && view == 2 && selected >= 0 && show_input != ''
				outcome := run_tui_action(k, api, id, if k in ['e', 's', 'C'] { '' } else { show_input }, cached) or {
					viewed = false
					if err.code() in [130, shown_failure] {
						status = err.msg()
					} else {
						println('error: ${err}')
						action_input('Press Enter to return (Ctrl+C/Esc also returns): ') or {}
					}
					WorkflowResult{}
				}
				job_started = outcome.state == .detached
				raw()
				if viewed {
					api.mark_seen(tracker_entry(active_entries[selected])) or { status = 'seen state: ${err}' }
					changed[2], changed[3] = true, true
				}
				match outcome.change {
					'advisory' {
						content_cache.delete('0:${id}:')
						loader.request(api, .advisories, true)
					}
					'source' {
						sources.request(api, label, state_filters, true)
						if k == 'D' && view == 2 && selected >= 0 {
							entry := active_entries[selected]
							content_cache.delete(preview_cache_key(view, entry))
							if split { preview = start_preview(view, entry, content_cache) or { TuiPreview{} } }
						} else if view == 3 && selected >= 0 && split && preview.pr_kind == .comments {
							preview = start_preview(view, active_entries[selected], content_cache, .comments) or { TuiPreview{} }
						}
					}
					'git' {
						loader.request(api, .git_status, true)
						if k == 'M' { loader.request(api, .commits, true) }
					}
					else {}
				}
			}
			'c', 'd', 'p', 'x' {
				if id == '' {
					status = 'no advisory selected'
					continue
				}
				action_key := k
				if !lifecycle.any(it.starts_with(action_key + ' ')) {
					status = if action_key == 'c' && advs[ai][2] == 'requested*' {
						'CVE request already recorded locally. Press . to reload or s for status'
					} else if action_key == 'c' && advs[ai][2] != '-' {
						'CVE already assigned: ${advs[ai][2]}'
					} else {
						'action unavailable for ${advs[ai][1]}; press a for actions'
					}
					continue
				}
				if api.provider == 'gitlab' && action_key == 'c' {
					screen.width = 0
					tui_details(api, id, true, '')
					continue
				}
				verb := match k {
					'c' { 'request a CVE for' }
					'd' { if api.provider == 'gitlab' { 'reopen' } else { 'accept/reopen as draft' } }
					'p' { 'PUBLISH' }
					else { 'close' }
				}
				screen.width = 0
				if tui_dialog('${verb} ${id}? [y/N] ') == 'y' {
					pending_action = id
					spawn tui_action(api, k, id, action_results)
				}
			}
			else {}
		}
	}
}
