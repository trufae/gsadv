module gsadv

import os
import time

pub struct Report {
pub:
	id string
	title string
	path string
	severity string
	kind string
	location string
	cwe string
	group string
	state string
	date string @[skip]
	similar bool @[skip]
	offloaded bool @[skip]
}

// Findings start with a fenced header:
//   BUG-0067  [high]  CWE-416  memory-safety
//   Title
//   Location: file.c:123  in func()
const report_cwe_types = {
	'CWE-416':  'UAF'
	'CWE-415':  'DOUBLE-FREE'
	'CWE-590':  'BAD-FREE'
	'CWE-121':  'STACK-OVF'
	'CWE-122':  'HEAP-OVF'
	'CWE-124':  'UNDERWRITE'
	'CWE-787':  'OOB-WRITE'
	'CWE-125':  'OOB-READ'
	'CWE-126':  'OOB-READ'
	'CWE-127':  'OOB-READ'
	'CWE-129':  'BAD-INDEX'
	'CWE-190':  'INT-OVF'
	'CWE-191':  'INT-UNDERFLOW'
	'CWE-195':  'INT-SIGN'
	'CWE-681':  'INT-CONV'
	'CWE-476':  'NULL-DEREF'
	'CWE-822':  'BAD-PTR'
	'CWE-824':  'BAD-PTR'
	'CWE-843':  'TYPE-CONFUSION'
	'CWE-134':  'FMT-STRING'
	'CWE-77':   'CMD-INJ'
	'CWE-78':   'CMD-INJ'
	'CWE-94':   'CODE-INJ'
	'CWE-89':   'SQL-INJ'
	'CWE-74':   'ESC-INJ'
	'CWE-79':   'XSS'
	'CWE-93':   'CRLF-INJ'
	'CWE-116':  'ESC-INJ'
	'CWE-117':  'LOG-INJ'
	'CWE-150':  'ESC-INJ'
	'CWE-400':  'HANG'
	'CWE-407':  'QUADRATIC'
	'CWE-606':  'HANG'
	'CWE-833':  'DEADLOCK'
	'CWE-834':  'HANG'
	'CWE-835':  'INF-LOOP'
	'CWE-674':  'RECURSION'
	'CWE-405':  'OOM'
	'CWE-409':  'OOM'
	'CWE-770':  'OOM'
	'CWE-789':  'OOM'
	'CWE-1284': 'OOM'
	'CWE-401':  'MEMLEAK'
	'CWE-457':  'UNINIT'
	'CWE-908':  'UNINIT'
	'CWE-200':  'INFO-LEAK'
	'CWE-22':   'PATH'
	'CWE-59':   'SYMLINK'
	'CWE-73':   'PATH'
	'CWE-377':  'TMPFILE'
	'CWE-362':  'RACE'
	'CWE-693':  'SANDBOX'
	'CWE-862':  'SANDBOX'
	'CWE-863':  'SANDBOX'
}

// Most specific phrases first; used when a report has no known CWE.
const report_keywords = [
	['use-after-free', 'UAF'],
	['use after free', 'UAF'],
	['double free', 'DOUBLE-FREE'],
	['double-free', 'DOUBLE-FREE'],
	['over-read', 'OOB-READ'],
	['overread', 'OOB-READ'],
	['stack-buffer-overflow', 'STACK-OVF'],
	['stack buffer overflow', 'STACK-OVF'],
	['heap-buffer-overflow', 'HEAP-OVF'],
	['heap buffer overflow', 'HEAP-OVF'],
	['heap overflow', 'HEAP-OVF'],
	['integer underflow', 'INT-UNDERFLOW'],
	['underflow', 'INT-UNDERFLOW'],
	['integer overflow', 'INT-OVF'],
	['null pointer', 'NULL-DEREF'],
	['null dereference', 'NULL-DEREF'],
	['null deref', 'NULL-DEREF'],
	['out-of-bounds write', 'OOB-WRITE'],
	['out-of-bounds read', 'OOB-READ'],
	['out of bounds', 'OOB-READ'],
	['uninitialized', 'UNINIT'],
	['memory leak', 'MEMLEAK'],
	['infinite loop', 'INF-LOOP'],
	['recursion', 'RECURSION'],
	['quadratic', 'QUADRATIC'],
	['hang', 'HANG'],
	['command injection', 'CMD-INJ'],
	['path traversal', 'PATH'],
	['symlink', 'SYMLINK'],
	['sandbox', 'SANDBOX'],
	['race', 'RACE'],
	['assert', 'ASSERT'],
	['crash', 'CRASH'],
	['leak', 'LEAK'],
]

