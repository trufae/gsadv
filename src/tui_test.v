module main

import gsadv { AgentIsolation, AgentRun, Repository }
import encoding.utf8
import os
import term

fn test_close_only_open_tracker_items_even_with_a_linked_advisory() {
	api := Repository{repo: 'owner/repo'}
	for view in [2, 3] {
		for state in ['open', 'opened', 'closed', 'merged'] {
			kind := if view == 2 { 'issue' } else { 'PR' }
			context := TuiActionContext{view: view, input: 'url', id: 'GHSA-test',
				selected: ['url', '42', kind, state, 'Example'], lifecycle: ['x close']}
			actions := tui_actions(api, context)
			assert actions.any(it.key == 'X') == (state in ['open', 'opened'])
			assert actions.any(it.key == 'x' && it.label == 'close (GHSA-test)')
			assert actions.any(it.key == 'e' && it.label == 'edit GHSA-test')
			assert actions.any(it.key == 'E' && it.label.starts_with('edit description'))
			assert actions.any(it.key == 'M') == (view == 3)
			mergeable := view == 3 && state in ['open', 'opened']
			assert actions.any(it.key == 'S') == mergeable
			assert actions.any(it.key == 'B' && it.group == 'Merge') == mergeable
			gitlab := tui_actions(Repository{...api, provider: 'gitlab'}, context)
			assert gitlab.any(it.key == 'S') == mergeable
			assert !gitlab.any(it.group == 'Merge' && it.key == 'B')
			assert actions.any(it.key == 'D')
		}
	}
}

fn test_run_tabs_match_forge_identity_or_exact_checkout_before_revealing_runs() {
	rows := agent_tui_rows([
		AgentRun{id: 'remote', project: 'gitlab:code.example/Org/Repo', state: 'failed'},
		AgentRun{id: 'local', project: '/work/Repo', state: 'lost'},
		AgentRun{id: 'other', project: 'gitlab:other.example/org/repo', state: 'failed'},
		AgentRun{id: 'github', project: 'github:code.example/org/repo', state: 'failed'},
		AgentRun{id: 'path', project: '/work/repo', state: 'interrupted'},
		AgentRun{id: 'unknown', state: 'failed'},
	])
	for view in tui_run_tabs {
		mut list := TuiList{}
		list.rebuild(rows, [], TuiLinks{}, view)
		list.filter(rows, '', 'all', '', 'gitlab:code.example/org/repo\n/work/Repo', 'other')
		assert list.visible == [0, 1]
		list.filter(rows, '', 'all', '', 'github:github.com/\n/work/Repo')
		assert list.visible == [1]
		list.filter(rows, '', 'all', '', 'gitlab:code.example/org/repo\n')
		assert list.visible == [0]
	}
}

fn test_failed_tab_only_has_unfinished_runs_and_respects_search() {
	rows := ['completed', 'failed', 'running', 'interrupted', 'lost'].map([it, it])
	mut list := TuiList{}
	list.rebuild(rows, [], TuiLinks{}, tui_failed)
	list.filter(rows, '', 'all')
	assert list.visible == [1, 3, 4]
	list.filter(rows, 'inter', 'all')
	assert list.visible == [3]
	list.filter(rows, '', 'lost')
	assert list.visible == [4]
	entry := ['example', 'failed', 'pr-merge', '', '', '', '', '', '', '', '', '/missing/recovery', '']
	actions := tui_actions(Repository{}, TuiActionContext{view: tui_failed, selected: entry})
	assert !actions.any(it.key in ['r', 'T', 'C'])
	assert actions.any(it.key == 'v')
}

fn test_numbered_choices_show_only_single_key_shortcuts() {
	mut choices := []TuiAction{}
	for i in 0 .. 12 { choices << TuiAction{key: choice_key(i), label: 'item'} }
	assert choices[..10].map(it.key).join('') == '1234567890'
	assert choices[9].hint() == '0 item'
	assert choices[9].accepts('0')
	assert choices[10].hint() == '  item'
	assert !choices[10].accepts('1')
	assert choices.map(it.key).index(choices[11].key) == 11
}

