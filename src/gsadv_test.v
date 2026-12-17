module main

import gsadv { Credit, Vulnerability }
import term
import encoding.utf8.east_asian

fn test_git_change_indicators() {
	assert gsadv.git_changes('') == 'clean'
	assert gsadv.git_changes(' M tracked\x00') == 'unstaged'
	assert gsadv.git_changes('M  tracked\x00') == 'staged'
	assert gsadv.git_changes('MM tracked\x00?? new file\x00') == 'unstaged, staged, untracked'
	assert gsadv.git_changes(' D deleted\x00') == 'unstaged'
	assert gsadv.git_changes('A  added\x00') == 'staged'
	assert gsadv.git_changes('UU conflict\x00') == 'conflicts'
	assert gsadv.git_changes('!! ignored\x00') == 'clean'
	// The old path of a rename is not a second status record.
	assert gsadv.git_changes('R  new name\x00?? old name\x00') == 'staged'
	assert gsadv.git_changes('RM renamed\x00UU old\x00?? new\n M filename\x00') == 'unstaged, staged, untracked'
	assert gsadv.git_changes(' M tracked\n?? filename\x00') == 'unstaged'
}

fn test_commit_severity_from_tagged_subjects() {
	cases := {
		'Fix null deref crash when parsing unnamed pdb globals ##crash': 'low'
		'Fix NULL deref in ~?ea on empty output ##crash': 'low'
		'Fix PEF overlapping import name leaks ##crash': 'low'
		'Fix UAF of cached BP/SP alias names in fcn_scan after asm.bits switches ##crash': 'high'
		'Fix use-after-free of current_code_attr in the Java StackMapTable parser ##crash': 'high'
		'Fix leak and double free in dietline clipboard ##crash': 'high'
		'Fix type confusion and null derefs in the pyc disassembler ##crash': 'high'
		'Fix type confussion in tlj/tllj commands ##crash': 'high'
		'Fix z80 assembler oobread oobwrite bugs ##crash': 'high'
		'Fix stack buffer overflow in the z80 assembler db and ds directives ##crash': 'high'
		'Fix heap overflows in asm.sub.tail and asm.sub.reg substitutions ##crash': 'high'
		'Fix heap oobread in radiff2 -i z in lua strings with embedded nulls ##crash': 'medium'
		'Fix stack out-of-bounds read in the HFS catalog key compare ##crash': 'medium'
		'Fix heap OOBreads and infinite loops in SFS ##crash': 'medium'
		'Fix buffer under-reads on empty macro, search and att2intel input ##crash': 'medium'
		'Fix integer overflows in io_dsc slide info table sizes ##crash': 'medium'
		'Fix stack exhaustion on cyclic PDB type references ##crash': 'medium'
		'Fix divby0 in JFS ##crash': 'medium'
		'Fix command injection in iddlg via global symbol names ##crash': 'critical'
		'Fix UAF and cmdinj in fs.r2, add RCoreBind.cfgSet ##crash': 'critical'
		'Prevent wwwdir sandbox escape, harden on windows ##crash': 'critical'
		'Fix shell injection in curl headers ##crash': 'critical'
		'Validate PDB stream pages before reading ##crash': ''
		'Update nullable metadata ##security': ''
		'Fix UAF ##vulnerability': 'high'
		'Fix sandbox bypass ##sandbox': 'critical'
		'Update ##sandbox bypass documentation': ''
		'##crash ##security ##vulnerability ##sandbox': ''
		'': ''
	}
	for subject, expected in cases {
		assert gsadv.commit_severity(subject) == expected, subject
	}
}

fn test_severity_circles_in_lists() {
	c := ['abcdef1234567890', '2026-11-09', 'Fix UAF ##crash']
	mut a := ['GHSA-test', 'draft', '-', 'low', 'Test advisory', 'abcdef1234']
	assert commit_row(c, []string{}, 80).starts_with('🟠 abcdef1234 ')
	assert commit_row(c, a, 80).starts_with('🟢 abcdef1234 ')
	for severity, icon in {'critical': '🔴', 'high': '🟠', 'medium': '🟡', 'moderate': '🟡',
		'low': '🟢', '-': '⚪', '': '⚪'} {
		a[3] = severity
		assert row(a, 80).starts_with('${icon} GHSA-test ')
	}
	a[3] = '-'
	assert commit_row(c, a, 80).starts_with('🟠 abcdef1234 ')
	assert commit_row(['abcdef1234567890', '2026-11-09', 'Validate PDB streams ##crash'],
		[]string{}, 80).starts_with('⚪ ')
	assert row(['error:', 'unavailable'], 80) == 'error: unavailable'
	assert commit_row(['error:', 'unavailable'], []string{}, 80) == 'error: unavailable'
	// Reserve two terminal columns for each circle and one for its following space.
	long := 'A'.repeat(100)
	assert east_asian.display_width(term.strip_ansi(commit_row([c[0], c[1], long], a, 80)), 1) == 79
	a[4] = long
	assert east_asian.display_width(term.strip_ansi(row(a, 80)), 1) == 79
}

fn test_advisory_changes_compare_saved_fields() ! {
	a := gsadv.parse_advisory('summary: Test\nseverity: high\ncvss: CVSS:3.1/AV:N/AC:L/PR:N/UI:N/S:U/C:H/I:H/A:H\ncwe: CWE-787, CWE-125\ncredits: Alice:finder, Bob:reporter\npackage: one\necosystem: other\naffected: < 2\npatched: 2\nfunctions:\npackage: two\n---\nDetails\n')!
	mut b := a
	b.cwe_ids = a.cwe_ids.reverse()
	b.credits = [Credit{'bob', 'reporter'}, Credit{'alice', 'finder'}]
	b.vulnerabilities = a.vulnerabilities.reverse()
	assert gsadv.advisory_changes(a, b) == []string{}
	b.summary = 'Different'
	b.description = 'Changed body'
	b.cvss_vector_string = ''
	b.severity = 'low'
	b.cwe_ids = []string{}
	b.credits = []Credit{}
	b.vulnerabilities = []Vulnerability{}
	assert gsadv.advisory_changes(a, b) == ['summary', 'description', 'severity', 'cvss', 'cwe', 'credits',
		'vulnerabilities']
}

