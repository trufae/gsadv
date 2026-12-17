module gsadv

import os

// unified diff of the whole text, preceded by free text notes
pub fn review_diff(notes string, a string, b string) !string {
	dir := create_temp_dir('gsadv-diff-')!
	defer { os.rmdir_all(dir) or {} }
	fa := os.join_path(dir, 'original')
	fb := os.join_path(dir, 'review')
	os.write_file(fa, a)!
	os.write_file(fb, b)!
	d := os.exec(['diff', '-U', '99999', '-L', 'advisory', '-L', 'review', fa, fb])
	if d.exit_code == 0 { return '' }
	if d.exit_code != 1 { return error('could not generate review diff: ${d.output}') }
	return notes.split_into_lines().map('  ' + it).join('\n') + '\n\n' + d.output
}

// rebuilds the text from an edited full-context diff: removed '+' lines are not added,
// removed '-' lines keep the original line, edited
// context lines replace it, everything before the first @@ is ignored
pub fn apply_review_diff(orig string, patch string) !string {
	src := orig.split_into_lines()
	mut out := []string{}
	mut add := []string{} // '+' lines go after the kept originals they replace
	mut i := 0
	mut body := false
	for line, l in patch.split_into_lines() {
		if !body || l == '\\ No newline at end of file' {
			if !body && l.starts_with('@@') {
				range := l.split(' ')
				old := if src.len == 0 {
					'-0,0'
				} else if src.len == 1 {
					'-1'
				} else {
					'-1,${src.len}'
				}
				if range.len < 4 || range[1] != old || range[3] != '@@' {
					return error('line ${line + 1}: expected a full-context diff of the original advisory')
				}
			}
			body = body || l.starts_with('@@')
			continue
		}
		if l == '' || l[0] !in [u8(`+`), `-`, ` `] {
			return error('line ${line + 1}: expected a diff line starting with +, - or a space')
		}
		if l.starts_with('+') {
			add << l[1..]
			continue
		}
		t := l#[1..]
		j := src#[i..].index(t)
		if i >= src.len || (l.starts_with('-') && j < 0) {
			return error('line ${line + 1}: original line not found: ${t}')
		}
		if j > 0 {
			out << src[i..i + j] // their '-' lines were removed
			i += j
		}
		out << add
		add.clear()
		if !l.starts_with('-') {
			out << t // context, or an edited context line replacing src[i]
		}
		i++
	}
	if !body { return error('missing @@ diff header') }
	out << src#[i..]
	out << add
	return out.join('\n') + '\n'
}
