module gsadv

import os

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
	report := parse_report(sample_report)
	assert [report.severity, report.kind, report.id, report.title, report.location, report.cwe] == ['high', 'UAF', 'ANT-2026-ABCDEFGH', 'Use after free in r_bin_close',
		'libr/bin/bin.c:42  in r_bin_close()', 'CWE-416']
	bug := parse_report('```\nANT-2026-X  [NOT SECURITY: ordinary bug]\nCrash on empty file\nLocation: a.c:1\n```\nan integer underflow here')
	assert bug.severity == 'bug'
	assert bug.kind == 'CRASH'
	assert parse_report('```\nANT-2026-X  [NOT SECURITY: ordinary bug]\nWrong size\n```\nan integer underflow here').kind == 'INT-UNDERFLOW'
	assert parse_report('```\nANT-2026-X  [low]  CWE-9999  dos\nSlow thing\n```\n').kind == 'DOS'
	plain := parse_report('# Plain title\n\ntext')
	assert [plain.severity, plain.kind, plain.id, plain.title] == ['-', '-', '', 'Plain title']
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
	assert rows.map(it.id) == ['ANT-2', 'ANT-1']
	assert rows.map(it.group) == ['.', 'wave1']
	assert find_reports(base, '').len == 3
	assert find_reports(base, 'wave1/Attic').len == 2
	assert find_reports(os.join_path(base, 'missing'), 'Attic').len == 0
	updates := chan []Report{cap: 4}
	progress := fn [updates] (_ int, batch []Report) bool {
		return updates.try_push(batch) == .success
	}
	assert find_reports(base, 'Attic', progress: progress) == rows
	mut first := []Report{}
	for updates.try_pop(mut first) == .success && first.len == 0 {}
	assert first.len == 1 && first[0] in rows
}