fn test_tab_actions_have_unique_keys_and_match_help() {
	for provider in ['github', 'gitlab'] {
		api := Repository{repo: 'org/project', provider: provider}
		for view in tui_tab_order {
			has_advisory := view in [0, 1, 2, 3]
			row := ['example', '42', 'issue', 'open', 'example', '', '', '', '', '', '', '', '', '']
			context := TuiActionContext{
				view: view
				selected: row
				input: if view in [1, 2, 3] { row[0] } else { '' }
				id: if has_advisory { 'GHSA-test' } else { '' }
				lifecycle: ['p publish', 'x close', 'c request CVE']
				state_count: tui_states(api, view).len
				mark: gsadv.Mark{kind: 'invalid'}
			}
			actions := tui_actions(api, context)
			help_text := tui_action_help(actions, view, true)
			for action in actions {
				assert actions.filter(it.accepts(action.key)).len == 1, action.hint()
				assert action.key.len == 1 && action.key !in ['q', 'a', 'j', 'k', 'J', 'K', 'g', 'G', 'h', 'l', 'H', 'L']
				assert help_text.contains(action.hint())
			}
			assert actions.any(it.accepts('>')) == (context.state_count > 1)
			assert actions.any(it.accepts('<')) == (context.state_count > 1)
			assert actions.any(it.accepts('f')) == (view in [2, 4, tui_follow_ups])
			assert actions.any(it.accepts('F')) == (view == 4)
			assert normalize_action_key(actions, 'Q') == if view == 4 { 'F' } else { 'Q' }
			assert normalize_action_key(actions, '\x12') == '.'
			if view == 4 { assert normalize_action_key(actions, '\x06') == 'f' }
			assert help_text.contains('a then p publish') == has_advisory
			assert !help_text.contains('a then p post comment')
		}
	}
}

fn test_report_fix_checkout_diff_actions_match_agents_and_source() {
	api := Repository{}
	for kind in ['fix', 'quickfix'] {
		for isolation in ['', 'pmai-box'] {
			run := AgentRun{id: 'run', kind: kind, isolation: AgentIsolation{kind: isolation}}
			row := ['run', 'running', kind, '/report/REPORT.md', 'project', '', '', '/checkout', '', '', '', '', isolation, '']
			for context in [TuiActionContext{view: tui_agents, selected: row},
				TuiActionContext{view: 4, selected: ['/report/REPORT.md'], linked_run: run, state_count: 2}] {
				actions := tui_actions(api, context)
				assert actions.any(it.key == 'z') == (isolation == '')
				assert actions.any(it.key == '/')
				assert actions.any(it.key == '=') == (context.state_count > 1)
				assert actions.any(it.key == '.' && it.hint() == '. reload')
			}
		}
	}
}

fn test_markdown_table_cells_align_and_sections_can_be_visited() {
	text := '# First\n\n| Name | State |\n|---|---|\n| 界 | ready |\n| x | done |\n\n# Next\n\n```diff\n@@ -1 +1 @@\n-old\n+new\n```'
	styled := term.strip_ansi(color_markdown(text))
	assert styled.contains('| 界   | ready |')
	assert styled.contains('| x    | done  |')
	assert styled.contains('@@ -1 +1 @@\n-old\n+new')
	mut doc := DocumentView{}
	doc.set_text(text, .markdown, false)
	doc.frame(80, 8, false)
	doc.handle(']')
	assert term.strip_ansi(doc.lines[doc.rows[doc.top].line]) == '# Next'
	doc.handle('[')
	assert term.strip_ansi(doc.lines[doc.rows[doc.top].line]) == '# First'
}

