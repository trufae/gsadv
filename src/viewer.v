module main

import gsadv
import encoding.utf8
import os
import rand
import term

enum ViewFormat {
	markdown
	advisory
	plain
	diff
}

enum DocumentAction {
	stay
	close
	edit
}

fn view_text(text string, vf ViewFormat) ! {
	if pager := os.getenv_opt('PAGER') {
		if pager.trim_space() != '' {
			dir := gsadv.create_temp_dir('gsadv-view-')!
			defer { os.rmdir_all(dir) or {} }
			path := os.join_path(dir, 'view.md')
			os.write_file(path, text)!
			sh('${pager} "\$1"', path)
			return
		}
	}
	if os.is_atty(0) <= 0 || os.is_atty(1) <= 0 || os.getenv('TERM') == 'dumb' {
		print(text)
		return
	}
	state := os.exec(['stty', '-g'])
	if state.exit_code != 0 || os.system_args(['stty', '-icanon', '-echo', '-isig', 'min', '0',
		'time', '1']) != 0 {
		return error('could not open the document viewer terminal')
	}
	enter_tui_screen()
	defer {
		leave_tui_screen()
		os.flush()
		os.system_args(['stty', state.output.trim_space()])
	}
	mut doc := DocumentView{}
	doc.set_text(text, vf, true)
	mut screen := TuiScreen{}
	for {
		w, h := terminal_size()
		screen.draw(doc.frame(w, h, false), w, h)
		doc.cursor(w, h)
		match doc.handle(key(w, h)) {
			.close { return }
			.edit {
				doc.edit(state.output.trim_space())
				screen.width = 0
			}
			.stay {}
		}
	}
}

fn document_lines(text string, vf ViewFormat) []string {
	mut content := text.replace('\r\n', '\n').replace('\x1b', r'\x1b')
	use_color := term.can_show_color_on_stdout() && os.getenv('NO_COLOR') == ''
	if vf == .diff && use_color { return color_diff_lines(content.trim_right('\n').split('\n')) }
	if vf in [.markdown, .advisory] {
		// The editable advisory format uses --- directly after its metadata.
		if vf == .advisory && content.all_before('\n---\n').split_into_lines().any(it.starts_with('summary:')) {
			content = content.replace_once('\n---\n', '\n\n---\n')
		}
		content = color_markdown(content)
		if !use_color { content = term.strip_ansi(content) }
	}
	return content.trim_right('\n').split('\n')
}

fn color_diff_lines(lines []string) []string {
	mut styled := []string{cap: lines.len}
	mut in_hunk := false
	for line in lines {
		if line.starts_with('diff --git ') { in_hunk = false }
		if line.starts_with('@@ ') {
			in_hunk = true
			styled << term.format(line, '36', '0')
		} else if in_hunk && line.starts_with('+') {
			styled << term.format(line, '32', '0')
		} else if in_hunk && line.starts_with('-') {
			styled << term.format(line, '31', '0')
		} else {
			styled << line
		}
	}
	return styled
}

struct DocumentRow {
	line   int
	offset int
	text   string
}

// Byte range of the last gap in the styled row and the position after it.
struct WordBreak {
	before int
	after  int
	offset int
	cells  int
	style  string
}

fn wrap_space(character string) bool {
	if character.len == 1 { return character[0].is_space() }
	return character !in ['\u00a0', '\u202f'] && character.runes().all(utf8.is_space(it))
}

// Wrap by terminal cells and track where each row starts in the unwrapped line.
// Rendered styles use SGR spans with a full reset after each span.
fn wrap_document(lines []string, width int, word_wrap bool) []DocumentRow {
	mut rows := []DocumentRow{cap: lines.len}
	for number, line in lines {
		mut part := ''
		mut style := ''
		mut gap := WordBreak{}
		mut word_end := 0
		mut start := 0
		mut offset := 0
		mut cells := 0
		mut i := 0
		for i < line.len {
			if line[i] == 0x1b {
				end := line.index_after('m', i) or { break }
				code := line[i..end + 1]
				style = if code == '\x1b[0m' { '' } else { code }
				part += code
				i = end + 1
				continue
			}
			end := line.index_after('\x1b', i) or { line.len }
			for character in line[i..end].graphemes() {
				char_width := cell_width(character)
				if word_wrap && wrap_space(character) {
					// Wait for the next word so spaces alone never start a new row.
					if cells + char_width <= width { part += character }
					cells += char_width
					offset++
					gap = WordBreak{word_end, part.len, offset, cells, style}
					continue
				}
				if cells + char_width > width && gap.cells > 0 {
					if gap.before > 0 {
						rows << DocumentRow{number, start, part[..gap.before]}
					}
					part = gap.style + part[gap.after..]
					start = gap.offset
					cells -= gap.cells
					gap = WordBreak{}
				}
				// A word wider than the whole row breaks only between graphemes.
				if cells + char_width > width && cells > 0 {
					rows << DocumentRow{number, start, part}
					part, start, cells = style, offset, 0
				}
				part += if char_width > width { '?' } else { character }
				word_end = part.len
				cells += int_min(char_width, width)
				offset++
			}
			i = end
		}
		rows << DocumentRow{number, start, part}
	}
	return rows
}

