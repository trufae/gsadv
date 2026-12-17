module main

fn mark_symbol(kind string) string {
	return match kind {
		'invalid' { '!' }
		'important' { '*' }
		'wip' { '@' }
		'pin' { '📌' }
		'ignore' { '-' }
		'fixed' { '✓' }
		else { '' }
	}
}

fn marked_row(line string, symbol string, width int) string {
	if width < 5 { return clip_line(line, line_width(width)) }
	// Reserve two cells for the mark and one for the gap on every row.
	mark := symbol + ' '.repeat(3 - cell_width(symbol))
	return clip_line(mark + line, line_width(width))
}