fn test_markdown_hides_html_comments() {
	text := ['<!-- start -->', '# Ti<!-- inline -->tle', '<!--\nmultiline\n-->',
		'A<!-- inline\nmultiline -->B <br> C', '> <!-- quote -->', '- <!-- list -->\n- item',
		'<!--> <!-- second -->Tail'].join('\n\n')
	assert term.strip_ansi(color_markdown(text)) == '# Title\n\nAB <br> C\n\n- item\n\nTail'
	assert color_markdown('<!-- comment only -->') == ''

	literal := ['`<!-- inline code -->`', '```html\n<!-- fenced code -->\n```',
		'    <!-- indented code -->', '<div>HTML</div>'].join('\n\n')
	assert term.strip_ansi(color_markdown(literal)) == literal
}

fn test_markdown_wraps_words_and_splits_only_overlong_words() {
	mut doc := DocumentView{}
	for vf in [ViewFormat.markdown, .advisory] {
		doc.set_text('one two   three four\n\nhi abcdefghij k', vf, false)
		doc.frame(8, 8, false) // Seven usable cells.
		assert doc.rows.map(term.strip_ansi(it.text)) == ['one two', 'three', 'four', '',
			'hi', 'abcdefg', 'hij k']
		assert doc.rows.map(it.offset) == [0, 10, 16, 0, 0, 3, 10]
	}
	for vf in [ViewFormat.plain, .diff] {
		doc.set_text('three four', vf, false)
		doc.frame(8, 4, false)
		assert doc.rows.map(it.text) == ['three f', 'our']
	}
}

fn test_markdown_wrap_keeps_styled_graphemes_and_scroll_position() {
	mut doc := DocumentView{
		format: .markdown
		lines: [color_markdown('see **two 界e\u0301👩🏽‍💻abc** end')]
	}
	doc.frame(7, 2, true)
	assert doc.rows.map(term.strip_ansi(it.text)) == ['see', 'two', '界e\u0301👩🏽‍💻a', 'bc end']
	assert doc.rows[2].text.starts_with('\x1b[0;1m')
	assert doc.rows[3].text == '\x1b[0;1mbc\x1b[0m end'
	assert doc.rows.map(it.offset) == [0, 4, 8, 12]
	doc.handle('j')
	doc.handle('j')
	doc.frame(10, 2, true)
	assert term.strip_ansi(doc.rows[doc.top].text) == '界e\u0301👩🏽‍💻abc'
	doc.frame(7, 2, true)
	assert doc.top == 2
}

fn test_markdown_wrap_handles_whitespace_at_narrow_widths() {
	assert wrap_document(['a\t  b\u2003c 界x'], 1, true).map(it.text) == ['a', 'b', 'c', '?', 'x']
	assert wrap_document(['a b\u00a0c'], 4, true).map(it.text) == ['a', 'b\u00a0c']
	assert wrap_document(['  a  b'], 6, true).map(it.text) == ['  a  b']
}

fn test_clip_terminal_cells_and_styles() {
	assert clip_line('ab界cd', 4) == 'ab界'
	assert clip_line('ab界cd', 3) == 'ab'
	assert clip_line('🟠 fix', 2) == '🟠'
	assert clip_line('🟠 fix', 1) == ''
	assert clip_line('✅x', 2) == '✅'
	assert clip_line('e\u0301x', 1) == 'e\u0301'
	assert clip_line('👩🏽‍💻x', 2) == '👩🏽‍💻'
	assert clip_line('🇯🇵x', 2) == '🇯🇵'
	assert clip_line('❤️x', 2) == '❤️'
	assert clip_line('text', 0) == ''
	assert clip_line('text', -1) == ''
	assert clip_line('\x1b[31m界xx\x1b[0m', 3) == '\x1b[31m界x\x1b[0m'
	assert clip_line('one\n\t\rtwo\x1b[2J\x1b[H!', 40) == 'one   two!'
	assert clip_line('a\x1b]0;title\x07b\x1b]8;;url\x1b\\c', 20) == 'abc'
	assert clip_line('a\x1b[', 20) == 'a'
}