struct DocumentView {
mut:
	text     string
	format   ViewFormat
	lines    []string
	rows     []DocumentRow
	width    int
	page     int
	anchor   DocumentRow
	top      int
	can_save bool
	entering bool
	cmd      LineInput
	status   string
}

fn (mut doc DocumentView) set_text(text string, vf ViewFormat, can_save bool) {
	doc.text = text
	doc.format = vf
	doc.lines = document_lines(text, vf)
	doc.width = 0
	doc.anchor = DocumentRow{}
	doc.top = 0
	doc.can_save = can_save
}

fn (mut doc DocumentView) frame(w int, h int, split bool) []string {
	width := int_max(1, line_width(w))
	if width != doc.width {
		doc.rows = wrap_document(doc.lines, width, doc.format in [.markdown, .advisory])
		doc.width = width
		for i, row in doc.rows {
			if row.line > doc.anchor.line || (row.line == doc.anchor.line && row.offset > doc.anchor.offset) {
				break
			}
			doc.top = i
		}
	}
	doc.page = if h > 1 || doc.entering { h - 1 } else { 1 }
	mut frame := []string{len: h}
	for i in 0 .. int_min(doc.page, doc.rows.len - doc.top) {
		frame[i] = doc.rows[doc.top + i].text
	}
	if h > 1 || doc.entering {
		frame[h - 1] = if doc.entering {
			line, _ := doc.cmd.render(':', width)
			line
		} else if doc.status != '' {
			doc.status
		} else {
			pos := '${doc.rows[doc.top].line + 1}/${doc.lines.len}'
			mut hints := if split { ['a actions', 'j/k select'] } else { ['↑/↓/Enter scroll'] }
			if doc.can_save { hints << ':w <path> save' }
			hints << 'q close'
			if split { hints << 'Enter scroll' }
			if doc.can_save { hints << ':e edit' }
			if doc.format != .plain { hints << '[/] sections' }
			if split { hints << ['/ filter', 'Tab/Shift-Tab switch tabs'] }
			term.dim(pos) + '  ' + key_hints(hints, width - pos.len - 2)
		}
	}
	return frame
}

fn (doc DocumentView) cursor(w int, h int) {
	if doc.entering {
		_, column := doc.cmd.render(':', doc.width)
		print('\x1b[${h};${int_min(w, column)}H')
		os.flush()
	}
}

fn (mut doc DocumentView) handle(k string) DocumentAction {
	if k == '' { return .stay }
	if doc.entering { return doc.command_key(k) }
	doc.status = ''
	previous := doc.top
	page := int_max(1, doc.page)
	last := int_max(0, doc.rows.len - page)
	match k {
		'q', '\x1b', '\x03', '\x04' { return .close }
		'j', '\x1b[B', '\n', '\r' { doc.top = int_max(doc.top, int_min(last, doc.top + 1)) }
		'k', '\x1b[A' { doc.top = int_max(0, doc.top - 1) }
		'J', 'l', ' ', '\x1b[6~', '\x1b[C' {
			doc.top = int_max(doc.top, int_min(last, doc.top + page))
		}
		'K', 'h', 'b', '\x1b[5~', '\x1b[D' { doc.top = int_max(0, doc.top - page) }
		'g', '\x1b[H', '\x1bOH', '\x1b[1~' { doc.top = 0 }
		'G', '\x1b[F', '\x1bOF', '\x1b[4~' { doc.top = last }
		'[', ']' { doc.jump_section(if k == ']' { 1 } else { -1 }) }
		':' {
			doc.cmd = LineInput{}
			doc.entering = true
			print('\x1b[?25h\x1b[?1000l\x1b[?1006l')
		}
		else {}
	}
	if doc.top != previous { doc.anchor = doc.rows[doc.top] }
	return .stay
}

