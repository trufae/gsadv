module main

import crypto.sha256
import os
import strconv
import x.markdown

fn is_left_unfixed(label string) bool {
	name := label.trim('*_ ').to_lower()
	if !name.starts_with('left unfixed') { return false }
	rest := name['left unfixed'.len..].trim_space()
	return rest == '' || rest[0] in [`(`, `/`, `:`, `-`] || rest.starts_with('—') || rest.starts_with('–')
}

// A bold field label can start or end the section in place of a heading.
fn result_field(text string) (string, string) {
	if text.starts_with('**') || text.starts_with('__') {
		marker := text[..2]
		rest := text[2..]
		end := rest.index(marker) or { return '', '' }
		label, tail := rest[..end], rest[end + 2..].trim_space()
		if label.ends_with(':') || tail.starts_with(':') || (tail == '' && is_left_unfixed(label)) {
			return label.trim_right(':'), tail.trim_left(':').trim_space()
		}
	}
	label := text.all_before(':')
	if text.contains(':') && is_left_unfixed(label) {
		return label, text.all_after_first(':').trim_space()
	}
	return '', ''
}

fn result_item_text(node &markdown.Node) string {
	if node.kind == .paragraph { return node.literal }
	parts := node.children.map(result_item_text(it)).filter(it != '')
	if node.kind == .list { return parts.map('- ' + it.replace('\n', '\n  ')).join('\n') }
	return parts.join('\n')
}

fn parse_follow_ups(text string) []string {
	if !text.to_lower().contains('left unfixed') { return [] }
	mut md := markdown.Markdown.new(extensions: markdown.gfm())
	doc := md.parse(text)
	mut items, mut prose, mut bullets := []string{}, []string{}, []string{}
	mut active, mut has_list := false, false
	for node in doc.children {
		label, inline := if node.kind in [.heading, .paragraph] {
			result_field(node.literal)
		} else {
			'', ''
		}
		if node.kind in [.heading, .thematic_break] || label != '' {
			items << if has_list { bullets } else { prose }
			prose, bullets = [], []
			active = is_left_unfixed(label) || (node.kind == .heading && is_left_unfixed(node.literal))
			has_list = false
			if active && inline != '' { items << inline }
			continue
		}
		if !active { continue }
		if node.kind == .list {
			has_list = true
			for item in node.children {
				if first := item.children[0] {
					if first.kind == .task_checkbox && first.checked { continue }
				}
				body := result_item_text(item).trim_space()
				if body != '' { bullets << body }
			}
		} else if node.kind == .paragraph {
			prose << node.literal.trim_space()
		}
	}
	items << if has_list { bullets } else { prose }
	return items.filter(it.trim_right('.').to_lower() !in ['none', 'nothing', 'n/a'])
}

fn follow_up_digest(item string) string {
	return 'sha256:' + sha256.hexhash(item)
}

// Rows are [mark key, RESULT.md path, finding directory name, item, item number].
fn follow_up_rows(path string, base string, text string) [][]string {
	mut rows := [][]string{}
	mut seen := map[string]bool{}
	rel := os.path_rel(base, path) or { path }
	for i, item in parse_follow_ups(text) {
		target := 'follow-up:' + sha256.hexhash(rel + '\n' + item)
		if target in seen { continue }
		seen[target] = true
		rows << [target, path, os.file_name(os.dir(path)), item, (i + 1).str()]
	}
	return rows
}

fn find_follow_ups(base string, attic string) [][]string {
	mut scan := ReportScan{base: os.norm_path(base), attic: attic.trim('/'), filename: 'RESULT.md'}
	scan.walk(scan.base)
	return scan.rows
}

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
	root := git_checkout_root() or { return error('run follow-up in the checkout to fix') }
	full := os.real_path(path)
	text := os.read_file(full)!
	items := parse_follow_ups(text)
	index := if selector.starts_with('sha256:') {
		items.index(items.filter(follow_up_digest(it) == selector)[0] or { '' })
	} else {
		(strconv.atoi(selector) or { 0 }) - 1
	}
	if index < 0 || index >= items.len { return error('follow-up item missing or changed in ${full}; reload the list') }
	item := items[index]
	prompt := render(prompt_follow_up, {'path': full, 'item': item, 'ctx': ctx})
	number := index + 1
	entry := follow_up_rows(full, reports_base(), text).filter(it[4].int() == number)[0] or { []string{} }
	session := EditSession{id: root, kind: 'follow-up', target: '${full}#item=${number}', source_key: entry[0] or { '' }}
	start_ai_workflow(start_session(session, item, prompt)!, cli)!
}