fn test_rows_fit_every_width() {
	title := 'Fix 界 e\u0301 👩🏽‍💻 🟠 '.repeat(20)
	a := ['GHSA-abcd-efgh-ijkl', 'published', 'CVE-2026-123456789', 'critical', title, 'abcdef0123', '', '',
		'1.2.3; 界 e\u0301 👩🏽‍💻 🟠', 'parser: < 1.2.3', 'mixed', '1.2.3 (released); unknown']
	for w in 1 .. 201 {
		for line in [row(a, w), commit_row(['abcdef0123456789', '2026-11-09', title], a, w),
			commit_tag_row('v1.0-界, v2.0 ' + title, w),
			issue_row(['url', '123456789', 'issue', 'closed', title], []string{}, w, 0, false),
			issue_row(['url', '7', 'PR', 'open', title, '12345'], []string{}, w, 0, false),
			issue_row(['url', '7', 'PR', 'open', title, '12345'], a, w, 42, false, TuiRowBadges{review: '✅'}),
			issue_row(['url', '7', 'PR', 'open', title, '3'], a, w, -1, false),
			row(['error:', title], w), commit_row(['error:', title], a, w),
			issue_row(['error:', title], []string{}, w, 0, false)] {
			plain := term.strip_ansi(line)
			assert utf8.validate_str(plain)
			mut width := 0
			for g in plain.graphemes() { width += cell_width(g) }
			assert width <= line_width(w), '${w}: ${plain}'
			assert !plain.contains('\n')
		}
	}
	assert row(a, 30).starts_with('Fix')
	assert commit_row(['short', 'date', title], a, 80).contains('short')
	entry := ['url', '7', 'PR', 'open', 'Fix', '3']
	assert issue_row(entry, []string{}, 100, 0, false).starts_with('#7       open    ' + ' '.repeat(tracker_messages_width() - 1) + '3 ')
	assert issue_row(entry, []string{}, 60, 0, false) == '#7 open 3 Fix'
	assert term.strip_ansi(issue_row(entry, []string{}, 100, 2, false)).starts_with('#7       open    ' + ' '.repeat(tracker_messages_width() - 3) + '3 ❷ ')
	assert term.strip_ansi(issue_row(entry, []string{}, 60, -1, false)) == '#7 open 3 ● Fix'
	assert issue_row(entry, []string{}, 999, 0, true).starts_with('#7       PR    open           3 ')
}

fn test_commit_author_column() {
	entry := ['abcdef0123456789', '2026-11-09', 'Fix parser', '', '', '李 Ming']
	advisory := ['GHSA-abcd-efgh-ijkl', 'draft', '-', 'high', 'Parser']
	for width in [80, 95, 96, 140] {
		header := marked_row(commit_columns(width), '', width)
		line := term.strip_ansi(marked_row(commit_row(entry, advisory, width), '', width))
		for label, value in {'AUTHOR': entry[5], 'ADVISORY': advisory[0], 'SUBJECT': entry[2]} {
			assert header.contains(label) && line.contains(value)
			assert tui_text_width(line.all_before(value)) == tui_text_width(header.all_before(label))
		}
	}
	assert !commit_columns(79).contains('AUTHOR')
	assert !commit_row(entry, advisory, 79).contains(entry[5])
	assert !commit_row(entry, advisory, 999, show_author: false).contains(entry[5])
	long := ['abcdef0123456789', '2026-11-09', 'Fix parser', '', '', '界'.repeat(12) + ' Smith']
	assert commit_row(long, advisory, 80).contains('…')
	mut list := TuiList{}
	list.rebuild([entry, long], [], TuiLinks{}, 1)
	list.filter([entry, long], 'smith', 'all')
	assert list.visible == [1]
}

