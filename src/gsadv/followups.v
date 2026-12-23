module gsadv

import crypto.sha256
import os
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

pub fn parse_follow_ups(text string) []string {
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

pub fn follow_up_digest(item string) string {
	return 'sha256:' + sha256.hexhash(item)
}

pub struct FollowUp {
pub:
	target string
	path string
	finding string
	text string
	number int
}

pub fn follow_ups(path string, base string, text string) []FollowUp {
	mut rows := []FollowUp{}
	mut seen := map[string]bool{}
	rel := os.path_rel(base, path) or { path }
	for i, item in parse_follow_ups(text) {
		target := 'follow-up:' + sha256.hexhash(rel + '\n' + item)
		if target in seen { continue }
		seen[target] = true
		rows << FollowUp{target, path, os.file_name(os.dir(path)), item, i + 1}
	}
	return rows
}

pub fn find_follow_ups(base string, attic string) []FollowUp {
	mut scan := ReportScan{base: os.norm_path(base), attic: attic.trim('/'), filename: 'RESULT.md'}
	scan.walk(scan.base, report_depth(scan.base))
	return scan.follow_ups
}
