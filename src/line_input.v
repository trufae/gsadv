module main

import encoding.utf8
import term

enum LineInputAction {
	editing
	accept
	cancel
}

struct LineInput {
	ascii_only bool
mut:
	text   string
	cursor int // Byte offset at a grapheme boundary.
}

fn new_line_input(text string, ascii_only bool) LineInput {
	valid := if utf8.validate_str(text) { text } else { text.runes().string() }
	return LineInput{ascii_only: ascii_only, text: valid, cursor: valid.len}
}

fn (mut input LineInput) replace(start int, end int, value string) {
	input.text = input.text[..start] + value + input.text[end..]
	input.cursor = start + value.len
	if input.cursor == 0 || input.cursor == input.text.len { return }
	// An edit can join clusters across the insertion point.
	mut boundary := 0
	for g in input.text.graphemes() {
		boundary += g.len
		if boundary >= input.cursor {
			input.cursor = boundary
			break
		}
	}
}

fn (mut input LineInput) handle(k string) LineInputAction {
	match k {
		'\x1b', '\x03', '\x04' { return .cancel }
		'\n', '\r' { return .accept }
		'\x01', '\x1b[H', '\x1bOH', '\x1b[1~', '\x1b[7~' { input.cursor = 0 }
		'\x05', '\x1b[F', '\x1bOF', '\x1b[4~', '\x1b[8~' { input.cursor = input.text.len }
		'\x15' { input.replace(0, input.text.len, '') }
		'\x0b' { input.replace(input.cursor, input.text.len, '') }
		'\x02', '\x1b[D', '\x1bOD', '\x7f', '\x08' {
			left := input.text[..input.cursor].graphemes()
			previous := left[left.len - 1] or { '' }
			start := input.cursor - previous.len
			if k in ['\x7f', '\x08'] {
				input.replace(start, input.cursor, '')
			} else {
				input.cursor = start
			}
		}
		'\x06', '\x1b[C', '\x1bOC', '\x1b[3~' {
			next := input.text[input.cursor..].graphemes()[0] or { '' }
			end := input.cursor + next.len
			if k == '\x1b[3~' {
				input.replace(input.cursor, end, '')
			} else {
				input.cursor = end
			}
		}
		'\x17' {
			mut start := input.cursor
			mut seen_word := false
			for g in input.text[..start].graphemes().reverse() {
				space := g.runes().all(utf8.is_space(it))
				if space && seen_word { break }
				seen_word = !space
				start -= g.len
			}
			input.replace(start, input.cursor, '')
		}
		else {
			if k == '' || k[0] < 0x20 || !utf8.validate_str(k) || k.runes().any(line_control(it)) {
				return .editing
			}
			if !input.ascii_only || (k.len == 1 && k[0] < 0x7f && input.text.len < 80) {
				input.replace(input.cursor, input.cursor, k)
			}
		}
	}
	return .editing
}

fn line_control(r rune) bool {
	return r < 0x20 || (r >= 0x7f && r < 0xa0)
}

// Render a window around the cursor and return its one-based terminal column.
fn (input LineInput) render(prompt string, width int) (string, int) {
	mut parts := input.text.graphemes()
	mut widths := []int{cap: parts.len}
	mut total := 0
	mut offset := 0
	mut cursor := 0
	for i, g in parts {
		if offset < input.cursor { cursor++ }
		offset += g.len
		if g.runes().any(line_control(it)) { parts[i] = ' ' }
		cells := cell_width(parts[i])
		widths << cells
		total += cells
	}
	reserved := int_min(total, int_max(1, width / 2))
	label := clip_line(prompt, int_max(0, width - reserved))
	mut label_width := 0
	for g in term.strip_ansi(label).graphemes() { label_width += cell_width(g) }
	available := int_max(0, width - label_width)
	// Leave room for the character under the cursor if it fits.
	next := widths[cursor] or { 0 }
	left_width := available - if next <= available { next } else { 0 }
	mut start := cursor
	mut before := 0
	for start > 0 && before + widths[start - 1] <= left_width {
		start--
		before += widths[start]
	}
	mut end := cursor
	mut used := before
	for end < parts.len && used + widths[end] <= available {
		used += widths[end]
		end++
	}
	return label + parts[start..end].join(''), label_width + before + 1
}