// Match at word starts, so hang matches hangs but not changes; punctuation counts as a space.
fn report_keyword_type(text string) string {
	words := ' ' + text.to_lower().bytes().map(if it.is_alnum() { it } else { u8(` `) }).bytestr()
	for k in report_keywords {
		phrase := k[0].replace('-', ' ')
		if words.contains(' ${phrase}') { return k[1] }
	}
	return ''
}

// parse_report reads the fenced header or falls back to the first heading.
pub fn parse_report(text string) Report {
	lines := text.split_into_lines().map(it.trim_space())
	mut severity, mut cwe, mut class, mut id, mut title, mut location := '-', '', '', '', '', ''
	for i, line in lines {
		if line == '' || line.starts_with('`') || line.starts_with('====') { continue }
		fields := line.fields()
		if id == '' && fields.len >= 2 && fields[1].starts_with('[') && line.contains(']') {
			id = fields[0]
			tag := line.find_between('[', ']').to_lower()
			severity = if tag.starts_with('not security') { 'bug' } else { tag }
			rest := line.all_after(']').fields()
			cwe = rest.filter(it.starts_with('CWE-'))[0] or { '' }
			class = rest.filter(!it.starts_with('CWE-'))[0] or { '' }
			for next in lines[i + 1..] {
				if next.starts_with('Location:') {
					location = next.all_after('Location:').trim_space()
					break
				}
				if title == '' && next != '' && !next.starts_with('====') && !next.starts_with('`') { title = next }
			}
			break
		}
		// No header: fall back to the first non-fence line.
		title = line.trim_left('#').trim_space()
		break
	}
	mut typ := report_cwe_types[cwe] or { report_keyword_type(title) }
	if typ == '' && (severity == 'bug' || class == '') { typ = report_keyword_type(text) }
	if typ == '' { typ = class.to_upper() }
	return Report{
		severity: severity
		kind: if typ == '' { '-' } else { typ }
		id: id
		title: title
		location: location
		cwe: cwe
	}
}

pub type ReportProgress = fn (int, []Report) bool

@[params]
pub struct ReportScanOptions {
pub:
	keyword string
	progress ?ReportProgress
	read_offloaded bool
}

struct ReportScan {
	base string
	attic string
	filename string = 'REPORT.md'
	progress ?ReportProgress
mut:
	rows []Report
	follow_ups []FollowUp
	dirs int
	published int
	last_update time.Time
}

fn (mut scan ReportScan) publish(first_report bool) {
	if progress := scan.progress {
		if !first_report && time.since(scan.last_update) < 200 * time.millisecond { return }
		if progress(scan.dirs, scan.rows[scan.published..].clone()) {
			scan.published = scan.rows.len
		}
		scan.last_update = time.now()
	}
}

// A project can hold any number of unrelated directories, so reports must be near its root,
// e.g. fixes/Attic/BUG-0067. A dedicated reports directory is searched in full.
fn report_depth(base string) int {
	return if base == os.norm_path(project_root()) { 3 } else { max_int }
}

