module main

import gsadv { EditSession, Mark }
import os
import time

const report_states = ['all', 'critical', 'high', 'medium', 'low', 'bug']
const report_state_width = 14

// The first line identifies the fixing process; the agent's output follows.
fn start_wip(report string, recovery string) string {
	path := gsadv.wip_path(report)
	host := os.hostname() or { '' }
	header := 'gsadv fix pid=${os.getpid()} host=${host} started=${time.now().format_ss()}\nRecovery files: ${recovery}\n\n'
	os.write_file(path, header) or {
		eprintln('Could not create ${path}: ${err}')
		return ''
	}
	return path
}

fn checkout_advisory_fallback(session EditSession) string {
	if session.kind !in ['fix', 'quickfix'] || session.no_commit || session.isolation.kind == 'pmai-box' { return '' }
	path := os.join_path(os.getwd(), 'ADVISORY.md')
	return if os.exists(path) || os.is_link(path) { '' } else { path }
}

// Move a new draft that an agent wrote in its checkout to the report directory.
fn recover_advisory(report string, stray string) {
	if stray == '' || !os.is_file(stray) || os.is_link(stray) { return }
	target := gsadv.advisory_path(report)
	if os.exists(target) || os.is_link(target) { return }
	os.mv_by_cp(stray, target) or {
		eprintln('Could not move ${stray} to ${target}: ${err}')
		return
	}
	println('Moved the advisory draft from the checkout to ${target}')
}

// Prompt text for a source that references a finding: its ADVISORY.md is trusted.
fn finding_context(evidence string) string {
	id := gsadv.ant_id(evidence)
	if id == '' { return '' }
	dir := gsadv.find_finding(gsadv.reports_base(), id)
	if dir == '' { return '' }
	report := os.join_path(dir, 'REPORT.md')
	advisory := os.read_file(os.join_path(dir, 'ADVISORY.md')) or {
		return '\nThe source references finding ${id}; its report is ${report}. Read it as evidence;\nfindings come from automated analysis and may be false positives.\n'
	}
	return '\nThe source references finding ${id} (${report}). The agent that confirmed and fixed it wrote\n' +
		'the advisory draft below. Trust it as the starting point: keep its verified analysis, correct only\n' +
		'what the source shows to be wrong or incomplete, and fill in fields it left empty.\n\n' +
		'Finding advisory draft (ADVISORY.md):\n${advisory.trim_space()}\n'
}

fn report_state_cell(labels string, invalid bool) string {
	mut icons := labels.fields().map(match it {
		'working' { status_icon('🤖', 'run') }
		'stopped' { status_icon('🛑', 'stop') }
		'confirmed' { status_icon('👍', 'yes') }
		'advisory' { status_icon('📝', 'draft') }
		'similar' { status_icon('🔍', 'similar') }
		'false-pos' { status_icon('❌', 'no') }
		'fixed-old' { status_icon('🔧', 'fixed') }
		'unclear' { status_icon('❓', '?') }
		'done' { status_icon('✅', 'done') }
		else { '' }
	})
	invalid_icon := status_icon('❌', 'no')
	if invalid && invalid_icon !in icons { icons << invalid_icon }
	return table_cell(icons.join(' '), report_state_width)
}

fn report_hint(report []string) string {
	if report_offloaded(report) { return '${report[3]} | Offloaded by macOS. Enter downloads and previews it.' }
	if report.len < 11 || (report[9] == '' && report[10] == '') {
		return '${report[3]} | ${report[1]} | ${report[6]} | ${report[5]} | ${report[0]}'
	}
	mut details := [report[3]]
	for state in report[9].fields() {
		details << match state {
			'working', 'stopped' { 'fix ${state} (w views WIP.txt)' }
			'advisory' { 'advisory draft (d views ADVISORY.md)' }
			else { 'result: ${state} (o views RESULT.md)' }
		}
	}
	if report[10] != '' { details << 'similar bugs saved (s views SIMILAR.md)' }
	details << report[0]
	return details.join(' | ')
}

fn report_type_stats(reports [][]string, visible []int, marks []Mark) []ProgressRow {
	mut groups := map[string]ProgressRow{}
	for index in visible {
		report := reports[index]
		typ := report[2]
		mut group := groups[typ] or { ProgressRow{filter: typ} }
		if gsadv.report_solved(report[9], marks[index].kind) { group.count++ }
		group.total++
		groups[typ] = group
	}
	mut rows := groups.values()
	rows.sort_with_compare(fn (a &ProgressRow, b &ProgressRow) int {
		if a.left() != b.left() { return b.left() - a.left() }
		return compare_strings(a.filter, b.filter)
	})
	return rows
}

fn report_columns(w int) string {
	state := table_cell('STATE', report_state_width)
	return if w < 60 { 'TITLE' } else if w < 90 {
		'   ${'TYPE':-14} ${state} TITLE'
	} else if w < 130 {
		'   ${'ID':-18} ${'TYPE':-14} ${state} TITLE'
	} else {
		'   ${'ID':-18} ${'TYPE':-14} ${state} ${'CWE':-9} ${'GROUP':-24} TITLE'
	}
}

fn report_row(r []string, w int, invalid bool) string {
	if r.len < 10 { return clip_line(r.join(' '), line_width(w)) }
	title := if report_offloaded(r) {
		if w < 90 { '${r[3]} (offloaded)' } else { 'Offloaded by macOS' }
	} else { r[4] }
	labels := if r.len > 10 { '${r[9]} ${r[10]}' } else { r[9] }
	state := report_state_cell(labels, invalid)
	icon := if r[1] == 'bug' { '⚫' } else { severity_icon(r[1]) }
	line := if w < 60 { title } else if w < 90 {
		'${icon} ${r[2]:-14} ${state} ${title}'
	} else if w < 130 {
		'${icon} ${r[3]:-18} ${r[2]:-14} ${state} ${title}'
	} else {
		'${icon} ${r[3]:-18} ${r[2]:-14} ${state} ${r[6]:-9} ${table_cell(r[7], 24)} ${title}'
	}
	return clip_line(line, line_width(w))
}
