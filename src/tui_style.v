module main

import os
import term

fn tui_text_width(line string) int {
	mut width := 0
	for grapheme in term.strip_ansi(line).graphemes() { width += cell_width(grapheme) }
	return width
}

fn status_icon(emoji string, text string) string {
	return if os.getenv('GSADV_ICONS') == 'text' || os.getenv('TERM') == 'dumb' { text } else { emoji }
}

fn tui_accent(text string, color string) string {
	return if term.can_show_color_on_stdout() && os.getenv('NO_COLOR') == '' { term.format(text, color, '0') } else { text }
}

fn tui_selection(line string) string {
	// SGR color spans may end with a full reset. Reapply the selection there.
	return term.inverse(line.replace('\x1b[0m', '\x1b[0m\x1b[7m'))
}

fn tui_status_style(line string) string {
	return match true {
		line.starts_with('error:') || line.starts_with('❌') { tui_accent(line, '31') }
		line.starts_with('✅') || line.starts_with('Comment posted:') || line.starts_with('Draft saved') { tui_accent(line, '32') }
		line.starts_with('🤖') || line.starts_with('Updating') { tui_accent(line, '36') }
		line.starts_with('📝') || line.starts_with('🛑') { tui_accent(line, '33') }
		else { line }
	}
}