fn test_tracker_metadata_in_responsive_rows() {
	entry := ['https://example.com/pull/42', '42', 'MR', 'opened', 'Fix parser', '3', '2026-12-05T12:30:46Z', 'parser-dev']
	for width in [tracker_details_width(), 100, 110, 140] {
		columns := tracker_columns(width)
		formatted := term.strip_ansi(issue_row(entry, []string{}, width, 0, false))
		assert !columns.contains('TYPE')
		assert columns.contains('MSGS')
		assert (formatted.index('2026-12-05') or { -1 }) == tui_text_width(columns.all_before('UPDATED'))
		assert (formatted.index('@parser-dev') or { -1 }) == tui_text_width(columns.all_before('AUTHOR'))
		assert (formatted.index('Fix parser') or { -1 }) == tui_text_width(columns.all_before('TITLE'))
	}
	assert tracker_columns(60) == 'NUMBER STATE MSGS TITLE'
	assert tracker_columns(35) == 'NUMBER MSGS TITLE'
	assert issue_row(entry, []string{}, 60, 0, false) == '#42 opened 3 Fix parser'
	date, author := tracker_row_details(entry[..7])
	assert date == '2026-12-05' && author == '-'
}

fn test_tracker_badges_share_the_messages_cell() {
	entry := ['url', '7', 'PR', 'open', 'Fix parser', '3', '2026-12-05', 'parser-dev']
	badges := TuiRowBadges{task: '[run]', review: '✅'}
	wide := term.strip_ansi(issue_row(entry, [], 100, 2, false, badges))
	assert wide.contains('3 ❷ ✅ [run] 2026-12-05')
	assert wide.ends_with('Fix parser')
	// Substitute ASCII cells so the assertions do not depend on the formatter's width calculation.
	visible := wide.replace_each(['❷', 'x', '✅', 'xx'])
	columns := tracker_columns(100)
	assert visible.all_before('2026-12-05').len == columns.all_before('UPDATED').len
	assert visible.all_before('@parser-dev').len == columns.all_before('AUTHOR').len
	assert term.strip_ansi(issue_row(entry, [], 60, 2, false, badges)) == '#7 open 3 ❷ ✅ [run] Fix parser'
	assert term.strip_ansi(issue_row(entry, [], 35, 2, false, badges)) == '#7 3 ❷ ✅ [run] Fix parser'
}

fn test_unread_counts_changes_since_last_view() {
	old := os.getenv('XDG_CACHE_HOME')
	dir := os.join_path(os.temp_dir(), 'gsadv-seen-${os.getpid()}')
	os.setenv('XDG_CACHE_HOME', dir, true)
	defer {
		if old == '' { os.unsetenv('XDG_CACHE_HOME') } else { os.setenv('XDG_CACHE_HOME', old, true) }
		os.rmdir_all(dir) or {}
	}
	api := Repository{provider: 'gitlab', repo: 'group/repo', host: 'gitlab.com'}
	row := ['https://gitlab.com/group/repo/-/issues/1', '1', 'issue', 'opened', 'Bug', '2', '2026-12-01T10:00:00.000Z']
	assert gsadv.unread(tracker_entry(row), api.seen()) == 0
	api.mark_seen(tracker_entry(row))!
	assert gsadv.unread(tracker_entry(row), api.seen()) == 0
	mut newer := row.clone()
	newer[6] = '2026-12-02T10:00:00.000Z'
	assert gsadv.unread(tracker_entry(newer), api.seen()) == -1
	newer[5] = '5'
	assert gsadv.unread(tracker_entry(newer), api.seen()) == 3
	assert gsadv.unread(tracker_entry(row[..6]), api.seen()) == 0
	assert unread_badge(3) == '❸' && unread_badge(10) == '❿' && unread_badge(11) == '❿+'
	assert Repository{repo: 'group/repo'}.seen().len == 0
}

fn test_small_layouts_and_scroll_limits() {
	for h in 1 .. 60 {
		for dimensions in [[2, 3], [3, 3], [3, 4], [1, 1]] {
			headers, footers := dimensions[0], dimensions[1]
			layout := tui_layout(h, headers, footers)
			assert layout.page >= 1
			assert layout.head + layout.page + layout.foot == h
			frame := list_frame(layout, []string{len: headers, init: 'header'}, ['selected'],
				[]string{len: footers, init: 'footer'})
			assert frame.len == h
			assert frame[layout.head] == 'selected'
			for count in [0, 1, 4, 100] {
				for sel in 0 .. int_max(1, count) {
					for old in [-20, 0, 50, 1000] {
						top := list_top(old, sel, count, layout.page)
						assert top >= 0 && top <= int_max(0, count - layout.page)
						assert top <= sel && sel < top + layout.page
					}
				}
			}
		}
	}
	assert list_top(99, 99, 100, 10) == 90
	assert list_top(90, 0, 100, 10) == 0
	assert list_top(90, 99, 100, 200) == 0
}