// Levels is how many directory levels below dir to search. A finding's own subdirectories
// hold patches and reproducers, never other findings.
fn (mut scan ReportScan) walk(dir string, levels int) {
	scan.dirs++
	scan.publish(false)
	mut names := os.ls(dir) or { return }
	if scan.filename == 'RESULT.md' { names.sort() }
	descend := levels > 0 && (dir == scan.base || 'REPORT.md' !in names)
	for name in names {
		path := os.join_path(dir, name)
		if name.starts_with('.') && os.is_dir(path) { continue }
		info := os.stat(path) or { continue }
		kind := info.get_filetype()
		if kind == .directory {
			if !descend { continue }
			// Symlinked directories could loop; the attic matches a name or a path below base.
			if os.is_link(path) { continue }
			if scan.attic != '' && (name == scan.attic || path.trim_string_left(scan.base).trim_left('/') == scan.attic) { continue }
			scan.walk(path, levels - 1)
		} else if name == scan.filename && kind == .regular {
			if name == 'RESULT.md' {
				if os.is_link(path) || report_file_offloaded(path) { continue }
				scan.follow_ups << follow_ups(path, scan.base, os.read_file(path) or { continue })
				continue
			}
			// The group is the directory above the finding's own, e.g. wave1.
			rel := os.dir(path).trim_string_left(scan.base).trim_left('/')
			group := if rel.contains('/') { os.dir(rel) } else { '.' }
			activity, state, similar := report_activity(path, info.mtime)
			entry := Report{
				path: path
				severity: '-'
				kind: '-'
				id: os.file_name(os.dir(path))
				group: group
				date: activity
				state: state
				similar: similar
				offloaded: report_file_offloaded(path)
			}
			scan.rows << if entry.offloaded { entry } else { read_report_entry(entry) }
			scan.publish(scan.rows.len == 1)
		}
	}
}

pub fn report_file_offloaded(path string) bool {
	$if macos {
		// SF_DATALESS from <sys/stat.h> is hidden in the compiler's POSIX mode.
		flag := u32(0x40000000)
		mut info := C.stat{}
		return unsafe { C.stat(&char(path.str), &info) } == 0 && (info.st_flags & flag) != 0
	} $else {
		return false
	}
}

pub fn (entry Report) with_contents(text string) Report {
	r := parse_report(text)
	return Report{
		...r
		id: if r.id != '' { r.id } else { entry.id }
		path: entry.path
		group: entry.group
		date: entry.date
		state: entry.state
		similar: entry.similar
	}
}

fn read_report_entry(entry Report) Report {
	text := os.read_file(entry.path) or { return entry }
	return entry.with_contents(text)
}

fn read_offloaded_reports(mut rows []Report) {
	mut pending := []int{}
	for index, entry in rows {
		if entry.offloaded { pending << index }
	}
	batch_size := 8
	for start := 0; start < pending.len; start += batch_size {
		end := int_min(start + batch_size, pending.len)
		mut reads := []thread Report{cap: end - start}
		for index in start .. end {
			reads << spawn read_report_entry(rows[pending[index]])
		}
		for offset, entry in reads.wait() {
			rows[pending[start + offset]] = entry
		}
	}
}

pub fn report_rank(severity string) int {
	return match severity {
		'critical' { 0 }
		'high' { 1 }
		'medium' { 2 }
		'low' { 3 }
		'bug' { 5 }
		else { 4 }
	}
}

fn (report Report) matches_keyword(needle string) bool {
	return [report.path, report.severity, report.kind, report.id, report.title, report.location,
		report.cwe, report.group, report.date, report.state, if report.similar { 'similar' } else { '' },
		if report.offloaded { 'offloaded' } else { '' }].join(' ').to_lower().contains(needle)
}

// Progress receives incremental discovery batches. Only the final snapshot is
// filtered, sorted and optionally populated with downloaded contents.
pub fn find_reports(base string, attic string, options ReportScanOptions) []Report {
	if !os.is_dir(base) { return []Report{} }
	mut scan := ReportScan{base: os.norm_path(base), attic: attic.trim('/'),
		progress: options.progress, last_update: time.now()}
	scan.walk(scan.base, report_depth(scan.base))
	if options.read_offloaded { read_offloaded_reports(mut scan.rows) }
	needle := options.keyword.trim_space().to_lower()
	if needle != '' { scan.rows = scan.rows.filter(it.matches_keyword(needle)) }
	scan.rows.sort_with_compare(fn (a &Report, b &Report) int {
		ra, rb := report_rank(a.severity), report_rank(b.severity)
		if ra != rb { return ra - rb }
		return compare_strings(a.path, b.path)
	})
	return scan.rows
}

pub fn is_report(path string) bool {
	return os.file_name(path) == 'REPORT.md' && os.is_file(path)
}

pub fn similar_path(report string) string {
	return os.join_path(os.dir(report), 'SIMILAR.md')
}

fn C.kill(pid int, sig int) int
fn C.OpenProcess(access u32, inherit bool, pid u32) voidptr

