module main

import term

struct TuiReportTypes {
mut:
	active bool
	rows []ReportTypeStats
	sel int
	top int
}

fn (mut types TuiReportTypes) update(reports [][]string, list TuiList) {
	// A background fix can change the order while the summary is open.
	selected := types.rows[types.sel] or { ReportTypeStats{} }
	types.rows = report_type_stats(reports, list.visible, list.marks)
	types.sel = int_max(0, types.rows.map(it.typ).index(selected.typ))
}

fn (mut types TuiReportTypes) frame(w int, h int, list TuiList, loading string) []string {
	layout := tui_layout(h, 2, 2)
	types.top = list_top(types.top, types.sel, types.rows.len, layout.page)
	filter := if list.query == '' { list.state } else { '${list.state} /${list.query}' }
	mut solved := 0
	for row in types.rows { solved += row.solved }
	title := 'Reports by type | ${solved}/${list.visible.len} solved | ${filter}'
	headers := [term.bold(title), term.dim(ReportTypeStats{typ: 'TYPE'}.line(w))]
	mut body := []string{}
	for i in types.top .. int_min(types.rows.len, types.top + layout.page) {
		line := types.rows[i].line(w)
		body << if i == types.sel { tui_selection(line) } else { line }
	}
	if types.rows.len == 0 {
		body << if loading != '' { loading } else { 'No reports match the current filters.' }
	}
	note := if loading != '' && types.rows.len > 0 { loading } else {
		'Solved = confirmed, already fixed, false positive, marked fixed or invalid'
	}
	hints := key_hints(['Esc back', 'j/k move', 'Enter filter by type', 'g/G first/last'], line_width(w))
	return list_frame(layout, headers, body, [note, hints])
}

fn (mut types TuiReportTypes) handle(k string) ?string {
	match k {
		'j', '\x1b[B', preview_scroll_down { types.sel++ }
		'k', '\x1b[A', preview_scroll_up { types.sel-- }
		'J', '\x1b[6~' { types.sel += 10 }
		'K', '\x1b[5~' { types.sel -= 10 }
		'g' { types.sel = 0 }
		'G' { types.sel = types.rows.len - 1 }
		'P', 'q', '\x1b', '\x03', '\x04' { types.active = false }
		'\n', '\r' {
			types.active = false
			if row := types.rows[types.sel] { return row.typ }
		}
		else {}
	}
	types.sel = int_max(0, int_min(types.sel, types.rows.len - 1))
	return none
}