fn test_render_updates_only_changed_rows_without_scrolling() {
	mut screen := TuiScreen{}
	first := screen.render(['one', 'two'], 10, 3)
	assert !first.contains('\n') && !first.contains('\r') && !first.contains('\x1b[2J')
	assert screen.render(['one', 'two'], 10, 3) == ''
	changed := screen.render(['one', 'short'], 10, 3)
	assert changed.contains('\x1b[2;1H') && changed.contains('short\x1b[0m\x1b[K')
	assert !changed.contains('\x1b[1;1H') && !changed.contains('\x1b[3;1H')
	shrunk := screen.render(['界', 'hidden'], 1, 1)
	assert screen.lines == ['']
	assert shrunk.contains('\x1b[1;1H') && !shrunk.contains('\x1b[2;1H')
	assert shrunk.starts_with('\x1b[?7l') && shrunk.ends_with('\x1b[?7h')
	screen.width = 0
	assert screen.render([''], 1, 1) != ''
}

fn test_wrapped_dialogs() {
	assert wrap_text('abcd\n界x\n', 2) == ['ab', 'cd', '界', 'x', '']
	assert wrap_text('界x', 1) == ['?', 'x']
}

fn test_line_input_deletes_previous_word() {
	line := 'first café\u2003  last'
	mut input := LineInput{text: line, cursor: line.len}
	input.handle('\x01') // Ctrl+A
	input.handle('\x17') // Ctrl+W
	assert input.text == line
	input.handle('\x1bOF') // End
	input.handle('\x17')
	assert input.text == 'first café\u2003  '
	input.handle('\x17')
	assert input.text == 'first '
	input.handle('\x17')
	assert input.text == '' && input.cursor == 0

	input = LineInput{text: 'first discard tail', cursor: 'first discard'.len}
	input.handle('\x17')
	assert input.text == 'first  tail' && input.cursor == 'first '.len
}

fn test_line_input_moves_and_edits_by_grapheme() {
	line := 'a👩🏽‍💻x'
	mut input := LineInput{text: line, cursor: line.len}
	input.handle('\x1b[D')
	input.handle('\x7f')
	assert input.text == 'ax' && input.cursor == 1
	input.handle('e')
	input.handle('\u0301')
	assert input.text == 'ae\u0301x' && input.cursor == 'ae\u0301'.len
	input.handle('\x02') // Ctrl+B
	input.handle('\x1b[3~') // Delete
	assert input.text == 'ax' && input.cursor == 1
	input.handle('\x06') // Ctrl+F
	assert input.cursor == input.text.len
	input.handle('\x1b[H') // Home
	input.handle('\x0b') // Ctrl+K
	assert input.text == ''

	input = LineInput{text: '\u0301界'}
	input.handle('e')
	assert input.text == 'e\u0301界' && input.cursor == 'e\u0301'.len
	input.handle('\x15') // Ctrl+U
	assert input.text == '' && input.cursor == 0
}

fn test_line_input_preserves_ascii_limit_and_prompt_actions() {
	login := 'a'.repeat(80)
	mut input := new_line_input(login, true)
	input.handle('b')
	assert input.text == login
	input.handle('\x08')
	input.handle('界')
	input.handle('\t')
	assert input.text == login[..79]
	assert input.handle('\n') == .accept
	for k in ['\x1b', '\x03', '\x04'] {
		assert input.handle(k) == .cancel
	}
	assert input.text == login[..79]
}

fn test_line_input_edits_invalid_utf8_in_prefilled_values() {
	mut input := new_line_input('a\xff', false)
	input.handle('\x7f')
	assert input.text == 'a' && input.cursor == 1
}

