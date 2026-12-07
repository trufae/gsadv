module main

import term

fn color(state string, s string) string {
	return if !term.can_show_color_on_stdout() {
		s
	} else {
		match state {
			'draft' { term.yellow(s) }
			'triage' { term.cyan(s) }
			'published' { term.green(s) }
			else { term.dim(s) }
		}
	}
}

fn severity_icon(severity string) string {
	return match severity.to_lower() {
		'critical' { status_icon('🔴', 'C') }
		'high' { status_icon('🟠', 'H') }
		'medium', 'moderate' { status_icon('🟡', 'M') }
		'low' { status_icon('🟢', 'L') }
		else { status_icon('⚪', '?') }
	}
}

fn release_icon(state string) string {
	return match state {
		'released' { status_icon('🟢', 'released') }
		'prerelease' { status_icon('🟡', 'pre') }
		'draft' { status_icon('🔵', 'draft') }
		'upcoming' { status_icon('🟠', 'soon') }
		'no release' { status_icon('🔴', 'none') }
		'mixed' { status_icon('🟣', 'mixed') }
		else { status_icon('⚪', '?') }
	}
}

const commit_advisory_width = 22

fn commit_row(c []string, a []string, w int) string {
	if c.len < 3 {
		return clip_line(c.join(' '), line_width(w))
	}
	draft := c.len > 3 && c[3] != ''
	linked := a.len >= 5
	label := if linked {
		if draft { '📝 ${a[0]}' } else { a[0] }
	} else if draft {
		'📝 ADVISORY.md'
	} else {
		'-'
	}
	severity := if linked && severity_icon(a[3]) != status_icon('⚪', '?') {
		a[3]
	} else {
		commit_severity(c[2])
	}
	line := if w < 40 { c[2] } else if w < 80 {
		mark := if linked { color(a[1], label) + ' ' } else if draft { '📝 ' } else { '' }
		'${severity_icon(severity)} ${c[0]#[..10]} ${mark}${c[2]}'
	} else {
		cell := table_cell(label, commit_advisory_width)
		mark := if linked { color(a[1], cell) } else if draft { cell } else { term.dim(cell) }
		'${severity_icon(severity)} ${c[0]#[..10]} ${c[1]} ${mark} ${c[2]}'
	}
	return clip_line(line, line_width(w))
}

fn commit_tag_row(tags string, w int) string {
	width := line_width(w)
	label := clip_line('── ${tags} ', width)
	mut used := 0
	for g in label.graphemes() { used += cell_width(g) }
	return term.dim(label + '─'.repeat(width - used))
}

// ❶..❿ new comments since the last v, ● for other updates.
fn unread_badge(n int) string {
	return match true {
		n < 0 { '●' }
		n == 0 { '' }
		n <= 10 { rune(0x2775 + n).str() }
		else { '❿+' }
	}
}

fn issue_row(item []string, a []string, w int, unread int, task_badge ...string) string {
	if item.len < 5 {
		return clip_line(item.join(' '), line_width(w))
	}
	mark := if a.len < 5 { term.dim('${'-':-20}') } else { color(a[1], '${a[0]:-20}') }
	comments := if item.len > 5 { item[5] } else { '-' }
	badge := unread_badge(unread)
	styled := term.can_show_color_on_stdout() && badge != ''
	task := task_badge[0] or { '' }
	title := (if task == '' { '' } else { task + ' ' }) + if styled { term.bold(item[4]) } else { item[4] }
	news := if badge == '' { '' } else if styled { ' ' + term.red(badge) } else { ' ' + badge }
	pad := ' '.repeat(int_max(0, 8 - comments.len - if badge == '' { 0 } else { 1 + badge.runes().len }))
	line := if w < 40 { '#${item[1]}${news} ${title}' } else if w < 80 {
		'#${item[1]} ${item[2]} ${item[3]} ${comments}${news} ${title}'
	} else { '${'#' + item[1]:-8} ${item[2]:-5} ${item[3]:-7} ${pad}${comments}${news} ${mark} ${title}' }
	return clip_line(line, line_width(w))
}

fn row(r []string, w int) string {
	if r.len < 5 {
		return clip_line(r.join(' '), line_width(w))
	}
	summary := if r.len > 7 && r[7] != '' { '[${r[7]}] ' + r[4] } else { r[4] }
	fixed := if w >= 500 { fixed_in(r) } else { table_cell(fixed_in(r), 14) }
	cve := if w >= 500 { r[2] } else { table_cell(r[2], 15) }
	released := table_cell(release_icon(release_state(r)), 7)
	line := if w < 40 { summary } else if w < 80 {
		'${severity_icon(r[3])} ${r[0]} ${color(r[1], r[1])} ${summary}'
	} else if w < 120 {
		'${severity_icon(r[3])} ${r[0]:-20} ${color(r[1], '${r[1]:-10}')} ${fixed:-14} ${released} ${summary}'
	} else {
		'${severity_icon(r[3])} ${r[0]:-20} ${color(r[1], '${r[1]:-10}')} ${cve:-15} ${r[3]:-9} ${fixed:-14} ${released} ${summary}'
	}
	return clip_line(line, line_width(w))
}

fn table_cell(text string, width int) string {
	plain := term.strip_ansi(clip_line(text, text.len))
	mut clipped := clip_line(plain, width)
	if clipped != plain { clipped = clip_line(plain, width - 1) + '…' }
	mut used := 0
	for g in clipped.graphemes() { used += cell_width(g) }
	return clipped + ' '.repeat(int_max(0, width - used))
}

fn advisory_columns(w int) string {
	if w < 40 { return 'SUMMARY' }
	if w < 80 { return '   ADVISORY STATE SUMMARY' }
	metadata := if w < 120 { '' } else { '${'CVE':-15} ${'SEVERITY':-9} ' }
	return '   ${'ADVISORY':-20} ${'STATE':-10} ${metadata}${'FIXED IN':-14} RELEASE SUMMARY'
}