pub fn process_alive(pid int) bool {
	if pid <= 0 { return false }
	$if windows {
		handle := C.OpenProcess(C.SYNCHRONIZE, false, u32(pid))
		if handle == 0 { return false }
		defer { C.CloseHandle(handle) }
		return C.WaitForSingleObject(handle, 0) == C.WAIT_TIMEOUT
	} $else {
		return C.kill(pid, 0) == 0
	}
}

pub fn wip_path(report string) string {
	return os.join_path(os.dir(report), 'WIP.txt')
}

// A WIP.txt whose process is gone on this host belongs to a failed or interrupted run.
fn wip_alive(path string) bool {
	mut file := os.open(path) or { return false }
	defer { file.close() }
	mut buf := []u8{len: 256}
	n := file.read(mut buf) or { return false }
	mut fields := map[string]string{}
	for field in buf[..n].bytestr().all_before('\n').fields() {
		if field.contains('=') { fields[field.all_before('=')] = field.all_after_first('=') }
	}
	host := fields['host'] or { '' }
	if host != '' && host != (os.hostname() or { '' }) { return true }
	pid := (fields['pid'] or { '0' }).int()
	return process_alive(pid)
}

// Scan companion files once for both the status badges and recent-work sort.
pub fn report_activity(report string, modified i64) (string, string, bool) {
	mut latest := modified
	mut labels := []string{cap: 3}
	mut similar := false
	for path in [wip_path(report), result_path(report), advisory_path(report), similar_path(report)] {
		info := os.stat(path) or { continue }
		if info.get_filetype() != .regular { continue }
		if info.mtime > latest { latest = info.mtime }
		match os.file_name(path) {
			'WIP.txt' {
				if !report_file_offloaded(path) { labels << if wip_alive(path) { 'working' } else { 'stopped' } }
			}
			'RESULT.md' {
				result := report_result(path)
				if result != '' { labels << result }
			}
			'ADVISORY.md' { labels << 'advisory' }
			'SIMILAR.md' { similar = true }
			else {}
		}
	}
	return time.unix(latest).format_ss(), labels.join(' '), similar
}

pub fn report_solved(state string, mark string) bool {
	// A verdict can coexist with activity and draft labels. A finished
	// run without a verdict ("done") still needs review.
	return mark in ['fixed', 'invalid'] || state.fields().any(it in ['confirmed', 'fixed-old', 'false-pos'])
}

pub fn advisory_path(report string) string {
	return os.join_path(os.dir(report), 'ADVISORY.md')
}

// Supporting files next to the report (reproducers, patches, notes) for the fix prompt;
// gsadv's own state files are left out. Directories end with a slash.
pub fn report_files(report string) string {
	dir := os.dir(report)
	mut names := []string{}
	for name in os.ls(dir) or { [] } {
		if name in ['REPORT.md', 'WIP.txt', 'RESULT.md'] { continue }
		names << if os.is_dir(os.join_path(dir, name)) { name + '/' } else { name }
	}
	names.sort()
	return if names.len == 0 { 'none' } else { names.join(', ') }
}

const finding_ack = 'OSS-SCAN - '

// Finding IDs have no fixed prefix. The digit and the dash tell them apart from words and
// commit hashes, and the character set keeps them safe in branch names.
pub fn is_finding_id(id string) bool {
	return id != '' && id[0].is_alnum() && id[id.len - 1].is_alnum() && !id.contains('..')
		&& !id.ends_with('.lock') && id.contains('-') && id.bytes().any(it.is_digit())
		&& id.bytes().all(is_finding_id_char(it))
}

fn is_finding_id_char(c u8) bool {
	return c.is_alnum() || c in [`-`, `_`, `.`]
}

// Finding IDs acknowledged in text, e.g. in "* OSS-SCAN - BUG-0067". They need no local report.
fn acknowledged_findings(text string) []string {
	mut ids := []string{}
	for part in text.split(finding_ack)[1..] {
		mut end := 0
		for end < part.len && is_finding_id_char(part[end]) { end++ }
		id := part[..end].trim_right('-_.')
		if is_finding_id(id) && id !in ids { ids << id }
	}
	return ids
}

