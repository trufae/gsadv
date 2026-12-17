module main

import gsadv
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
const commit_details_width = 80

fn commit_author_cell(author string, w int) string {
	return table_cell(if author == '' { '-' } else { author }, if w < 96 { 15 } else { 20 }) + ' '
}

fn commit_columns(w int) string {
	if w < 40 { return 'SUBJECT' }
	prefix := ' '.repeat(tui_text_width(severity_icon('')) + 1) + '${'COMMIT':-10} '
	if w < commit_details_width { return prefix + 'SUBJECT' }
	return '${prefix}${'DATE':-10} ${commit_author_cell('AUTHOR', w)}${table_cell('ADVISORY', commit_advisory_width)} SUBJECT'
}

@[params]
struct CommitRowOptions {
	show_author bool = true
}

fn commit_row(c []string, a []string, w int, options CommitRowOptions) string {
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
		gsadv.commit_severity(c[2])
	}
	line := if w < 40 { c[2] } else if w < commit_details_width {
		mark := if linked { color(a[1], label) + ' ' } else if draft { '📝 ' } else { '' }
		'${severity_icon(severity)} ${c[0]#[..10]} ${mark}${c[2]}'
	} else {
		author := if options.show_author { commit_author_cell(c[5] or { '' }, w) } else { '' }
		cell := table_cell(label, commit_advisory_width)
		mark := if linked { color(a[1], cell) } else if draft { cell } else { term.dim(cell) }
		'${severity_icon(severity)} ${c[0]#[..10]} ${c[1]} ${author}${mark} ${c[2]}'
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

const tracker_advisory_width = 110
const tracker_author_width = 15

fn tracker_messages_width() int {
	return if status_icon('icon', 'text') == 'text' { 28 } else { 16 }
}

fn tracker_details_width() int {
	return 56 + tracker_messages_width()
}

struct TuiRowBadges {
	task   string
	review string
}

fn tracker_row_details(item []string) (string, string) {
	updated := (item[6] or { '' }).trim_space().all_before('T').all_before(' ')
	author := item[7] or { '' }
	return if updated == '' { '-' } else { updated }, if author == '' { '-' } else { '@${author}' }
}

fn tracker_columns(w int) string {
	if w < 40 { return 'NUMBER MSGS TITLE' }
	if w < tracker_details_width() { return 'NUMBER STATE MSGS TITLE' }
	linked := if w >= tracker_advisory_width { '${'ADVISORY':-20} ' } else { '' }
	return '${'NUMBER':-8} ${'STATE':-7} ${tracker_messages_cell('MSGS', '', tracker_messages_width())} ${'UPDATED':-10} ${table_cell('AUTHOR', tracker_author_width)} ${linked}TITLE'
}

fn tracker_messages_cell(count string, badges string, width int) string {
	max_count := width - tui_text_width(badges)
	text := (if tui_text_width(count) > max_count { clip_line(count, max_count - 1) + '…' } else { count }) + badges
	return ' '.repeat(int_max(0, width - tui_text_width(text))) + text
}

fn issue_row(item []string, a []string, w int, unread int, show_type bool, badges ...TuiRowBadges) string {
	if item.len < 5 {
		return clip_line(item.join(' '), line_width(w))
	}
	badge := unread_badge(unread)
	styled := term.can_show_color_on_stdout() && badge != ''
	row_badges := badges[0] or { TuiRowBadges{} }
	title := if styled { term.bold(item[4]) } else { item[4] }
	news := if badge == '' { '' } else if styled { ' ' + term.red(badge) } else { ' ' + badge }
	review := if row_badges.review == '' { '' } else { ' ' + row_badges.review }
	task := if row_badges.task == '' { '' } else { ' ' + row_badges.task }
	badge_text := news + review + task
	count := item[5] or { '-' }
	if w < 40 { return clip_line('#${item[1]} ${count}${badge_text} ${title}', line_width(w)) }
	if w < tracker_details_width() {
		kind := if show_type { '${item[2]} ' } else { '' }
		return clip_line('#${item[1]} ${kind}${item[3]} ${count}${badge_text} ${title}', line_width(w))
	}
	kind := if show_type { '${item[2]:-5} ' } else { '' }
	messages := if show_type { '${count:8}' + badge_text } else { tracker_messages_cell(count, badge_text, tracker_messages_width()) }
	date, author := tracker_row_details(item)
	author_cell := if w >= 500 { table_cell(author, int_max(tracker_author_width, tui_text_width(author))) } else { table_cell(author, tracker_author_width) }
	mark := if w < tracker_advisory_width { '' } else if a.len < 5 { term.dim('${'-':-20}') + ' ' } else { color(a[1], '${a[0]:-20}') + ' ' }
	line := '${'#' + item[1]:-8} ${kind}${item[3]:-7} ${messages} ${table_cell(date, 10)} ${author_cell} ${mark}${title}'
	return clip_line(line, line_width(w))
}

fn row(r []string, w int) string {
	if r.len < 5 {
		return clip_line(r.join(' '), line_width(w))
	}
	summary := if r.len > 7 && r[7] != '' { '[${r[7]}] ' + r[4] } else { r[4] }
	if w < 40 { return clip_line(summary, line_width(w)) }
	icon := severity_icon(r[3])
	if w < 80 { return clip_line('${icon} ${r[0]} ${color(r[1], r[1])} ${summary}', line_width(w)) }
	fixed := if w >= 500 { fixed_in(r) } else { table_cell(fixed_in(r), 14) }
	accent := match r[2] { '-' { '2' } 'requested*' { '33' } else { '32' } }
	cve := tui_accent(if w >= 500 { '${r[2]:-15}' } else { table_cell(r[2], 15) }, accent)
	metadata := advisory_metadata(w, cve, r[3])
	released := table_cell(release_icon(release_state(r)), 7)
	return clip_line('${icon} ${r[0]:-20} ${color(r[1], '${r[1]:-10}')} ${metadata}${fixed:-14} ${released} ${summary}', line_width(w))
}

fn advisory_metadata(w int, cve string, severity string) string {
	if w < 96 { return '' }
	return if w < 120 { '${cve} ' } else { '${cve} ${severity:-9} ' }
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
	metadata := advisory_metadata(w, '${'CVE':-15}', 'SEVERITY')
	return '   ${'ADVISORY':-20} ${'STATE':-10} ${metadata}${'FIXED IN':-14} RELEASE SUMMARY'
}