fn (mut doc DocumentView) jump_section(step int) {
	if doc.rows.len == 0 || doc.format == .plain { return }
	start := doc.rows[doc.top].line
	for number := start + step; number >= 0 && number < doc.lines.len; number += step {
		line := term.strip_ansi(doc.lines[number])
		if !line.starts_with('diff --git ') && !line.starts_with('@@ ') &&
			!(line.starts_with('#') && line.trim_left('#').starts_with(' ')) { continue }
		for i, item in doc.rows {
			if item.line == number { doc.top = i; return }
		}
	}
}

fn (mut doc DocumentView) command_key(k string) DocumentAction {
	mut action := DocumentAction.stay
	match doc.cmd.handle(k) {
		.editing { return .stay }
		.cancel {}
		.accept {
			cmd := doc.cmd.text.trim_space()
			verb := cmd.fields()[0] or { '' }
			match verb {
				'q' { action = .close }
				'w' {
					path := cmd[verb.len..].trim_space()
					if path == '' {
						doc.status = 'Usage: :w <path>'
					} else if doc.can_save {
						doc.status = 'Saved ${path}'
						save_document(doc.text, path) or { doc.status = 'Save failed: ${err}' }
					} else {
						doc.status = 'No document to save'
					}
				}
				'e' {
					if cmd != 'e' {
						doc.status = 'Usage: :e'
					} else if doc.can_save {
						action = .edit
					} else {
						doc.status = 'No document to edit'
					}
				}
				'' {}
				else { doc.status = 'Use :e to edit, :w <path> to save or :q to close' }
			}
		}
	}
	doc.entering = false
	print('\x1b[?25l\x1b[?1000h\x1b[?1006h')
	return action
}

fn (mut doc DocumentView) edit(cooked_state string) {
	text := edit_document(doc.text, cooked_state) or {
		doc.status = 'Edit failed: ${err}'
		return
	}
	if text != doc.text {
		doc.text = text
		doc.lines = document_lines(text, doc.format)
		doc.width = 0
		doc.top = 0
		doc.status = 'Edited document'
	}
}

fn with_cooked_terminal(cooked_state string, run fn () !) ! {
	raw_state := os.exec(['stty', '-g'])
	if raw_state.exit_code != 0 { return error('could not read the viewer terminal settings') }
	previous := os.signal_opt(.int, wait_for_workflow)!
	defer { os.signal_opt(.int, previous) or {} }
	leave_tui_screen()
	os.flush()
	defer {
		os.system_args(['stty', raw_state.output.trim_space()])
		enter_tui_screen()
		os.flush()
	}
	if os.system_args(['stty', cooked_state]) != 0 {
		return error('could not restore the terminal')
	}
	run()!
}

fn view_review_diff(text string, cooked_state string) ! {
	with_cooked_terminal(cooked_state, fn [text] () ! {
		if os.getenv('PAGER').trim_space() != '' || !os.exists_in_system_path('less') {
			return view_text(text, .diff)
		}
		dir := gsadv.create_temp_dir('gsadv-view-')!
		defer { os.rmdir_all(dir) or {} }
		path := os.join_path(dir, 'review.diff')
		os.write_file(path, document_lines(text, .diff).join('\n') + '\n')!
		// Keep short diffs open until q even when LESS includes -F.
		code := os.system_args(['less', '-R', '-+F', '--', path])
		if code != 0 { return error('less exited with status ${code}') }
	})!
}

fn edit_document(text string, cooked_state string) !string {
	dir := gsadv.create_temp_dir('gsadv-view-')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'view.md')
	os.write_file(path, text)!
	with_cooked_terminal(cooked_state, fn [path] () ! {
		editor := os.getenv('EDITOR').trim_space()
		code := sh('${if editor == '' { 'vim' } else { editor }} "\$1"', path)
		if code != 0 { return error('editor exited with status ${code}') }
	})!
	return os.read_file(path)
}

fn save_document(text string, destination string) ! {
	path := os.expand_tilde_to_home(destination)
	// Stage on the destination filesystem so publishing the copy is atomic and exclusive.
	dir := os.join_path(os.dir(path), '.gsadv-view-${rand.ulid()}')
	os.mkdir(dir, mode: 0o700)!
	staged := os.join_path(dir, 'document')
	defer {
		os.rm(staged) or {}
		os.rmdir(dir) or {}
	}
	mut file := os.open_file(staged, 'wb', 0o600)!
	file.write_string(text) or {
		file.close()
		return err
	}
	file.close()
	if os.file_size(staged) != u64(text.len) {
		return error('could not write the complete document')
	}
	os.link(staged, path)!
}
