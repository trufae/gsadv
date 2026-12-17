module main

import os
import term

const sample_report = '```
============================================================================
ANT-2026-ABCDEFGH  [high]  CWE-416  memory-safety
Use after free in r_bin_close
Location: libr/bin/bin.c:42  in r_bin_close()
Commit:   0123456789
============================================================================
```

Body text mentioning a double free.
'

fn test_parse_report_header() {
	assert parse_report(sample_report) == ['high', 'UAF', 'ANT-2026-ABCDEFGH', 'Use after free in r_bin_close',
		'libr/bin/bin.c:42  in r_bin_close()', 'CWE-416']
	bug := parse_report('```\nANT-2026-X  [NOT SECURITY: ordinary bug]\nCrash on empty file\nLocation: a.c:1\n```\nan integer underflow here')
	assert bug[0] == 'bug'
	assert bug[1] == 'CRASH'
	assert parse_report('```\nANT-2026-X  [NOT SECURITY: ordinary bug]\nWrong size\n```\nan integer underflow here')[1] == 'INT-UNDERFLOW'
	assert parse_report('```\nANT-2026-X  [low]  CWE-9999  dos\nSlow thing\n```\n')[1] == 'DOS'
	assert parse_report('# Plain title\n\ntext')[..4] == ['-', '-', '', 'Plain title']
}

fn test_ini_round_trip() {
	text := '# comment\nantfind = Findings\nattic=Old\n'
	assert parse_ini(text) == {'antfind': 'Findings', 'attic': 'Old'}
	assert set_ini(text, 'attic', 'Done') == '# comment\nantfind = Findings\nattic=Done\n'
	assert set_ini(text, 'label', 'cve') == text + 'label=cve\n'
	assert set_ini(text, 'antfind', none) == '# comment\nattic=Old\n'
	assert set_ini('', 'attic', '') == 'attic=\n'
}

fn test_find_reports_skips_attic() {
	base := os.join_path(os.temp_dir(), 'gsadv-reports-${os.getpid()}')
	defer { os.rmdir_all(base) or {} }
	for dir in ['wave1/A', 'wave1/Attic/B', 'C'] {
		os.mkdir_all(os.join_path(base, dir))!
	}
	os.write_file(os.join_path(base, 'wave1/A/REPORT.md'), '```\nANT-1  [low]  CWE-476  dos\nNull\n```\n')!
	os.write_file(os.join_path(base, 'wave1/Attic/B/REPORT.md'), 'old')!
	os.write_file(os.join_path(base, 'C/REPORT.md'), '```\nANT-2  [critical]  CWE-787  memory-safety\nWrite\n```\n')!
	rows := find_reports(base, 'Attic')
	assert rows.map(it[3]) == ['ANT-2', 'ANT-1']
	assert rows.map(it[7]) == ['.', 'wave1']
	assert find_reports(base, '').len == 3
	assert find_reports(base, 'wave1/Attic').len == 2
	assert find_reports(os.join_path(base, 'missing'), 'Attic').len == 0
	updates := chan [][]string{cap: 4}
	progress := fn [updates] (_ int, batch [][]string) bool {
		return updates.try_push(batch) == .success
	}
	assert find_reports(base, 'Attic', progress: progress) == rows
	mut first := [][]string{}
	for updates.try_pop(mut first) == .success && first.len == 0 {}
	assert first.len == 1 && first[0] in rows
}

fn test_move_to_attic() ! {
	base := os.join_path(os.temp_dir(), 'gsadv-attic-${os.getpid()}')
	defer { os.rmdir_all(base) or {} }
	os.mkdir_all(os.join_path(base, 'wave1/ANT-1'))!
	os.mkdir_all(os.join_path(base, 'ANT-2'))!
	os.write_file(os.join_path(base, 'wave1/ANT-1/REPORT.md'), 'one')!
	os.write_file(os.join_path(base, 'ANT-2/REPORT.md'), 'two')!
	os.write_file(os.join_path(base, 'REPORT.md'), 'top')!
	assert move_to_attic(os.join_path(base, 'wave1/ANT-1/REPORT.md'), base, 'Attic')! == os.join_path(base, 'wave1/Attic/ANT-1')
	assert move_to_attic(os.join_path(base, 'ANT-2/REPORT.md'), base, 'old/Attic')! == os.join_path(base, 'old/Attic/ANT-2')
	assert find_reports(base, 'Attic').len == 1
	if _ := move_to_attic(os.join_path(base, 'REPORT.md'), base, 'Attic') { assert false, 'moved the base directory' }
	if _ := move_to_attic(os.join_path(base, 'x/REPORT.md'), base, '') { assert false, 'accepted an empty attic' }
}

fn test_report_results() ! {
	base := os.join_path(os.temp_dir(), 'gsadv-results-${os.getpid()}')
	defer { os.rmdir_all(base) or {} }
	for name in ['A', 'B', 'C'] {
		os.mkdir_all(os.join_path(base, name))!
		os.write_file(os.join_path(base, name, 'REPORT.md'), '```\nANT-${name}  [low]  CWE-476  dos\nNull\n```\n')!
	}
	os.write_file(os.join_path(base, 'A', 'RESULT.md'), '**Verdict:** confirmed\nReason: ASan crash\n')!
	os.write_file(os.join_path(base, 'B', 'RESULT.md'), 'Summary without a verdict\n')!
	os.write_file(os.join_path(base, 'C', 'SIMILAR.md'), 'No similar bugs\n')!
	rows := find_reports(base, 'Attic')
	assert rows.map(it[9]) == ['confirmed', 'done', '']
	assert rows.map(it[10]) == ['', '', 'similar']
	assert is_report(rows[0][0]) && !is_report(os.join_path(base, 'A', 'RESULT.md'))
	assert similar_path(rows[2][0]) == os.join_path(base, 'C', 'SIMILAR.md')
	assert report_row(rows[0], 120, false).contains(' 👍 ')
	mut list := TuiList{}
	list.rebuild(rows, [], AdvisoryLinks{}, 4)
	list.mark(rows, {mark_key(rows[0], 4): Mark{kind: 'invalid'}}, 4)
	assert term.strip_ansi(list.line(0, rows, [], 4, 120, true)).contains(' 👍 ❌ ')
	assert report_columns(120).contains('STATE')
}

fn report_state(report string) string {
	_, state, _ := report_activity(report, 0)
	return state
}

fn test_report_wip_states() ! {
	base := os.join_path(os.temp_dir(), 'gsadv-wip-${os.getpid()}')
	defer { os.rmdir_all(base) or {} }
	report := os.join_path(base, 'ANT-1', 'REPORT.md')
	os.mkdir_all(os.dir(report))!
	os.write_file(report, '```\nANT-1  [low]  CWE-476  dos\nNull\n```\n')!
	assert report_state(report) == ''
	wip := start_wip(report, '/tmp/recovery')
	assert wip == wip_path(report) && os.read_file(wip)!.contains('Recovery files: /tmp/recovery')
	assert report_state(report) == 'working'
	os.write_file(result_path(report), 'Verdict: confirmed\n')!
	assert report_state(report) == 'working confirmed'
	// A process id that cannot exist on this host means the run died.
	os.write_file(wip, 'gsadv fix pid=999999999 host=${os.hostname()!} started=x\n')!
	assert report_state(report) == 'stopped confirmed'
	os.write_file(wip, 'gsadv fix pid=1 host=elsewhere.example started=x\n')!
	assert report_state(report) == 'working confirmed'
	os.rm(wip)!
	assert report_state(report) == 'confirmed'
	os.write_file(advisory_path(report), 'summary: Null dereference\n')!
	assert report_state(report) == 'confirmed advisory'
	start_wip(report, '/tmp/recovery')
	assert report_state(report) == 'working confirmed advisory'
	os.rm(wip)!
	assert report_columns(120).contains('STATE') && !report_columns(120).contains('RESULT')
}

fn test_report_state_icons_fit_the_column() {
	assert report_state_cell('working confirmed advisory similar', true) == '🤖 👍 📝 🔍 ❌'
	assert report_state_cell('false-pos', true).trim_space() == '❌'
	assert report_state_cell('stopped fixed-old', false).trim_space() == '🛑 🔧'
	assert report_state_cell('unclear', false).trim_space() == '❓'
	assert report_state_cell('done', false).trim_space() == '✅'
	assert report_state_cell('', false) == ' '.repeat(report_state_width)
}

fn test_report_type_stats_follow_filters_and_count_each_report_once() {
	mut reports := [
		['a', 'high', 'UAF', 'a', '', '', '', '', '', 'confirmed advisory'],
		['b', 'high', 'UAF', 'b', '', '', '', '', '', 'working'],
		['c', 'low', 'UAF', 'c', '', '', '', '', '', ''],
		['d', 'high', 'HANG', 'd', '', '', '', '', '', 'false-pos'],
		['e', 'high', 'HANG', 'e', '', '', '', '', '', 'fixed-old'],
		['f', 'high', 'UAF', 'f', '', '', '', '', '', 'stopped unclear'],
		['g', 'high', 'OOM', 'g', '', '', '', '', '', 'done'],
		['h', 'high', '-', 'h', '', '', '', '', '', 'advisory'],
		['i', 'high', 'OOM', 'i', '', '', '', '', '', ''],
		['j', 'high', 'OOM', 'j', '', '', '', '', '', ''],
	]
	mut list := TuiList{}
	list.rebuild(reports, [], AdvisoryLinks{}, 4)
	list.mark(reports, {
		'report:d': Mark{kind: 'invalid'}
		'report:f': Mark{kind: 'pin'}
		'report:i': Mark{kind: 'fixed'}
		'report:j': Mark{kind: 'invalid'}
	}, 4)
	list.filter(reports, '', 'high')
	assert report_type_stats(reports, list.visible, list.marks) == [
		ProgressRow{'UAF', 3, 1},
		ProgressRow{'-', 1, 0},
		ProgressRow{'OOM', 3, 2},
		ProgressRow{'HANG', 2, 2},
	]
	// Solving the pinned report reorders the types. Enter still filters by UAF.
	mut types := TuiProgress{active: true, view: 4}
	types.update(reports, list)
	reports[5][9] = 'fixed-old'
	types.update(reports, list)
	assert types.sel == 2 && types.rows[types.sel].filter == 'UAF'
	query := types.handle('\r')?
	assert query == 'UAF'
	assert !types.active
	list.filter(reports, query, 'high')
	assert list.visible == [5, 0, 1]
	list.filter(reports, query, 'all')
	assert report_type_stats(reports, list.visible, list.marks) == [ProgressRow{'UAF', 4, 2}]
	assert report_type_stats(reports, [], list.marks).len == 0
}

fn test_report_type_progress_bar_and_width() {
	half := ProgressRow{filter: 'OOB-READ', total: 4, count: 2}
	assert term.strip_ansi(half.line(80)).fields() == ['OOB-READ', '4', '2', '2', '[###############---------------]', '50%']
	assert half.line(40).contains('2/4')
	assert term.strip_ansi(ProgressRow{filter: 'UAF', total: 2}.line(80)).ends_with('[' + '-'.repeat(30) + ']   0%')
	assert term.strip_ansi(ProgressRow{filter: 'UAF', total: 2, count: 2}.line(80)).ends_with('[' + '#'.repeat(30) + '] 100%')
	long := ProgressRow{filter: '界'.repeat(16), total: 12345, count: 12344}
	for w in 1 .. 121 {
		assert tui_text_width(long.line(w)) <= line_width(w)
		assert tui_text_width(ProgressRow{filter: 'TYPE'}.line(w)) <= line_width(w)
	}
}

fn test_offloaded_report_uses_header_identity_after_download() {
	placeholder := ['/findings/folder/REPORT.md', '-', '-', 'folder', '', '', '', '.',
		'2026-11-27', 'confirmed', 'similar', 'offloaded']
	assert report_row(placeholder, 70, false).contains('folder (offloaded)')
	assert mark_key(placeholder, 4) == ''
	entry := report_with_contents(placeholder, sample_report)
	assert !report_offloaded(entry)
	assert entry[1..7] == ['high', 'UAF', 'ANT-2026-ABCDEFGH', 'Use after free in r_bin_close',
		'libr/bin/bin.c:42  in r_bin_close()', 'CWE-416']
	assert entry[7..] == placeholder[7..11]
	assert mark_key(entry, 4) == 'report:ant-2026-abcdefgh'
}

fn test_finding_advisory_context() ! {
	assert ant_id('Fix overflow ##crash\n\n* OSS-SCAN - ANT-2026-6PEMX3GV\n* More') == 'ANT-2026-6PEMX3GV'
	assert ant_id('ANT-2026-short and ANT-2026-ABCDEFGHI and ANT-26-ABCDEFGH') == ''
	assert ant_id('see ANT-2026-ABCDEFGH.') == 'ANT-2026-ABCDEFGH'
	base := os.join_path(os.temp_dir(), 'gsadv-finding-${os.getpid()}')
	os.setenv('GSADV_ANTFIND', base, true)
	defer {
		os.unsetenv('GSADV_ANTFIND')
		os.rmdir_all(base) or {}
	}
	dir := os.join_path(base, 'wave1', 'Attic', 'ANT-2026-ABCDEFGH')
	os.mkdir_all(dir)!
	os.write_file(os.join_path(dir, 'REPORT.md'), 'report')!
	assert find_finding(base, 'ANT-2026-ABCDEFGH') == dir
	assert find_finding(base, 'ANT-2026-ZZZZZZZZ') == ''
	commit := 'Fix it ##crash\n\n* OSS-SCAN - ANT-2026-ABCDEFGH\n'
	assert finding_context(commit).contains('its report is ${dir}/REPORT.md')
	os.write_file(os.join_path(dir, 'ADVISORY.md'), 'summary: Verified overflow\n---\nDetails\n')!
	context := finding_context(commit)
	assert context.contains('Trust it as the starting point') && context.contains('summary: Verified overflow')
	assert finding_context('Fix it without a finding') == ''
	prompt := render(prompt_new, {
		'finding': context
	})
	assert prompt.contains('summary: Verified overflow') && !prompt.contains('{{finding}}')
}

fn test_commit_advisory() ! {
	base := os.join_path(os.temp_dir(), 'gsadv-commit-advisory-${os.getpid()}')
	repo := os.join_path(base, 'repo')
	dir := os.join_path(base, 'antfind', 'Attic', 'ANT-2026-ABCDEFGH')
	os.mkdir_all(repo)!
	os.mkdir_all(dir)!
	old := os.getwd()
	os.setenv('GSADV_ANTFIND', os.join_path(base, 'antfind'), true)
	os.setenv('GSADV_GREP', '##(crash|security|vuln|sandbox)', true)
	defer {
		os.chdir(old) or {}
		os.unsetenv('GSADV_ANTFIND')
		os.unsetenv('GSADV_GREP')
		os.rmdir_all(base) or {}
	}
	os.chdir(repo)!
	git := ['git', '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false']
	os.exec(['git', 'init', '-q'])
	os.exec([...git, 'commit', '-q', '--allow-empty', '-m', 'Fix it ##crash\n\n* OSS-SCAN - ANT-2026-ABCDEFGH'])
	os.exec([...git, 'commit', '-q', '--allow-empty', '-m', 'Unrelated'])
	os.write_file(os.join_path(dir, 'REPORT.md'), 'report')!
	assert commit_advisory('HEAD~1') == ''
	os.write_file(os.join_path(dir, 'ADVISORY.md'), 'summary: Overflow\n---\nDetails\n')!
	assert commit_advisory('HEAD~1') == os.join_path(dir, 'ADVISORY.md')
	assert commit_advisory('HEAD') == ''
	assert commit_advisory('nonexistent') == ''
	// The grep keeps only the fix commits.
	os.exec([...git, 'commit', '-q', '--allow-empty', '-m', 'Other fix ##crash'])
	rows := commits()!
	assert rows.len == 2 && rows[0][3] == '' && rows[1][3] == os.join_path(dir, 'ADVISORY.md')
	assert rows[1][4] == 'ANT-2026-ABCDEFGH'
	assert commit_row(rows[1], []string{}, 100).contains('📝 ADVISORY.md')
	assert commit_row(rows[1], []string{}, 60).contains('📝 Fix it')
	assert !commit_row(rows[0], []string{}, 100).contains('📝')
	acknowledged := ['GHSA-abcd-efgh-ijkl', 'draft', '-', 'high', 'From finding', rows[1][4]]
	direct := ['GL-42', 'opened', '-', 'high', 'Direct link', rows[1][0]]
	linked := advisory_links([acknowledged]).find(rows[1][0], rows[1][4])
	assert linked == 0
	assert term.strip_ansi(commit_row(rows[1], acknowledged, 80)).contains('📝 GHSA-abcd-efgh-ijkl Fix it')
	assert advisory_links([acknowledged, direct]).find(rows[1][0], rows[1][4]) == 1
	assert term.strip_ansi(commit_row(rows[1], direct, 60)).contains('📝 GL-42 Fix it')
}

fn test_fix_agent_reaches_report_directory() ! {
	dir := os.join_path(os.temp_dir(), 'gsadv-report-dir-${os.getpid()}')
	checkout := os.join_path(dir, 'checkout')
	finding := os.join_path(dir, 'ANT-2026-ABCDEFGH')
	os.mkdir_all(checkout)!
	os.mkdir_all(os.join_path(finding, 'patches'))!
	old := os.getwd()
	defer {
		os.chdir(old) or {}
		os.rmdir_all(dir) or {}
	}
	report := os.join_path(finding, 'REPORT.md')
	for name in ['REPORT.md', 'RESULT.md', 'WIP.txt', 'poc.c'] {
		os.write_file(os.join_path(finding, name), name)!
	}
	assert report_files(report) == 'patches/, poc.c'
	fix := AgentInvocation{edits: true, add_dir: finding}
	assert AgentRun{agent: agents[0], kind: 'fix'}.agent_command(fix) == 'claude -p --permission-mode auto --add-dir "\$3" --output-format stream-json --verbose'
	assert AgentRun{agent: agents[1]}.agent_command(fix) == 'codex exec --add-dir "\$3" -'
	assert AgentRun{agent: agents[2]}.agent_command(fix) == 'pmai --add-dir "\$3" --progress "\$(cat)"'
	assert AgentRun{agent: agents[3]}.agent_command(fix) == agents[3]
	assert AgentRun{agent: agents[1]}.agent_command(AgentInvocation{}) == agents[1]
	assert AgentRun{agent: agents[2]}.agent_command(AgentInvocation{}) == agents[2]
	os.chdir(checkout)!
	stray := os.join_path(checkout, 'ADVISORY.md')
	session := EditSession{kind: 'fix'}
	os.write_file(stray, 'existing advisory\n')!
	recover_advisory(report, checkout_advisory_fallback(session))
	assert os.exists(stray) && !os.exists(advisory_path(report))
	os.rm(stray)!
	draft := checkout_advisory_fallback(session)
	os.write_file(stray, 'summary: Overflow\n')!
	recover_advisory(report, draft)
	assert !os.exists(stray) && os.read_file(advisory_path(report))! == 'summary: Overflow\n'
	second_draft := checkout_advisory_fallback(session)
	os.write_file(stray, 'other\n')!
	recover_advisory(report, second_draft)
	assert os.exists(stray) && os.read_file(advisory_path(report))! == 'summary: Overflow\n'
}

fn test_report_work_sort_and_saved_results_filter() {
	rows := [
		['a', 'low', 'A', 'a', '', '', '', '', '2026-02-01', '', 'similar'],
		['b', 'high', 'B', 'b', '', '', '', '', '2026-01-01', '', ''],
		['c', 'critical', 'C', 'c', '', '', '', '', '2026-03-01', 'confirmed', ''],
	]
	mut list := TuiList{}
	list.rebuild(rows, [], AdvisoryLinks{}, 4)
	for mode, expected in {'recent': [2, 0, 1], 'priority': [1, 0, 2], '': [0, 1, 2]} {
		list.sort_mode = mode
		list.prepare_work(rows, [], AdvisoryLinks{})
		list.filter(rows, '', 'all')
		assert list.visible == expected
	}
	list.filter(rows, 'is:open', 'all')
	assert list.visible == [0, 1]
	list.filter(rows, 'has:similar', 'all')
	assert list.visible == [0]
}