// The first finding text refers to: an acknowledgement, or the name of a directory in
// findings, which maps the directories holding a REPORT.md by name.
pub fn finding_id(text string, findings map[string]string) string {
	if id := acknowledged_findings(text)[0] { return id }
	mut start := 0
	for i in 0 .. text.len + 1 {
		if i < text.len && is_finding_id_char(text[i]) { continue }
		id := text[start..i].trim('-_.')
		if id in findings && is_finding_id(id) { return id }
		start = i + 1
	}
	return ''
}

// Directories with a REPORT.md below base by name, including the attic where fixed findings go.
pub fn finding_dirs(base string) map[string]string {
	mut dirs := map[string]string{}
	add_finding_dirs(base, report_depth(os.norm_path(base)), mut dirs)
	return dirs
}

fn add_finding_dirs(dir string, levels int, mut dirs map[string]string) {
	for name in os.ls(dir) or { return } {
		path := os.join_path(dir, name)
		if name.starts_with('.') || !os.is_dir(path) || os.is_link(path) { continue }
		if os.is_file(os.join_path(path, 'REPORT.md')) {
			if name !in dirs { dirs[name] = path }
		} else if levels > 1 {
			add_finding_dirs(path, levels - 1, mut dirs)
		}
	}
}

// The ADVISORY.md of the finding a fix commit message references, or '' when there is none.
pub fn commit_advisory(commit string) string {
	r := os.exec(['git', 'log', '-1', '--format=%B', '--no-show-signature', commit, '--'])
	if r.exit_code != 0 { return '' }
	findings := finding_dirs(reports_base())
	dir := findings[finding_id(r.output, findings)] or { return '' }
	path := os.join_path(dir, 'ADVISORY.md')
	return if os.is_file(path) { path } else { '' }
}

pub fn result_path(report string) string {
	return os.join_path(os.dir(report), 'RESULT.md')
}

// Short label for the verdict in RESULT.md; empty when no fix has run.
fn report_result(path string) string {
	if report_file_offloaded(path) { return 'done' }
	text := os.read_file(path) or { return '' }
	verdict, _ := fix_verdict(text)
	return match verdict {
		'confirmed' { 'confirmed' }
		'false positive' { 'false-pos' }
		'already fixed' { 'fixed-old' }
		'inconclusive' { 'unclear' }
		else { 'done' }
	}
}

// Without an antfind setting or the default directory, look near the project root.
pub fn reports_base() string {
	dir := project_setting('antfind')
	if setting('ANTFIND') == none && !os.is_dir(os.join_path(project_root(), dir)) { return project_root() }
	return if os.is_abs_path(dir) { dir } else { os.join_path(project_root(), dir) }
}

// Move the finding's directory into the attic next to it (wave1/X -> wave1/Attic/X),
// or below base when attic is a path such as wave1/Attic.
pub fn move_to_attic(path string, base string, attic string) !string {
	name := attic.trim('/')
	if name == '' { return error('the attic setting is empty') }
	dir := os.dir(path)
	if dir.trim_right('/') == base.trim_right('/') { return error('${path} is not in a finding directory') }
	parent := if name.contains('/') { os.join_path(base, name) } else { os.join_path(os.dir(dir), name) }
	dest := os.join_path(parent, os.file_name(dir))
	if os.exists(dest) { return error('${dest} already exists') }
	os.mkdir_all(parent)!
	os.rename(dir, dest)!
	return dest
}

pub fn report_id(path string) string {
	header := parse_report(os.read_file(path) or { '' }).id
	return if header != '' { header } else { os.file_name(os.dir(path)) }
}

// The fix prompt asks for leading Verdict: and Reason: lines; tolerate Markdown around them.
pub fn fix_verdict(reply string) (string, string) {
	mut verdict, mut reason := '', ''
	for line in reply.split_into_lines() {
		t := line.trim_space().trim('*_`#> ')
		field := t.all_before(':').trim('*_` ').to_lower()
		value := t.all_after_first(':').trim('*_` ')
		if verdict == '' && field == 'verdict' {
			v := value.to_lower().replace('-', ' ')
			verdict = ['confirmed', 'false positive', 'already fixed', 'inconclusive'].filter(v.starts_with(it))[0] or { '' }
		} else if reason == '' && field == 'reason' {
			reason = value
		}
		if verdict != '' && reason != '' { break }
	}
	return verdict, reason
}