fn test_line_input_renders_visible_cursor_in_terminal_cells() {
	mut input := LineInput{text: 'abcdefghijkl', cursor: 12}
	line, column := input.render('Username: ', 8)
	assert line == 'Userijkl' && column == 9
	input = LineInput{text: 'abc界', cursor: 'abc界'.len}
	narrow, narrow_column := input.render('Filter: ', 1)
	assert narrow == '' && narrow_column == 1
	wide, wide_column := input.render('Filter: ', 4)
	assert wide == 'Fi界' && wide_column == 5
	input = LineInput{text: 'ab界de', cursor: 'ab界'.len}
	scrolled, scrolled_column := input.render(':', 4)
	assert scrolled == ':界d' && scrolled_column == 4
	input.handle('\x1b[H')
	start, start_column := input.render(':', 4)
	assert start == ':ab' && start_column == 2
}

fn test_list_cache_refreshes_links_filters_and_row_width() {
	entries := [['abcdef1234567890', '2026-11-09', 'Fix bounds check 界', '/draft/ADVISORY.md', 'ANT-2026-ABCDEFGH'],
		['1234567890abcdef', '2026-11-08', 'Other fix']]
	advs := [['GHSA-one', 'draft', '-', 'high', 'Bounds check', 'ANT-2026-ABCDEFGH', '']]
	mut list := TuiList{}
	list.rebuild(entries, [], TuiLinks{}, 1)
	list.filter(entries, 'GHSA-ONE', 'all')
	assert list.visible == []int{}
	assert !list.line(0, entries, [], 1, 120, false).contains('GHSA-one')
	// Advisories can arrive after commits; both search and formatted links update.
	list.rebuild(entries, advs, advisory_links(advs), 1)
	list.filter(entries, 'GHSA-ONE', 'all')
	assert list.visible == [0]
	assert list.line(0, entries, advs, 1, 120, false).contains('📝 GHSA-one')
	assert list.line(0, entries, advs, 1, 30, false) == '   Fix bounds check 界'
	assert term.strip_ansi(list.line(0, entries, advs, 1, 30, true)) == '   Fix bounds check 界'
	list.filter(entries, '', 'all')
	assert list.visible == [0, 1]
	// A refresh removing a link cannot retain its text filter or severity.
	list.rebuild(entries, [], TuiLinks{}, 1)
	list.filter(entries, 'ghsa-one', 'all')
	assert list.visible == []int{}
	assert !list.line(0, entries, [], 1, 120, false).contains('GHSA-one')
}

fn test_state_filters_follow_the_provider_and_view() {
	github := Repository{}
	gitlab := Repository{provider: 'gitlab', host: 'gitlab.com'}
	assert tui_states(github, 0) == github.states()
	assert tui_states(gitlab, 0) == gitlab.states()
	for api in [github, gitlab] {
		assert tui_states(api, 1) == ['all']
	}
	assert tui_states(github, 2) == ['open', 'closed', 'all']
	assert tui_states(github, 3) == ['open', 'closed', 'all']
	assert tui_states(gitlab, 2) == ['opened', 'closed', 'all']
	assert tui_states(gitlab, 3) == ['opened', 'closed', 'merged', 'all']
}

fn test_issue_state_filter_uses_state_column_and_combines_with_text() {
	for view in [2, 3] {
		entries := [['url/1', '1', 'issue', 'open', 'Parser bounds'],
			['url/2', '2', 'issue', 'closed', 'Reopen parser'],
			['url/3', '3', 'PR', 'open', 'Other fix'], ['error:', 'unavailable']]
		mut list := TuiList{}
		list.rebuild(entries, [], TuiLinks{}, view)
		list.filter(entries, '', 'open')
		assert list.visible == [0, 2]
		list.filter(entries, 'PARSER', 'open')
		assert list.visible == [0]
		list.filter(entries, 'parser', 'closed')
		assert list.visible == [1]
		list.filter(entries, 'parser', 'all')
		assert list.visible == [0, 1]
		list.filter(entries, '', 'all')
		assert list.visible == [0, 1, 2, 3]
	}
}

