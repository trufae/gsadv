module main

import gsadv { EditSession, FollowUp }
import os
import strconv

fn follow_up_title(entry []string) string {
	return '${entry[2]} · Follow-up ${entry[4]}'
}

fn follow_up_text(entry []string) string {
	return '## ${follow_up_title(entry)}\n\n${entry[3]}\n\nSource: `${entry[1]}`'
}

fn follow_up_row(entry []string, width int) string {
	title := entry[3].all_before('\n').replace('\x1b', r'\x1b')
	return if width < 60 { title } else { '${table_cell(entry[2], 20)} ${title}' }
}

fn cmd_follow_up(path string, selector string, ctx string, cli Cli) ! {
	if os.file_name(path) != 'RESULT.md' || selector == '' {
		return error('usage: gsadv follow-up <RESULT.md> <item number> [context]')
	}
	root := gsadv.git_checkout_root() or { return error('run follow-up in the checkout to fix') }
	full := os.real_path(path)
	text := os.read_file(full)!
	items := gsadv.parse_follow_ups(text)
	index := if selector.starts_with('sha256:') {
		items.index(items.filter(gsadv.follow_up_digest(it) == selector)[0] or { '' })
	} else {
		(strconv.atoi(selector) or { 0 }) - 1
	}
	if index < 0 || index >= items.len { return error('follow-up item missing or changed in ${full}; reload the list') }
	item := items[index]
	prompt := render(prompt_follow_up, {'path': full, 'item': item, 'ctx': ctx})
	number := index + 1
	entry := gsadv.follow_ups(full, gsadv.reports_base(), text).filter(it.number == number)[0] or { FollowUp{} }
	session := EditSession{id: root, kind: 'follow-up', target: '${full}#item=${number}', source_key: entry.target}
	start_ai_workflow(gsadv.start_session(session, item, prompt)!, cli)!
}