fn test_functions_are_rejected() {
	if _ := gsadv.parse_advisory('summary: Test\npackage: one\nfunctions: foo\n---\nDetails\n') {
		assert false
	}
}

fn test_advisory_sources() ! {
	commit := gsadv.source('owner/repo', 'abc1234')!
	assert commit.kind == 'commit'
	assert commit.url == 'https://github.com/owner/repo/commit/abc1234'
	assert gsadv.source('', commit.url)!.ref == 'abc1234'
	issue := gsadv.source('', 'https://github.com/owner/repo/issues/123/?q=test#issuecomment-1')!
	assert issue.repo == 'owner/repo'
	assert issue.kind == 'issues'
	assert issue.ref == '123'
	assert issue.url == 'https://github.com/owner/repo/issues/123'
	pr := gsadv.source('OWNER/REPO', 'https://github.com/owner/repo/pull/456')!
	assert pr.kind == 'pull'
	assert pr.ref == '456'
}

fn test_reject_invalid_sources() {
	for input in ['', 'https://example.com/owner/repo/issues/1', 'http://github.com/owner/repo/issues/1',
		'https://github.com/owner/repo', 'https://github.com/owner/repo/issues/0',
		'https://github.com/owner/repo/issues/-1', 'https://github.com/owner/repo/pull/nope',
		'https://github.com/owner/repo/commit/not-a-sha', 'https://github.com/owner/../issues/1',
		'https://github.com/me/another/issues/1', 'https://user@github.com/owner/repo/issues/1'] {
		if s := gsadv.source('owner/repo', input) {
			assert false, 'unexpected source: ${s}'
		}
	}
}

// Linear reference implementation for checking the indexed lookup.
fn adv_of(advs [][]string, input string) int {
	for i, a in advs {
		if input.starts_with('https://') {
			if a.len > 6 && a[6].split(',').any(it.to_lower() == input.to_lower()) { return i }
		} else if a.len > 5 && a[5].split(',').any(it != '' && input.starts_with(it)) { return i }
	}
	return -1
}

fn test_source_advisory_links() {
	advs := [
		['GHSA-one', 'draft', '-', 'high', 'First', 'abcdef1234',
			'https://github.com/owner/repo/issues/123,https://github.com/owner/repo/pull/456'],
		['GHSA-two', 'published', '-', 'low', 'Second', '', 'https://github.com/owner/repo/issues/12'],
	]
	assert adv_of(advs, 'abcdef1234567890') == 0
	assert adv_of(advs, 'https://github.com/owner/repo/issues/123') == 0
	assert adv_of(advs, 'https://github.com/OWNER/REPO/pull/456') == 0
	assert adv_of(advs, 'https://github.com/owner/repo/issues/12') == 1
	assert adv_of(advs, 'https://github.com/owner/repo/issues/1') == -1
	assert adv_of(advs, 'https://github.com/owner/repo/issues/1234') == -1
	assert adv_of(advs, 'https://github.com/other/repo/issues/123') == -1
	assert adv_of([['error:', 'unavailable']], 'https://github.com/owner/repo/issues/123') == -1
	assert adv_of(advs, '') == -1
}

fn test_indexed_advisory_links_preserve_first_match() {
	advs := [
		['GHSA-one', 'draft', '-', 'high', 'First', 'abcdef123456,1234567890', 'https://github.com/owner/repo/issues/12'],
		['GHSA-two', 'published', '-', 'low', 'Second', 'abcdef1234', 'https://github.com/OWNER/REPO/issues/12'],
		['error:', 'unavailable'],
	]
	links := advisory_links(advs)
	// First advisory wins, even when another reference has a shorter prefix.
	assert links.find('abcdef1234567890') == 0
	assert links.find('abcdef1234abcd') == 1
	for input in ['abcdef1234567890', 'abcdef1234abcd', '123456789000', '', 'deadbeef',
		'https://github.com/OWNER/repo/issues/12', 'https://github.com/owner/repo/issues/123',
		'https://github.com/other/repo/issues/12'] {
		assert links.find(input) == adv_of(advs, input)
	}
}

fn test_work_links_across_reports_commits_and_advisories() {
	id := 'ANT-2026-ABCDEFGH'
	advs := [['A', 'draft', '-', 'high', 'First', id],
		['B', 'published', '-', 'low', 'Second', 'abcdef1234,abcdef1234']]
	history := [['abcdef1234567890', '', 'Fix ##crash', '', id], ['1234567890', '', 'Other']]
	entries := [advs, history, [][]string{}, [][]string{}, [['path', 'high', 'UAF', id]]]
	mut links := advisory_links(advs)
	links.index_commits(history)
	assert links.targets(1, 0, entries) == [WorkTarget{0, 1}, WorkTarget{0, 0}, WorkTarget{4, 0}]
	assert links.targets(0, 1, entries) == [WorkTarget{1, 0}, WorkTarget{4, 0}]
	assert links.targets(4, 0, entries) == [WorkTarget{0, 0}, WorkTarget{0, 1}, WorkTarget{1, 0}]
	links.index_commits([])
	assert links.targets(0, 1, entries).len == 0
}