fn test_gitlab_merge_request_state_filter_refreshes_with_new_rows() {
	mut entries := [['url/1', '1', 'MR', 'opened', 'Fix parser'],
		['url/2', '2', 'MR', 'merged', 'Fix parser'],
		['url/3', '3', 'MR', 'closed', 'Fix parser']]
	mut list := TuiList{}
	list.rebuild(entries, [], TuiLinks{}, 3)
	list.filter(entries, '', 'opened')
	assert list.visible == [0]
	list.filter(entries, '', 'merged')
	assert list.visible == [1]
	entries << ['url/4', '4', 'MR', 'merged', 'Another fix']
	list.rebuild(entries, [], TuiLinks{}, 3)
	list.filter(entries, '', 'merged')
	assert list.visible == [1, 3]
	// Advisory state filtering still uses the advisory's second column.
	advs := [['GHSA-one', 'draft', '-', 'high', 'Parser'],
		['GHSA-two', 'closed', '-', 'high', 'Other fix']]
	list.rebuild(advs, advs, advisory_links(advs), 0)
	list.filter(advs, '', 'draft')
	assert list.visible == [0]
}

fn test_selection_movement_only_paints_two_rows() {
	mut screen := TuiScreen{}
	mut lines := []string{len: 30, init: 'Row ${index} 界 e\u0301'}
	lines[4] = term.inverse(lines[4])
	screen.render(lines, 100, 30)
	lines[4] = term.strip_ansi(lines[4])
	lines[5] = term.inverse(lines[5])
	paint := screen.render(lines, 100, 30)
	assert paint.count(';1H') == 2
	assert paint.contains('\x1b[5;1H') && paint.contains('\x1b[6;1H')
	assert screen.render(lines, 100, 30) == ''
	// Scrolling moves already clipped rows; dropped content must leave the cache.
	lines = lines[1..].clone()
	lines << 'new bottom row'
	assert screen.render(lines, 100, 30).count(';1H') == 30
	assert 'Row 0 界 e\u0301' !in screen.clipped
	assert screen.clipped.len == 30
	assert screen.render(lines, 8, 30) != ''
	assert screen.lines[29] == 'new bot'
}

fn test_resume_dir_unquotes_resume_hint() {
	dir := "/tmp/gsadv-x/it's here"
	assert resume_dir('invalid Claude event\nResume without AI: gsadv resume ${os.quoted_path(dir)}') == dir
	assert resume_dir('no hint') == ''
}

fn test_progress_filters_crash_links_and_receipts() {
	advs := [['A', 'draft', '-', 'high', 'A', 'abcdef1234'],
		advisory_record(gsadv.AdvisorySummary{
			id: 'B'
			state: 'published'
			cve: 'requested*'
			severity: 'low'
			summary: 'B'
			updated_at: '2019-12-01T00:00:00Z'
			cve_requested_at: '2020-01-01T00:00:00Z'
		})]
	assert advs[1][12] == '2019-12-01T00:00:00Z'
	history := [['abcdef123456', '', 'Fix ##crash'], ['1234567890', '', 'Other ##crash'], ['deadbeef01', '', 'Other']]
	mut links := advisory_links(advs)
	links.index_commits(history)
	for view, entries in [advs, history] {
		mut list := TuiList{}
		list.rebuild(entries, advs, links, view)
		list.prepare_work(entries, advs, links)
		list.filter(entries, '', 'all')
		assert list.visible.len == entries.len
		mut panel := TuiProgress{view: view, active: true, crash: true}
		panel.update(entries, list)
		assert panel.sel == 0
		assert panel.rows[0] == ProgressRow{'link:yes', view + 1, 1}
		if view == 1 { panel.handle('j') or {} }
		query := panel.handle('\r')?
		list.filter(entries, query, 'all')
		assert list.visible == [view]
		list.filter(entries, 'cve:followup', 'all')
		assert list.visible == if view == 0 { [1] } else { []int{} }
	}
}
