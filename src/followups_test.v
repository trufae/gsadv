module main

import gsadv { Mark }
import os

fn test_parse_follow_ups_from_sections_and_inline_fields() {
	result := '# Result\n\nNo other variants were left unfixed.\n\n' +
		'```md\n## Left unfixed\n- Example in a code block\n```\n\n' +
		'## LEFT UNFIXED (separate issues)\n\nReview these independently:\n\n' +
		'- Keep `format()` stable\n  when the name is empty.\n  - Cover empty labels too.\n' +
		'- [x] Already resolved.\n- [ ] Preserve the ordering.\n\n' +
		'## Commit\n- Ignore this bullet.\n\n' +
		'**Left unfixed:** Retain the original label.\n\n' +
		'**Related findings:**\n- Ignore this bullet too.\n\n' +
		'**Left unfixed (separate findings):**\n1. Keep empty rows.\n2. Skip empty lines.\n\n' +
		'### Left unfixed / related\n\nKeep the saved settings.\n'
	assert gsadv.parse_follow_ups(result) == ['Keep `format()` stable\nwhen the name is empty.\n- Cover empty labels too.',
		'Preserve the ordering.', 'Retain the original label.', 'Keep empty rows.', 'Skip empty lines.',
		'Keep the saved settings.']
	assert gsadv.parse_follow_ups('## Left unfixed\n\n**Tests:** Ran the suite.\n') == []
	assert gsadv.parse_follow_ups('No problems were left unfixed.\n') == []
	assert gsadv.parse_follow_ups('**Left unfixed:** None.\n') == []
}

fn test_follow_up_scan_keeps_separate_marks_and_skips_attic() ! {
	base := gsadv.create_temp_dir('gsadv-follow-ups-')!
	defer { os.rmdir_all(base) or {} }
	for dir in ['wave/A', 'wave/Attic/B'] {
		os.mkdir_all(os.join_path(base, dir))!
		os.write_file(os.join_path(base, dir, 'RESULT.md'), '## Left unfixed\n- First\n- Second\n')!
	}
	rows := gsadv.find_follow_ups(base, 'wave/Attic')
	assert rows.map(it.finding) == ['A', 'A']
	assert rows.map(it.text) == ['First', 'Second']
	assert gsadv.find_follow_ups(base, '').len == 4
	path := rows[0].path
	os.write_file(path, '## Left unfixed\n- New first row\n- First\n- Second\n')!
	updated := gsadv.find_follow_ups(base, 'Attic').map(follow_up_record(it))
	assert updated[1][0] == rows[0].target
	assert updated[2][0] == rows[1].target
	mut list := TuiList{}
	list.rebuild(updated, [], TuiLinks{}, tui_follow_ups)
	list.mark(updated, {rows[1].target: Mark{kind: 'fixed'}}, tui_follow_ups)
	list.filter(updated, '', 'open')
	assert list.visible == [0, 1]
	list.filter(updated, '', 'fixed')
	assert list.visible == [2]
}
