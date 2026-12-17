module main

import term

struct ProgressRow {
	filter string
mut:
	total int
	count int
}

fn (row ProgressRow) left() int {
	return row.total - row.count
}

const coverage_filters = {
	'link:yes': 'Linked'
	'link:missing': 'No link'
	'link:draft': '  Local draft only'
	'cve:assigned': 'CVE assigned'
	'cve:requested': 'Requested*'
	'cve:followup': '  Check after 72h'
	'cve:unknown': 'No ID or receipt'
	'cve:requestable': '  Request available'
	'': 'All'
}

// Each row is a replacement for the text filter. Only the lifecycle state
// restricts the base set so the user can switch between disjoint groups.
fn (panel TuiProgress) coverage(entries [][]string, list TuiList) []ProgressRow {
	mut counts := map[string]int{}
	for i, item in list.work {
		if entries[i].len < 3 || (panel.view == 0 && list.state != 'all' && entries[i][1] != list.state) { continue }
		if panel.crash && '##crash' !in item.filters { continue }
		counts['']++
		for filter in item.filters { counts[filter]++ }
	}
	mut rows := []ProgressRow{}
	for filter, _ in coverage_filters {
		if panel.view == 0 && filter == 'link:draft' { continue }
		if panel.gitlab && filter in ['cve:requested', 'cve:followup', 'cve:requestable'] { continue }
		rows << ProgressRow{filter, counts[''], counts[filter]}
	}
	return rows
}

fn (row ProgressRow) line(w int, labels ...string) string {
	width := line_width(w)
	header := row.total == 0 && labels.len == 0
	counts := if labels.len > 0 {
		'${row.count:6}'
	} else if width < 30 {
		if header { ' S/T ' } else { '${row.count:2}/${row.total:-2}' }
	} else if width < 50 {
		if header { 'SOLVED/TOTAL' } else { '${row.count:6}/${row.total:-5}' }
	} else {
		if header { ' TOTAL SOLVED   LEFT' } else { '${row.total:6} ${row.count:6} ${row.left():6}' }
	}
	name_width := int_min(if width >= 60 { 20 } else { 14 }, int_max(4, width - counts.len - 10))
	prefix := '${table_cell(labels[0] or { row.filter }, name_width)} ${counts} '
	if header { return clip_line(prefix + 'PROGRESS', width) }
	total := int_max(1, row.total)
	percent := if width >= 50 { ' ${row.count * 100 / total:3}%' } else { '' }
	size := int_min(40, width - name_width - counts.len - 4 - percent.len)
	if size < 1 { return clip_line(prefix, width) }
	filled := row.count * size / total
	bar := '[' + '#'.repeat(filled) + '-'.repeat(size - filled) + ']' + percent
	accent := match row.filter {
		'cve:followup', 'link:missing' { '31' }
		'cve:unknown', 'cve:requested', 'link:draft', 'cve:requestable' { '33' }
		else { if row.left() == 0 || row.filter in ['link:yes', 'cve:assigned'] { '32' } else { '36' } }
	}
	return prefix + tui_accent(bar, accent)
}

struct TuiProgress {
	view int
	gitlab bool
mut:
	active bool
	crash bool
	rows []ProgressRow
	sel int
	top int
}

fn (mut panel TuiProgress) update(entries [][]string, list TuiList) {
	// A background fix can change the order while the summary is open.
	selected := panel.rows[panel.sel] or { ProgressRow{filter: 'link:yes'} }
	panel.rows = if panel.view == 4 { report_type_stats(entries, list.visible, list.marks) } else { panel.coverage(entries, list) }
	panel.sel = int_max(0, panel.rows.map(it.filter).index(selected.filter))
}

fn (mut panel TuiProgress) frame(w int, h int, list TuiList, loading string) []string {
	layout := tui_layout(h, 2, 2)
	panel.top = list_top(panel.top, panel.sel, panel.rows.len, layout.page)
	mut title, mut columns, mut note := '', '', ''
	mut hints := ['Esc back', 'j/k move', 'Enter filter']
	if panel.view == 4 {
		mut solved := 0
		for row in panel.rows { solved += row.count }
		filter := if list.query == '' { list.state } else { '${list.state} /${list.query}' }
		title = 'Reports by type | ${solved}/${list.visible.len} solved | ${filter}'
		columns = ProgressRow{filter: 'TYPE'}.line(w)
		note = 'Solved = confirmed, already fixed, false positive, marked fixed or invalid'
		hints << ['u open', 's saved similar', 'g/G first/last']
	} else {
		name := if panel.view == 1 { 'commits' } else if panel.gitlab { 'disclosures' } else { 'advisories' }
		scope := if panel.crash { '##crash' } else { 'All tags' }
		title = '${scope} | ${panel.rows[0].total} ${name} (${list.state}) | Links and CVEs'
		columns = if w >= 60 { '${"FILTER":-20}  COUNT SHARE' } else { 'FILTER          COUNT SHARE' }
		note = if panel.gitlab { 'CVE IDs are references in GitLab issues.' } else {
			'Requested* = local receipt. Indented rows are subsets. Press s on an advisory for status.'
		}
		hints << if panel.crash { 't all tags' } else { 't ##crash only' }
	}
	headers := [term.bold(title), term.dim(columns)]
	mut body := []string{}
	for i in panel.top .. int_min(panel.rows.len, panel.top + layout.page) {
		item := panel.rows[i]
		mut label := coverage_filters[item.filter]
		if panel.gitlab && item.filter == 'cve:assigned' { label = 'CVE referenced' }
		if panel.gitlab && item.filter == 'cve:unknown' { label = 'No CVE reference' }
		line := if panel.view == 4 { item.line(w) } else { item.line(w, label) }
		body << if i == panel.sel { tui_selection(line) } else { line }
	}
	if panel.rows.len == 0 {
		body << if loading != '' { loading } else { 'No reports match the current filters.' }
	}
	if loading != '' && panel.rows.len > 0 { note = loading }
	return list_frame(layout, headers, body, [note, key_hints(hints, line_width(w))])
}

fn (mut panel TuiProgress) handle(k string) ?string {
	if panel.view == 4 && k in ['u', 's'] {
		panel.active = false
		return if k == 'u' { 'is:open' } else { 'has:similar' }
	}
	if panel.view != 4 && k == 't' {
		panel.crash = !panel.crash
		panel.rows.clear()
		return none
	}
	match k {
		'j', '\x1b[B', preview_scroll_down { panel.sel++ }
		'k', '\x1b[A', preview_scroll_up { panel.sel-- }
		'J', '\x1b[6~' { panel.sel += 10 }
		'K', '\x1b[5~' { panel.sel -= 10 }
		'g' { panel.sel = 0 }
		'G' { panel.sel = panel.rows.len - 1 }
		'P', 'q', '\x1b', '\x03', '\x04' { panel.active = false }
		'\n', '\r' {
			panel.active = false
			if row := panel.rows[panel.sel] {
				return if panel.crash { '##crash ${row.filter}'.trim_space() } else { row.filter }
			}
		}
		else {}
	}
	panel.sel = int_max(0, int_min(panel.sel, panel.rows.len - 1))
	return none
}
