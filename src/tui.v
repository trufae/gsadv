module main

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
		if r == 0xfe0f || (r >= 0x1f1e6 && r <= 0x1f1ff) { width = 2 }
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

fn list_top(top int, sel int, count int, page int) int {
	return int_min(int_max(0, count - page), int_max(0, int_min(int_max(top, sel - page + 1), sel)))
}

fn list_frame(layout TuiLayout, headers []string, body []string, footers []string) []string {
	mut lines := headers[..layout.head].clone()
	for i in 0 .. layout.page { lines << if i < body.len { body[i] } else { '' } }
	lines << footers[footers.len - layout.foot..]
	return lines
}

// List state is indexed by view. The display and navigation share this order.
const tui_follow_ups = 5
const tui_unstaged = 6
const tui_agents = 7
const tui_tab_order = [1, 2, 3, 0, 4, tui_follow_ups, tui_unstaged, tui_agents]

fn tui_tabs(tabs []string, view int, width int) string {
	short := tabs.map(it.all_before(' '))
	mut active := short.clone()
	active[view] = tabs[view]
	for labels in [tabs, active, short] {
		line := labels.map(if it == labels[view] { term.inverse('[${it}]') } else { it }).join(' | ')
		plain := term.strip_ansi(line)
		if clip_line(plain, width) == plain { return line }
	}
	return term.inverse(clip_line('[${tabs[view]}]', width))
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
	C.kill(C.getpid(), C.SIGSTOP)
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

const tui_help = 'tab/shift-tab, l/h or right/left: next/previous view (commits/issues/PRs or MRs/advisories/Reports/Follow-ups/Unstaged/Agents)
H/L: first/last view
j/k or mouse wheel: move; J/K or PgDn/PgUp (AvPág/RePág): move ten rows
g/G jump to the first/last row
a: actions for the selected item; the panel lists only what applies to the current tab
m: mark the selected item for everyone using gsadv on this repository (other terminals
   update within a second): * important, @ work in progress, 📌 pin to the top,
   - ignore (dim, sort last), ! invalid (with a reason), ✓ fixed (advisories and follow-ups).
   In the mark menu, f sets fixed and u removes the mark.
   The mark, who set it, when and its note appear below the list.
   Marks are manual triage decisions, separate from advisory and release state.
Enter: preview the selected item below the list
   Up/Down or j/k select items. Enter or n/p scroll by line. h/l scroll by page. q closes the preview.
v: full-screen view; e: edit advisory or report; r: AI review
In the pull/merge requests tab, Enter previews the conversation and v opens the diff.
n: new advisory: a AI draft, m manual draft, i import the ADVISORY.md of the finding
   referenced by the commit message (ANT-...) or of the selected report;
   the commits tab shows 📝 for a local draft, followed by the linked advisory ID when available
N: write a draft manually from a template in \$EDITOR
M: edit and post a discussion comment in Issues, or merge locally with AI in PRs/MRs
In PRs/MRs, Q drafts a quick review from the description and diff, D writes a comment,
and W opens the associated squash run in Agents when available.
t: change the selected issue or pull/merge request title
E: edit its description in \$EDITOR
In Issues, S implements locally, R investigates requirements and B finds related issues.
R and B draft comments for review. In PRs/MRs, R drafts a review for the contributor.
Unstaged shows unposted issue and PR/MR reviews. Press u in Issues or PRs/MRs
   to find drafts for the selected item. Enter previews a draft; v opens the full text.
b: find similar bugs using the selected advisory or source as a template
C: manage advisory credits (finder, reporter, fix developer and other roles)
c: request CVE; d: accept/reopen as draft; p: publish; x: close
i: mark the selected item invalid (with a reason); I: remove its mark
s: advisory status; f/F: next/previous state filter in the current tab
Issues and PRs/MRs start with open items. Each tab remembers its state filter.
/: filter the current list by text (Enter applies; empty clears; Esc cancels)
Ctrl+R reloads. A cycles the AI agent.
,: project settings saved in .gsadv.ini: issues/PRs/MRs label (empty shows all labels),
   commits git log -E --grep regex (empty shows all), antfind and attic directories
Reports: REPORT.md files under antfind, skipping attic; Enter previews, e edits, f/F severity,
   a then f confirms the bug, then fixes and commits locally (OSS-SCAN - <id>).
   a then F reviews and applies the suggested patch without building or running it, then drafts
   the advisory from the files already in the report directory.
   a false positive is marked invalid. w views agent output (WIP.txt), o views the result (RESULT.md),
   and d views the advisory draft (ADVISORY.md); n on the fix commit or report imports it or
   drafts the advisory from it with AI.
   STATE: 🤖 agent running, 🛑 stopped, 👍 confirmed, 📝 advisory draft, ❌ invalid or false positive,
   🔧 already fixed, ❓ inconclusive, ✅ finished without a verdict.
   b saves similar bugs to SIMILAR.md (s views it). t moves the report to the attic.
Follow-ups: items under Left unfixed in RESULT.md files. Enter previews the item,
   o opens RESULT.md, a then f asks AI for a local fix, and m then f marks it fixed.
   Use f/F in the list to filter open or fixed items.
?: this help; q or Ctrl+C: quit

Severity: 🔴 critical, 🟠 high, 🟡 medium, 🟢 low, ⚪ unknown.
Commit circles use linked advisory severity or a keyword estimate from the subject.
Release: 🟢 released, 🟡 prerelease, 🔵 draft, 🟠 upcoming,
🔴 no release, 🟣 mixed, ⚪ unknown.
States: triage (private report), draft, published, closed.
CVE assignment is separate from the advisory state and happens asynchronously.
Use s to check the assigned CVE; GitHub REST does not expose pending requests.
requested* means gsadv recorded an accepted request locally, across restarts.
It is not a live queue status; s shows when the request was accepted.'

// Suggested actions depend on the advisory lifecycle, independently of CVE assignment.
fn advisory_actions(a []string) []string {
	if a.len < 5 {
		return []string{}
	}
	mut actions := []string{}
	if a[1] in ['draft', 'published'] && a[2] == '-' {
		actions << 'c request CVE'
	}
	if a[1] == 'triage' {
		actions << 'd accept as draft'
	} else if a[1] == 'closed' {
		actions << 'd reopen as draft'
	}
	if a[1] == 'draft' {
		actions << 'p publish'
	}
	if a[1] in ['triage', 'draft'] {
		actions << 'x close'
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

fn tui_workflow(api Repository, options []string, args ...string) ! {
	terminal := os.exec(['stty', '-g'])
	if terminal.exit_code != 0 { return error('workflow requires an interactive terminal') }
	previous := os.signal_opt(.int, wait_for_workflow)!
	defer { os.signal_opt(.int, previous) or {} }
	dir := create_temp_dir('gsadv-error-')!
	defer { os.rmdir_all(dir) or {} }
	failure := os.join_path(dir, 'error.txt')
	os.setenv('GSADV_ERROR_FILE', failure, true)
	defer { os.unsetenv('GSADV_ERROR_FILE') }
	repo_args := if api.repo == '' { []string{} } else { ['--provider', api.provider, '-r', api.url()] }
	code := os.system_args([os.executable(), ...repo_args, args[0], ...options, '--', ...args[1..]])
	// An interrupted editor may leave echo/canonical input disabled.
	os.system_args(['stty', terminal.output.trim_space()])
	if code == 130 {
		return error_with_code('cancelled; recovery files, if created, are at the path printed above', 130)
	}
	if code != 0 {
		msg := (os.read_file(failure) or { '' }).trim_space()
		return error_with_code(if msg == '' { 'exited with status ${code}' } else { msg }, code)
	}
}

// The error of an action that was already shown with failure_prompt.
const shown_failure = 125

enum WorkflowResult {
	cancelled
	finished
	detached
}

fn workflow_options(args []string) ?[]string {
	if args[0] !in ['review', 'pr-review', 'pr-merge', 'issue-review', 'issue-fix', 'issue-related', 'similar',
		'fix', 'quickfix', 'follow-up'] && !(args[0] == 'new' && args.len > 1) {
		return []string{}
	}
	println('Choose a checkout and whether the agent runs in the foreground or background.')
	println('Enter  Current checkout, foreground\nw      New worktree, foreground\nd      Current checkout, background\nb      New worktree, background')
	local_merge := args[0] == 'pr-merge'
	println(if local_merge { 'Prefix with s for a local agent sandbox.' } else {
		'Prefix with s for the agent sandbox or p for a pmai box. For example, sd starts a sandboxed background run.'
	})
	prefix_hint := if local_merge { 's' } else { 's/p' }
	for {
		answer := action_input('AI run [Enter/w/d/b or ${prefix_hint} prefix, Esc cancels]: ') or { return none }
		mode := answer.trim_space().to_lower()
		prefix := mode[..int_min(1, mode.len)]
		checkout := if prefix in ['s', 'p'] { mode[1..] } else { mode }
		mut options := match checkout {
			'' { []string{} }
			'w' { ['--worktree'] }
			'd' { ['--detach'] }
			'b' { ['--worktree', '--detach'] }
			else { continue }
		}
		if prefix == 's' { options << '--sandbox' }
		if prefix == 'p' {
			if local_merge { continue }
			default_box := default_pmai_box()
			println('Pmai project path or ID. Enter uses ${default_box}.')
			box := action_input('Pmai box: ') or { return none }
			options << ['--box', if box.trim_space() == '' { default_box } else { box.trim_space() }]
		}
		return options
	}
	return none
}

// Run a workflow and, with pause, keep its output on screen until it is acknowledged.
// A failure is repeated in red and can be retried or resumed without the AI.
fn workflow_pause(api Repository, pause bool, args ...string) !WorkflowResult {
	return workflow_pause_options(api, pause, [], ...args)
}

fn workflow_pause_options(api Repository, pause bool, initial []string, args ...string) !WorkflowResult {
	mut cmd := args.clone()
	launch := workflow_options(args) or { return .cancelled }
	mut options := [...initial, ...launch]
	for {
		tui_workflow(api, options, ...cmd) or {
			if err.code() == 130 { return err }
			resume := resume_dir(err.msg())
			agent := setting('AI') or { agents[0] }
			// Continuing replays the saved Claude conversation; other agents start over.
			saved := if resume == '' { '' } else { claude_session(os.join_path(resume, 'claude.jsonl')) }
			keep := saved != '' && agent == agents[0] && args[0] != 'pr-merge'
			match failure_prompt(cmd[0], err.msg(), resume != '', keep) {
				'r' { continue }
				'u' { cmd = ['resume', resume]; options = []; continue }
				'c' { cmd = ['continue', resume]; options = []; continue }
				else {}
			}
			summary := err.msg().split_into_lines()[0] or { '' }
			mut hint := ''
			if resume != '' { hint += ' | u: gsadv resume ${os.quoted_path(resume)}' }
			if keep { hint += ' | c: gsadv continue ${os.quoted_path(resume)}' }
			return error_with_code('${cmd[0]} failed: ${summary}${hint}', shown_failure)
		}
		if '--detach' in options { return .detached }
		if pause { pause_key(term.green('${cmd[0]} done.') + ' Press Enter to return: ') }
		return .finished
	}
	return .cancelled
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

// Highlight a failure below the action output; Enter or Esc returns.
fn failure_prompt(name string, msg string, can_resume bool, can_continue bool) string {
	w, _ := terminal_size()
	println('')
	println(term.bold(term.red('✗ ${name} failed')))
	for i, line in msg.split_into_lines() {
		println(if i == 0 {
			term.red(line)
		} else if line.starts_with('Resume without AI:') {
			term.cyan(line)
		} else {
			line
		})
	}
	mut hints := ['r retry']
	if can_resume { hints << 'u resume without AI' }
	if can_continue { hints << 'c continue with the AI' }
	hints << 'Enter return'
	println(key_hints(hints, line_width(w)))
	for {
		k := pause_key('> ')
		if k == '' || k == 'r' || (k == 'u' && can_resume) || (k == 'c' && can_continue) { return k }
	}
	return ''
}

// Read one key; Enter, Esc and Ctrl+C return an empty string.
fn pause_key(prompt string) string {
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
		if k in ['\n', '\r', '\x1b', '\x03', '\x04'] { return '' }
		if k != '' { return k }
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
fn run_tui_action(k string, api Repository, id string, input string) !WorkflowResult {
	match k {
		'C' {
			credits_tui(api, id)!
		}
		'e' {
			return advisory_tui(api, id, k)
		}
		'r' {
			if input == '' { return advisory_tui(api, id, k) }
			ctx := action_input('Review source with AI. Extra context (optional; Esc cancels): ') or { return .cancelled }
			return workflow_pause(api, true, 'review', input, ctx)
		}
		'R' {
			if api.source(input)!.kind == 'issues' {
				ctx := action_input('Investigate this issue and draft a comment. Extra context (optional, Esc cancels): ') or { return .cancelled }
				return workflow_pause(api, true, 'issue-review', input, ctx)
			} else {
				ctx := action_input('Review the PR/MR for its contributor with AI. Extra context (optional; Esc cancels): ') or { return .cancelled }
				return workflow_pause(api, true, 'pr-review', input, ctx)
			}
		}
		'M' {
			if api.source(input)!.kind == 'issues' { return workflow_pause(api, true, 'comment', input) }
			println('🤖 Merge with AI into one local commit. Choose a worktree to keep it on a separate branch.')
			ctx := action_input('Custom merge instructions (optional, Esc cancels): ') or { return .cancelled }
			return workflow_pause(api, true, 'pr-merge', input, ctx)
		}
		'D' {
			return workflow_pause(api, true, 'comment', input)
		}
		'Q' {
			return workflow_pause_options(api, true, ['--quick'], 'pr-review', input)
		}
		'S' {
			ctx := action_input('Implement the issue locally. Extra context (optional, Esc cancels): ') or { return .cancelled }
			return workflow_pause(api, true, 'issue-fix', input, ctx)
		}
		'B' {
			ctx := action_input('Find related issues and draft cross-references. Extra context (optional, Esc cancels): ') or { return .cancelled }
			return workflow_pause(api, true, 'issue-related', input, ctx)
		}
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
				action_input('commit or issue/PR URL [context] (Ctrl+C/Esc cancels): ') or { return .cancelled }
			}
			trimmed := args.trim_space()
			if trimmed == '' { return .cancelled }
			ctx := if trimmed.contains(' ') { trimmed.all_after_first(' ') } else { '' }
			return workflow_pause(api, true, 'new', trimmed.all_before(' '), ctx)
		}
		else {
			if input == '' {
				return advisory_tui(api, id, 'v')
			}
			if !input.starts_with('https://') {
				view_text(local_commit_text(input)!, .diff)!
				return .finished
			}
			s := api.source(input)!
			if s.kind in ['pull', 'merge_requests'] {
				diff := api.pr_diff(s.ref)!
				view_text(if diff.trim_space() == '' { 'No changes in this diff.' } else { diff }, .diff)!
			} else {
				view_text(api.source_text(s, false)!, .markdown)!
			}
		}
	}
	return .finished
}

fn similar_tui(api Repository, input string) !WorkflowResult {
	println('Find similar bugs with AI using ${input} as a template; results open as a saved report.')
	println('Example: Look for the same missing bounds check in related parsers and callers.')
	println('Enter to search; Ctrl+C or Esc to cancel. Ctrl+C also cancels the running AI.')
	ctx := action_input('extra context (optional): ') or { return .cancelled }
	return workflow_pause(api, true, 'similar', input, ctx)
}

// Stay on the same advisory while viewing, editing, reviewing and finding related bugs.
fn advisory_tui(api Repository, id string, first string) !WorkflowResult {
	mut action := first
	for {
		match action {
			'v' { view_text(api.advisory(id)!, .advisory)! }
			'e' { workflow_pause(api, false, 'edit', id)! }
			'b' {
				result := similar_tui(api, id)!
				if result != .finished { return result }
			}
			'r' {
				println('Review ${id} with AI, then inspect its proposed changes in \$EDITOR.')
				println('Example: Check the affected versions and whether the fix addresses the root cause.')
				println('Enter to review; Ctrl+C or Esc to cancel. Ctrl+C also cancels the running AI.')
				ctx := action_input('extra context (optional): ') or { return .cancelled }
				result := workflow_pause(api, false, 'review', id, ctx)!
				if result != .finished { return result }
			}
			else {}
		}
		action = action_input('[v]iew advisory, [r] AI review, [b] similar bugs, [e]dit. Press Enter to return: ') or { return .finished }
		if action !in ['v', 'r', 'b', 'e'] { return .finished }
	}
	return .finished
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
				64 { return if split { 'p' } else { 'k' } }
				65 { return if split { 'n' } else { 'j' } }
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
	mut sel := int_max(0, credit_roles.map(it.typ).index(current))
	mut top := 0
	mut screen := TuiScreen{}
	for {
		w, h := terminal_size()
		layout := tui_layout(h, 2, 2)
		page := layout.page
		top = list_top(top, sel, credit_roles.len, page)
		mut body := []string{}
		for i in top .. int_min(credit_roles.len, top + page) {
			role := credit_roles[i]
			number := if i == 9 { 0 } else { i + 1 }
			line := '${number} ${role.typ:-23} ${role.description}'
			body << if i == sel { term.inverse(line) } else { line }
		}
		screen.draw(list_frame(layout, [term.bold('Available credit roles'), ''], body,
			[credit_roles[sel].description, 'j/k or arrows: move; Enter/1-9/0: select; Esc/Ctrl+C: cancel']), w, h)
		k := key(w, h)
		match k {
			'\x1b', '\x03', 'q' { return none }
			'\n', '\r' { return credit_roles[sel].typ }
			'j', '\x1b[B' { sel = int_min(sel + 1, credit_roles.len - 1) }
			'k', '\x1b[A' { sel = int_max(sel - 1, 0) }
			else {
				if k.len == 1 && k[0].is_digit() {
					i := if k == '0' { 9 } else { k.int() - 1 }
					return credit_roles[i].typ
				}
			}
		}
	}
	return none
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
			credit_description(credits[sel].typ)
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
		match k {
			'j', '\x1b[B' { sel++ }
			'k', '\x1b[A' { sel-- }
			'J', '\x1b[6~' { sel += 10 }
			'K', '\x1b[5~' { sel -= 10 }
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
				credits = change_credit(credits, index, Credit{login, typ}) or {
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

fn tui(label_override ?string) {
	mut api := Repository(GitHub{})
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
	mut follow_ups := [][]string{}
	mut drafts := [][]string{}
	mut drafts_checked := time.now()
	mut agent_rows := [][]string{}
	mut merge_runs := map[string]AgentRun{}
	mut agents_checked := time.now().add(-time.second)
	mut agent_focus := ''
	mut job_started := false
	mut draft_source := ''
	mut reports_dir := ''
	mut report_dirs := 0
	mut report_revision := 0
	mut git_status := 'loading...'
	mut loader := TuiLoader{}
	mut sources := TuiSourceLoader{}
	mut source_revisions := [-1, -1]
	action_results := chan TuiActionResult{cap: 1}
	mut pending_action := ''
	mut loaded := []bool{len: tui_tab_order.len}
	loaded[tui_agents] = true
	mut lists := []TuiList{len: tui_tab_order.len}
	mut changed := []bool{len: tui_tab_order.len, init: true}
	mut links := AdvisoryLinks{}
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
	mut split := false
	raw()
	loader.request(api, .reports, false)
	loader.request(api, .follow_ups, false)
	loader.request(api, .commits, false)
	loader.request(api, .git_status, false)
	loader.request(api, .repository, false)
	if !label_known { loader.request(api, .issue_label, false) }
	for {
		mut reports_reordered := false
		mut follow_ups_changed := false
		mut agents_changed := false
		mut agents_refreshed := false
		focus_agent := agent_focus != ''
		previous_agent := if focus_agent {
			agent_focus
		} else if !job_started {
			if index := lists[tui_agents].visible[sel[tui_agents]] {
				if entry := agent_rows[index] { entry[0] } else { '' }
			} else { '' }
		} else { '' }
		if job_started || focus_agent {
			view = tui_agents
			split = false
			preview = TuiPreview{}
			sel[view], top[view], state_filters[view], queries[view] = 0, 0, 0, ''
			agents_checked = time.now().add(-time.second)
			agent_focus = ''
			job_started = false
		}
		previous_report := if index := lists[4].visible[sel[4]] {
			if entry := reports[index] { entry[0] } else { '' }
		} else { '' }
		previous_follow_up := if index := lists[tui_follow_ups].visible[sel[tui_follow_ups]] {
			if entry := follow_ups[index] { entry[0] } else { '' }
		} else { '' }
		mut completed := TuiActionResult{}
		if action_results.try_pop(mut completed) == .success {
			pending_action = ''
			status = completed.message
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
					status = 'CVE request accepted. Assignment is asynchronous. Ctrl+R reload, s status'
				}
			}
			loader.request(api, .advisories, true)
		}
		for {
			result := loader.poll(api) or { break }
			// A late load failure must not hide an action result or cancellation.
			if result.error != '' && status == '' {
				status = '${result.kind}: ' + result.error.replace('\n', ' ')
				if result.kind == .repository { status += '. Use -r owner/repo or GSADV_REPO. Ctrl+R retries.' }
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
							changed[4], reports_reordered = true, true
						}
						continue
					}
					if result.rows != reports {
						reports, changed[4], reports_reordered = result.rows, true, true
					}
					if !loaded[4] && !view_chosen && reports.len == 0 { view = 0 }
					loaded[4] = true
					report_dirs = 0
					report_revision++
					states_checked = time.now()
				}
				.follow_ups {
					if result.rows != follow_ups {
						follow_ups, changed[tui_follow_ups], follow_ups_changed = result.rows, true, true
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
						if resort {
							sort_reports(mut reports)
							reports_reordered = true
						}
					}
				}
				.issue_label {
					if !label_known { label, label_known = result.text, true }
					if api.repo != '' { sources.request(api, label, state_filters, false) }
				}
			}
		}
		if api.repo != '' {
			failure := sources.poll(api)
			if failure != '' && status == '' { status = failure }
			for v in [2, 3] {
				list := sources.list(api.issue_query(label, v, state_filters[v])) or { continue }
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
		if api.repo != '' && (view == tui_unstaged || !loaded[tui_unstaged])
			&& time.since(drafts_checked) >= time.second {
			drafts_checked = time.now()
			fresh := api.review_rows() or {
				if status == '' { status = 'review drafts: ${err}' }
				drafts
			}
			if fresh != drafts { drafts, changed[tui_unstaged] = fresh.clone(), true }
			loaded[tui_unstaged] = true
		}
		if view in [3, tui_agents] && time.since(agents_checked) >= time.second {
			agents_checked = time.now()
			agents_refreshed = true
			if runs := agent_runs() {
				fresh := agent_tui_rows(runs)
				if fresh != agent_rows {
					new_merges := pr_merge_runs(runs)
					for target_url, old in merge_runs {
						if old.active() && old.project == '${api.provider}:${api.host}/${api.repo}'
							&& !new_merges[target_url].active() {
							loader.request(api, .git_status, true)
							loader.request(api, .commits, true)
							break
						}
					}
					merge_runs = new_merges.clone()
					lists[3].formatted.clear()
					agent_rows, changed[tui_agents], agents_changed = fresh.clone(), true, true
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
		filters := api.tui_states(view)
		w, h := terminal_size()
		width := line_width(w)
		list_h := if split { int_min(int_max(1, h / 3), h - 1) } else { h }
		layout := if list_h == 0 { TuiLayout{} } else if split { tui_layout(list_h, 2, 0) } else { tui_layout(h, 3, 3) }
		entries_by_view := [advs, cms, items, prs, reports, follow_ups, drafts, agent_rows]
		for v, entries in entries_by_view {
			if changed[v] {
				lists[v].rebuild(entries, advs, links, v)
				lists[v].mark(entries, marks, v)
				if v in [2, 3] && api.repo != '' { lists[v].mark_unread(entries, api.seen()) }
				changed[v] = false
			}
			lists[v].filter(entries, queries[v], api.tui_states(v)[state_filters[v]],
				if v == tui_unstaged { draft_source } else { '' })
		}
		visible := lists.map(it.visible)
		if reports_reordered && view_chosen && previous_report != '' {
			for i, index in visible[4] {
				if reports[index][0] == previous_report {
					sel[4] = i
					break
				}
			}
		}
		if follow_ups_changed && previous_follow_up != '' {
			for i, index in visible[tui_follow_ups] {
				if follow_ups[index][0] == previous_follow_up {
					sel[tui_follow_ups] = i
					break
				}
			}
		}
		if (agents_changed || focus_agent) && previous_agent != '' {
			for i, index in visible[tui_agents] {
				if agent_rows[index][0] == previous_agent {
					sel[tui_agents] = i
					break
				}
			}
		}
		advisory_matches := lists[0].matches
		page := layout.page
		n := visible[view].len
		sel[view] = if n == 0 { 0 } else { int_min(int_max(sel[view], 0), n - 1) }
		active_entries := entries_by_view[view]
		mut selected := if n > 0 { visible[view][sel[view]] } else { -1 }
		if split && preview.ref == '' && selected >= 0 {
			if loaded_preview := start_preview(api, view, active_entries[selected]) {
				preview = loaded_preview
			}
		}
		if split && preview.ref != '' && selected >= 0 && (active_entries[selected][0] or { '' }) != preview.ref {
			// A refresh or a shared mark can move the item while its preview is open.
			selected = -1
			for i, index in visible[view] {
				if (active_entries[index][0] or { '' }) == preview.ref {
					sel[view], selected = i, index
					break
				}
			}
		}
		if view == tui_agents && split && preview.ref != '' && agents_refreshed {
			if selected >= 0 {
				update_agent_doc(mut preview.doc, agent_preview_text(preview.ref))
			} else {
				preview = TuiPreview{}
			}
		}
		rows := lists[view].rows
		selected_row := lists[view].positions[sel[view]] or { 0 }
		list_top_row := list_top(if sel[view] == 0 { 0 } else { top[view] }, selected_row, rows.len, page)
		if !split { top[view] = list_top_row }
		input := if view in [1, 2, 3] && selected >= 0 && active_entries[selected].len >= 3 {
			active_entries[selected][0]
		} else { '' }
		merge_run := if view == 3 { merge_runs[input.to_lower()] } else { AgentRun{} }
		merge_badge := pr_merge_symbol(merge_run.state)
		ai := if selected >= 0 { lists[view].links[selected] } else { -1 }
		id := if ai >= 0 && ai < advs.len && advs[ai].len >= 5 { advs[ai][0] } else { '' }
		target := if input != '' { input } else { id }
		report := if view == 4 && selected >= 0 && reports[selected].len >= 9 { reports[selected] } else { []string{} }
		follow_up := if view == tui_follow_ups && selected >= 0 { follow_ups[selected] } else { []string{} }
		follow_up_name := if follow_up.len > 0 { follow_up_title(follow_up) } else { '' }
		mut mark_target := if report.len > 0 { 'report:' + report[3] } else if follow_up.len > 0 { follow_up[0] } else { target }
		mut mark_name := if report.len > 0 { report[3] } else if follow_up_name != '' { follow_up_name } else { target }
		mut current := if view == 4 { marks[mark_key(report, 4)] or { Mark{} } } else { marks[invalid_key(mark_target)] or { Mark{} } }
		mut reason := if current.kind == 'invalid' { current.reason } else { '' }
		actions := if id != '' {
			api.actions(advs[ai])
		} else {
			[]string{}
		}
		records_title := if api.provider == 'gitlab' { 'disclosures' } else { 'advisories' }
		prs_title := if api.provider == 'gitlab' { 'MRs' } else { 'PRs' }
		mut tabs := ['${records_title} ${visible[0].len} (${lists[0].state})', 'commits ${visible[1].len}',
			'issues ${visible[2].len} (${lists[2].state})', '${prs_title} ${visible[3].len} (${lists[3].state})',
			'Reports ${visible[4].len} (${lists[4].state})',
			'Follow-ups ${visible[tui_follow_ups].len} (${lists[tui_follow_ups].state})',
			'Unstaged ${visible[tui_unstaged].len}',
			if view == tui_agents { 'Agents ${visible[tui_agents].len} (${lists[tui_agents].state})' } else { 'Agents' }]
		repo_pending := loader.running(.repository)
		for v in 0 .. tabs.len {
			if !loaded[v] { tabs[v] += if v !in [1, 4, tui_follow_ups] && api.repo == '' && !repo_pending { ' unavailable' } else { ' loading...' } }
		}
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
		} else if view !in [1, 4, tui_follow_ups, tui_agents] && repo_pending {
			loading = repo_name
		} else if view == 0 && loader.running(.advisories) {
			loading = 'Fetching ${records_title} and release status (${loader.seconds(.advisories)}s)'
		} else if view in [2, 3] && api.repo != '' {
			if loader.running(.issue_label) && !label_known {
				loading = 'Reading the issue label (${loader.seconds(.issue_label)}s)'
			} else if list := sources.list(api.issue_query(label, view, state_filters[view])) {
				if !list.done {
					name := if view == 2 { 'issues' } else { prs_title }
					elapsed := time.since(list.started).milliseconds() / 1000
					loading = 'Fetching ${name} | page ${list.page} (${elapsed}s)'
				}
			}
		}
		tab := tui_tab_order.index(view)
		tab_line := tui_tabs(tui_tab_order.map(tabs[it]), tab, width)
		columns := if view == 0 {
			advisory_columns(w)
		} else if view == 4 {
			report_columns(w)
		} else if view == tui_follow_ups {
			if w < 60 { 'ITEM' } else { '${"SOURCE FINDING":-20} ITEM' }
		} else if view == tui_unstaged {
			'SOURCE / REVIEW'
		} else if view == tui_agents {
			'STATE        TASK / TARGET'
		} else if w < 40 {
			if view == 1 { 'SUBJECT' } else { 'NUMBER TITLE' }
		} else if w < 80 {
			if view == 1 { '   COMMIT     SUBJECT' } else { 'NUMBER TYPE STATE COMMENTS TITLE' }
		} else if view == 1 {
			'   ${'COMMIT':-10} ${'DATE':-10} ${table_cell('ADVISORY', commit_advisory_width)} SUBJECT'
		} else {
			'${'NUMBER':-8} ${'TYPE':-5} ${'STATE':-7} ${'COMMENTS':8} ${'ADVISORY':-20} TITLE'
		}
		mut body := []string{}
		for entry in rows[list_top_row..int_min(rows.len, list_top_row + page)] {
			if entry.index < 0 {
				body << commit_tag_row(entry.tag, w)
			} else {
				badge := if view == 3 { pr_merge_symbol(merge_runs[active_entries[entry.index][0].to_lower()].state) } else { '' }
				body << lists[view].line(entry.index, active_entries, advs, view, w, entry.index == selected, badge)
			}
		}
		if n == 0 {
			body << term.dim(if !loaded[view] && view !in [1, 4, tui_follow_ups] && api.repo == '' && !repo_pending {
				'Cannot find repository. Use -r owner/repo or GSADV_REPO. Ctrl+R retries.'
			} else if loading != '' {
				'Loading... ${loading}'
			} else if !loaded[view] {
				'Loading... You can switch tabs or quit while requests run.'
			} else if queries[view] != '' {
				'No matches. Press / to change or clear the text filter.'
			} else if view == 4 {
				'No REPORT.md files under ${reports_dir}. Press , to change antfind/attic or Ctrl+R to reload.'
			} else if view == tui_follow_ups {
				'No follow-up items in this filter. Press f/F to change it or Ctrl+R to reload RESULT.md files.'
			} else if view == tui_agents {
				'No agent runs in this view. Start an AI task or change the state filter with f/F.'
			} else if view == tui_unstaged && draft_source != '' {
				'No review drafts for this source. Press / to change or clear the filter.'
			} else if view == tui_unstaged {
				'No unposted issue or PR/MR reviews. Press R on an issue or PR/MR to draft one.'
			} else if view == 0 {
				'No entries. Press f/F to change the filter or Ctrl+R to reload.'
			} else if view == 1 && grep != '' {
				'No commits match ${grep}. Press , to change the grep setting (empty shows all) or n to enter a commit/URL.'
			} else if view >= 2 {
				'No entries. Press , to change the label setting, f/F for state or Ctrl+R to reload.'
			} else {
				'No entries. Press Ctrl+R to reload or n to enter a commit/URL.'
			})
		}
		mark_note := if current.kind == '' { '' } else { '${mark_symbol(current.kind)} ${current.describe()} (m changes)' }
		hint := if pending_action != '' {
			'Updating ${pending_action}... You can keep browsing; other changes and quitting wait for completion.'
		} else if status != '' {
			status
		} else if loading != '' && n == 0 {
			'Tab switches views, q quits'
		} else if view == 4 && loading != '' && (!loaded[4] || loader.seconds(.reports) > 0) {
			loading
		} else if report.len > 0 {
			report_hint(report)
		} else if follow_up.len > 0 {
			'${follow_up_name} | ${follow_up[1]}'
		} else if view == tui_follow_ups {
			'Check antfind and attic in settings (,)'
		} else if view == tui_unstaged {
			if selected >= 0 { active_entries[selected][0] } else { 'Review drafts for this repository' }
		} else if view == tui_agents {
			if selected >= 0 {
				entry := active_entries[selected]
				[entry[0], entry[6], entry[4]].filter(it != '').join(' | ')
			} else { 'Agent runs across all projects' }
		} else if merge_run.id != '' {
			agent_name := term.strip_ansi(merge_run.agent).replace('\n', ' ').replace('\r', ' ')
			merge_state := if merge_run.state == 'running' { 'in progress' } else { merge_run.state }
			'${merge_badge} Merge ${merge_state} | W agent | ${agent_name}'
		} else if id != '' {
			cve := match advs[ai][2] {
				'requested*' { 'CVE request recorded locally. Ctrl+R reload, s status' }
				'-' { if api.provider == 'gitlab' { 'no CVE referenced' } else { 'no CVE assigned; request status unknown' } }
				else { if api.provider == 'gitlab' { 'CVE references: ' + advs[ai][2] } else { advs[ai][2] } }
			}
			visibility := if advs[ai].len > 7 && advs[ai][7] != '' { advs[ai][7] + ' | ' } else { '' }
			if view == 0 { release_hint(advs[ai]) + ' | ' } else { '' } + '${id} | ${advs[ai][1]} | ${visibility}${cve}'
		} else if !loaded[view] && loading != '' {
			loading
		} else {
			'No advisory selected; N writes a draft manually; n drafts from a commit, issue or PR'
		}
		filter_label := if view == tui_unstaged && draft_source != '' { draft_source } else { queries[view] }
		filter_hint := if filter_label == '' { hint } else { '/${filter_label} | ${hint}' }
		column_line := term.dim(marked_row(columns, '', w))
		mut headers := if split {
			[term.bold(tab_line), column_line]
		} else {
			[term.bold(header), term.bold(tab_line), column_line]
		}
		// Keep the active view visible when a short terminal only has one header.
		if !split && layout.head == 1 { headers[0] = headers[1] }
		mut item_hints := if view == 4 {
			['a actions', 'm mark', 'Enter preview', 'v view', 'e edit', 'o result', 'd advisory', 'b similar', 's similar.md', 't attic']
		} else if view == tui_follow_ups {
			['a actions', 'm mark', 'Enter preview', 'v view', 'o result']
		} else if view == tui_unstaged {
			['Enter preview', 'v view']
		} else if view == tui_agents {
			['Enter preview', 'v live log', 'x interrupt', 'd delete', 'r resume', 'f/F state']
		} else if view == 2 {
			['u unstaged', 'a actions', 'Enter preview', 'M comment', 'S implement', 'R investigate', 'B related issues', 'm mark', 'n new']
		} else if view == 3 {
			['M merge with AI', 'Q quick review', 'a actions', 'v diff', 'u unstaged', 'Enter conversation', 'm mark', 'e edit', 'r review', 'n new', 'N manual draft', 'A agent']
		} else {
			['a actions', 'm mark', 'Enter preview', 'v view', 'e edit', 'r review', 'n new', 'N manual draft', 'A agent']
		}
		if merge_run.id != '' { item_hints.insert(2, 'W merge agent') }
		mut frame := list_frame(layout, headers, body, [filter_hint,
			if mark_note != '' { mark_note } else { key_hints(item_hints, width) },
			key_hints(['? help', 'q quit', 'hjkl move', '/ text', ', settings', 'f/F state', 'g/G first/last', 'Ctrl+R reload'], width)])
		if split {
			if preview.ref == '' {
				message := if loaded[view] { 'No item to preview' } else { 'Waiting for items...' }
				if preview.doc.text != message { preview.doc.set_text(message, .plain, false) }
			} else {
				if preview.poll() && view == 3 {
					api.mark_seen(preview.seen_row) or { status = 'seen state: ${err}' }
					changed[2], changed[3] = true, true
					continue
				}
				if h - frame.len > 2 {
					badge := if merge_badge == '' { '' } else { merge_badge + ' ' }
					frame << term.inverse(' Preview ${badge}${preview.title} ')
				}
			}
			frame << preview.doc.frame(w, h - frame.len, true)
		}
		screen.draw(frame, w, h)
		if split { preview.doc.cursor(w, h) }
		mut k := ''
		for {
			if loader.results.len > 0 || sources.results.len > 0 || action_results.len > 0 || (preview.ref != '' && preview.result.len > 0) { break }
			k = poll_key(split)
			nw, nh := terminal_size()
			if k != '' || nw != w || nh != h || time.since(marks_checked) >= time.second { break }
		}
		if k == '' { continue }
		view_chosen = true
		pr_key := k in ['v', 'a', 'M', 'Q', 'W', 'D'] && view == 3 && selected >= 0
		agent_key := view == tui_agents && selected >= 0 && k in ['v', 'd', 'x', 'r']
		if split && (preview.doc.entering || (!pr_key && !agent_key && k !in ['\t', '\x1b[Z'])) {
			if !preview.doc.entering && k in ['j', 'k', '\x1b[A', '\x1b[B'] {
				step := if k in ['j', '\x1b[B'] { 1 } else { -1 }
				next := if selected < 0 { sel[view] } else { sel[view] + step }
				if next >= 0 && next < n {
					preview = start_preview(api, view, active_entries[visible[view][next]]) or { continue }
					sel[view] = next
				}
			} else {
				if !preview.doc.entering && k in ['n', 'p'] {
					k = if k == 'n' { 'j' } else { 'k' }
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
		mut show_input := input
		status = ''
		if view == tui_agents && k in ['v', 'x', 'd', 'r'] {
			if selected < 0 { status = 'Select an agent run'; continue }
			id_run := active_entries[selected][0]
			screen.width = 0
			match k {
				'v' { agent_tui_log(id_run) or { status = err.msg() } }
				'x' {
					if tui_dialog('Interrupt agent run ${id_run}? [y/N]') == 'y' {
						status = 'Interrupt requested for ${id_run}'
						interrupt_agent_run(id_run) or { status = err.msg() }
					}
				}
				'd' {
					if tui_dialog('Delete agent run ${id_run}, its logs and any saved detached recovery? [y/N]') == 'y' {
						status = 'Deleted agent run ${id_run}'
						delete_agent_run(id_run) or { status = err.msg() }
					}
				}
				'r' {
					if pending_action != '' { continue }
					record := agent_status(agent_run_dir(id_run) or { status = err.msg(); continue }) or {
						status = err.msg()
						continue
					}
					if record.active() { status = 'Wait for the agent to stop before resuming'; continue }
					if !os.is_file(os.join_path(record.recovery, 'session.json')) { status = 'No recovery files for ${id_run}'; continue }
					cooked()
					workflow_pause(api, true, 'resume', record.recovery) or { status = err.msg(); WorkflowResult.cancelled }
					raw()
				}
				else {}
			}
			agents_checked = time.now().add(-time.second)
			continue
		}
		if view == tui_agents && k in ['a', 'm', 'i', 'I', 'c', 'p', 'e', 'b', 'n', 'N', 's', 'C', 'M', 'R', 'S', 'B'] {
			continue
		}
		mut fix_command := ''
		mut follow_up_fix := false
		if k == 'u' && view in [2, 3] && input != '' {
			drafts = api.review_rows() or { status = err.msg(); continue }
			loaded[tui_unstaged], changed[tui_unstaged] = true, true
			drafts_checked = time.now()
			view = tui_unstaged
			draft_source, queries[view] = input, ''
			sel[view], top[view] = 0, 0
			continue
		}
		if view == tui_unstaged && k == 'v' && selected >= 0 {
			screen.width = 0
			cooked()
			view_text(review_draft_text(active_entries[selected]), .markdown) or { status = err.msg() }
			raw()
			continue
		}
		if view == tui_unstaged && k in ['a', 'm', 'i', 'I', 'c', 'd', 'p', 'x', 'v', 'e', 'r', 'b', 'n', 'N', 's', 'C', 'M', 'R', 'S', 'B'] {
			continue
		}
		if k == 'a' {
			screen.width = 0
			if view == tui_follow_ups {
				if follow_up.len == 0 {
					status = 'no follow-up selected'
					continue
				}
				k = tui_dialog('Actions for ${follow_up_name}\n${follow_up_row(follow_up, 0)}\n\n' +
					'v view this item\no view its RESULT.md\nf fix locally with AI (leaves edits for review)\n' +
					'm mark (including fixed)\n\nChoose a key; Enter/Esc cancels.')
				if k !in ['v', 'o', 'f', 'm'] { continue }
				follow_up_fix = k == 'f'
			} else if view == 4 {
				if report.len == 0 {
					status = 'no report selected'
					continue
				}
				k = tui_dialog('Actions for ${report[3]}\n${hint}' + if mark_note == '' { '' } else { '\n${mark_note}' } +
					'\n\nv view REPORT.md\ne edit REPORT.md in \$EDITOR\nf fix with AI after confirming the bug (commits locally)\n' +
					'F quickfix with AI using the suggested patch (no builds or tests)\n' +
					if os.exists(wip_path(report[0])) { 'w view WIP.txt\n' } else { '' } +
					if os.exists(result_path(report[0])) { 'o view RESULT.md\n' } else { '' } +
					if os.exists(advisory_path(report[0])) { 'd view ADVISORY.md (advisory draft from the fix)\n' } else { '' } +
					'b find similar bugs using it as a template (saved as SIMILAR.md)\n' +
					if report.len >= 11 && report[10] != '' { 's view SIMILAR.md\n' } else { '' } +
					't move to the attic (${project_setting('attic')})\nm mark (important, wip, pin, ignore, invalid)\n\nChoose a key; Enter/Esc cancels.')
				if k !in ['v', 'e', 'f', 'F', 'o', 'w', 'd', 'b', 's', 't', 'm'] { continue }
				fix_command = match k {
					'f' { 'fix' }
					'F' { 'quickfix' }
					else { '' }
				}
			} else {
				if target == '' {
					status = 'no item selected'
					continue
				}
				what := ['', 'commit', 'issue', if api.provider == 'gitlab' { 'MR' } else { 'PR' }][view]
				source_menu := if input == '' { '' } else {
					'Selected ${what}:\n' +
						if view == 2 { 'M post a discussion comment\nS implement the issue locally with AI\nR investigate requirements and draft a comment\nB find related issues and draft cross-references\n' } else { '' } +
						if view == 3 { 'M merge with AI into one local commit\nQ quick review from description and diff\nR review it and draft a comment for the contributor\nD post a discussion comment\n' } else { '' } +
						if view == 3 && merge_run.id != '' { 'W open the merge run in Agents\n' } else { '' } +
						if view in [2, 3] { 't change title\nE edit description in \$EDITOR\n' } else { '' } +
						'r AI review\nn draft an advisory from it with AI\nb find similar bugs using it as a template\n\n'
				}
				advisory_menu := if id == '' { '' } else {
					'Advisory ${id}:\nv view\ne edit\ns status details\n' + if input == '' { 'r AI review\nb find similar bugs using it as a template\n' } else { '' } +
						if api.provider == 'github' { 'C manage credits\n' } else { '' } + actions.map(it + '\n').join('') + '\n'
				}
				fixed_mark := if view == 0 { ', fixed' } else { '' }
				k = tui_dialog('Actions for ${target}\n${hint}' + if mark_note == '' { '' } else { '\n${mark_note}' } + '\n\n' +
					source_menu + advisory_menu + 'N write a draft manually\nm mark (important, wip, pin, ignore, invalid${fixed_mark})\n\nChoose a key; Enter/Esc cancels.')
				if k == 'v' && id != '' {
					show_input = ''
				} else if k !in ['s', 'e', 'r', 'b', 'C', 'M', 'Q', 'D', 'W', 'R', 'S', 'B', 'N', 'n', 'm', 't', 'E'] && !actions.any(it.starts_with(k + ' ')) {
					continue
				}
			}
		}
		if k == 'W' && view == 3 {
			if merge_run.id == '' { status = 'No merge agent for this PR/MR' }
			agent_focus = merge_run.id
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
				'i': 'important'
				'w': 'wip'
				'p': 'pin'
				'x': 'ignore'
				'!': 'invalid'
			}
			if view in [0, tui_follow_ups] { kinds['f'] = 'fixed' }
			choice := tui_dialog('Mark ${mark_name} for everyone using gsadv on ${api.repo}' +
				if current.kind == '' { '' } else { '\nCurrent: ${current.describe()}' } +
				'\n\ni * important\nw @ work in progress (note who and what)\np 📌 pin to the top of the list\n' +
				'x - ignore (dim, sort last)\n! ! invalid (requires a reason)\n' +
				if 'f' in kinds { 'f ✓ fixed\n' } else { '' } +
				'u   remove the mark\n\nChoose a key; Enter/Esc cancels.')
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
		if pending_action != '' && (fix_command != '' || follow_up_fix || k in ['q', '\x03', 'c', 'd', 'p', 'x', 't', 'E', 'e', 'r', 'n', 'N', 'C', 'M', 'Q', 'D', 'R', 'S', 'B', 'b', 'v']) {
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
				println('Fix ${follow_up_name} with AI. Review the resulting edits in the working tree.')
				if ctx := action_input('Extra context (optional; Enter starts, Esc cancels): ') {
					outcome := workflow_pause(api, true, 'follow-up', follow_up[1], follow_up_digest(follow_up[3]), ctx) or { status = err.msg(); WorkflowResult.cancelled }
					job_started = outcome == .detached
					loader.request(api, .git_status, true)
					loader.request(api, .follow_ups, true)
				}
			} else {
				shown := if k == 'o' { os.read_file(follow_up[1]) or { 'error: ${err}' } } else { follow_up_text(follow_up) }
				view_text(shown, .markdown) or { status = 'error: ${err}' }
			}
			raw()
			continue
		}
		if view == 4 && (fix_command != '' || k in ['v', 'e', 'o', 'w', 'd', 'b', 's', 't']) {
			if report.len == 0 {
				status = 'no report selected'
				continue
			}
			path := report[0]
			screen.width = 0
			if k == 't' {
				if tui_dialog('Move ${os.dir(path)} to the attic? [y/N] ') == 'y' {
					dest := move_to_attic(path, reports_dir, project_setting('attic')) or {
						status = 'error: ${err}'
						continue
					}
					status = 'Moved ${report[3]} to ${dest}'
					loader.request(api, .reports, true)
					loader.request(api, .follow_ups, true)
				}
				continue
			}
			if k == 'o' && !os.exists(result_path(path)) {
				status = 'no RESULT.md yet; press a, then f or F to run a fix'
				continue
			}
			if k == 'd' && !os.exists(advisory_path(path)) {
				status = 'no ADVISORY.md yet; press a, then f or F to run a fix'
				continue
			}
			if k == 'w' && !os.exists(wip_path(path)) {
				status = 'no fix is running for this report'
				continue
			}
			if k == 's' && !os.exists(similar_path(path)) {
				status = 'no SIMILAR.md yet; press b to search for similar bugs'
				continue
			}
			if (fix_command != '' || k == 'b') && api.repo == '' {
				status = 'Repository unavailable. Wait for loading or press Ctrl+R to retry.'
				continue
			}
			cooked()
			if k == 'e' {
				sh('${os.getenv_opt('EDITOR') or { 'vi' }} "\$1"', path)
			} else if fix_command != '' {
				println(if fix_command == 'quickfix' {
					'Quickfix ${report[3]} with AI. Review and apply the suggested patch without building or running tests.'
				} else {
					'Fix ${report[3]} with AI in the checkout; a verified fix is committed locally, never pushed.'
				})
				println('The default Claude preset may edit files; set GSADV_AI to change the agent or its permissions.')
				if ctx := action_input('Extra context (optional; Enter starts, Esc cancels): ') {
					outcome := workflow_pause(api, true, fix_command, path, ctx) or { status = err.msg(); WorkflowResult.cancelled }
					job_started = outcome == .detached
				}
				loader.request(api, .git_status, true)
				loader.request(api, .follow_ups, true)
			} else if k == 'b' {
				outcome := similar_tui(api, path) or { status = err.msg(); WorkflowResult.cancelled }
				job_started = outcome == .detached
			} else {
				shown := match k {
					'o' { result_path(path) }
					'w' { wip_path(path) }
					'd' { advisory_path(path) }
					's' { similar_path(path) }
					else { path }
				}
				vf := match k {
					'w' { ViewFormat.plain }
					'd' { ViewFormat.advisory }
					else { ViewFormat.markdown }
				}
				view_text(os.read_file(shown) or { 'error: ${err}' }, vf) or { status = 'error: ${err}' }
			}
			raw()
			loader.request(api, .reports, true)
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
				preview = start_preview(api, view, active_entries[selected]) or {
					status = 'no item selected to preview'
					continue
				}
				split = true
			}
			'j', '\x1b[B' { sel[view]++ }
			'k', '\x1b[A' { sel[view]-- }
			'J', '\x1b[6~' { sel[view] += 10 }
			'K', '\x1b[5~' { sel[view] -= 10 }
			'g' { sel[view] = 0 }
			'G' { sel[view] = int_max(0, n - 1) }
			'\t', '\x1b[Z', 'l', 'h', '\x1b[C', '\x1b[D', 'H', 'L' {
				// Jump to a linked entry in the destination view when there is one.
				step := if k in ['\t', 'l', '\x1b[C'] { 1 } else { tabs.len - 1 }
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
						linked := if next == 1 { adv_of_commit([advs[ai]], entry) } else { adv_of([advs[ai]], entry[0]) }
						if linked == 0 {
							sel[next] = c
							break
						}
					}
				}
				if next == tui_unstaged && api.repo != '' {
					drafts = api.review_rows() or { status = err.msg(); drafts }
					loaded[next], changed[next] = true, true
					drafts_checked = time.now()
				}
				view = next
				if split { preview = TuiPreview{} }
				if next == tui_agents {
					agents_checked = time.now().add(-time.second)
				}
			}
			'f', 'F' {
				step := if k == 'f' { 1 } else { filters.len - 1 }
				state_filters[view] = (state_filters[view] + step) % filters.len
				sel[view], top[view] = 0, 0
				if view in [2, 3] && api.repo != '' && label_known { sources.request(api, label, state_filters, false) }
			}
			'/' {
				screen.width = 0
				if query := tui_input('Text filter: Enter applies; empty clears; Esc cancels. Current: ${queries[view]}',
					'Filter text: ', '', false) {
					if view == tui_unstaged { draft_source = '' }
					queries[view] = query.trim_space()
					sel[view], top[view] = 0, 0
				}
			}
			',' {
				screen.width = 0
				if !loaded[1] { grep = commit_grep() }
				if !label_known {
					label, label_known = project_setting('label'), true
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
			'A' {
				// cycle the agent; a custom GSADV_AI is replaced by the presets
				cur := agents.index(setting('AI') or { agents[0] })
				os.setenv('GSADV_AI', agents[(cur + 1) % agents.len], true)
				status = 'agent: ${os.getenv('GSADV_AI')}'
			}
			'\x12' {
				agents_checked = time.now().add(-time.second)
				loader.request(api, .reports, false)
				loader.request(api, .follow_ups, true)
				if api.repo != '' {
					drafts = api.review_rows() or { status = err.msg(); drafts }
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
					api.clear_mark(mark_target) or { status = 'error: ${err}'; continue }
					status = 'Removed local invalid tag from ${mark_name}'
				}
				marks = api.marks() or { status = 'error: ${err}'; continue }
				marks_stamp = api.marks_stamp()
				changed = []bool{len: tui_tab_order.len, init: true}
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
			'v', 'e', 'r', 'b', 'n', 'N', 's', 'C', 'M', 'Q', 'D', 'R', 'S', 'B', '?' {
				if view == tui_follow_ups && k != '?' { continue }
				if api.repo == '' && k != '?' && !(view == 1 && k in ['v', 'r']) {
					status = 'Repository unavailable. Wait for loading or press Ctrl+R to retry.'
					continue
				}
				if k in ['M', 'R'] && (view !in [2, 3] || input == '') { status = 'select an issue or PR/MR'; continue }
				if k in ['Q', 'D'] && (view != 3 || input == '') { status = 'select a PR/MR'; continue }
				if k in ['S', 'B'] && (view != 2 || input == '') { status = 'select an issue'; continue }
				if id == '' && (k in ['e', 's', 'C'] || (k in ['v', 'b', 'r'] && input == '')) {
					status = 'no advisory selected; press N for a manual draft or n for AI'
					continue
				}
				screen.width = 0
				if k == '?' {
					tui_dialog(api.help_text() + '\n\nagent: ${setting('AI') or { agents[0] }}')
					continue
				}
				if k == 'n' {
					draft := if view == 1 && input != '' {
						commit_advisory(input)
					} else if report.len > 0 && os.is_file(advisory_path(report[0])) {
						advisory_path(report[0])
					} else {
						''
					}
					from := if input == '' { 'a commit, issue or PR/MR' } else { input }
					choice := tui_dialog('New advisory\n\na generate a new AI advisory from ${from}\nm manual draft from the template\n' +
						if draft == '' { '' } else { 'i import ${draft}\n' } + '\nChoose a key; Enter/Esc cancels.')
					if choice == 'm' {
						k = 'N'
					} else if choice == 'i' && draft != '' {
						k = 'import'
						show_input = draft
					} else if choice != 'a' {
						continue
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
				cooked()
				mut viewed := k == 'v' && view == 2 && selected >= 0 && show_input != ''
				outcome := run_tui_action(k, api, id, if k in ['e', 's', 'C'] { '' } else { show_input }) or {
					viewed = false
					if err.code() in [130, shown_failure] {
						status = err.msg()
					} else {
						println('error: ${err}')
						action_input('Press Enter to return (Ctrl+C/Esc also returns): ') or {}
					}
					WorkflowResult.cancelled
				}
				job_started = outcome == .detached
				raw()
				if viewed {
					api.mark_seen(active_entries[selected]) or { status = 'seen state: ${err}' }
					changed[2], changed[3] = true, true
				}
				if api.repo != '' { loader.request(api, .advisories, true) }
				loader.request(api, .git_status, true)
				if k == 'M' && view == 3 && outcome == .finished { loader.request(api, .commits, true) }
			}
			'c', 'd', 'p', 'x' {
				if id == '' {
					status = 'no advisory selected'
					continue
				}
				action_key := k
				if !actions.any(it.starts_with(action_key + ' ')) {
					status = if action_key == 'c' && advs[ai][2] == 'requested*' {
						'CVE request already recorded locally. Ctrl+R reload, s status'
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
