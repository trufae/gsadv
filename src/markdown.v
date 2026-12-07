module main

import strings
import term
import x.markdown

fn color_markdown(text string) string {
	mut md := markdown.Markdown.new(extensions: markdown.gfm())
	doc := md.parse(text)
	return markdown_block(doc, md)
}

fn markdown_style(text string, style string) string {
	visible := text.replace('\x1b', r'\x1b')
	return if style == '0' || visible == '' {
		visible
	} else {
		visible.split('\n').map(term.format(it, style, '0')).join('\n')
	}
}

fn markdown_inline(nodes []&markdown.Node, style string) string {
	mut out := strings.new_builder(64)
	mut literal := strings.new_builder(64)
	for node in nodes {
		if node.kind == .raw_html && node.literal.starts_with('<!--') { continue }
		if node.kind in [.text, .raw_html] {
			literal.write_string(node.literal)
			continue
		}
		if literal.len > 0 { out.write_string(markdown_style(literal.str(), style)) }
		part := match node.kind {
			.code_span { markdown_style('`${node.literal}`', style + ';33') }
			.emphasis { markdown_inline(node.children, style + ';3') }
			.strong { markdown_inline(node.children, style + ';1') }
			.strikethrough { markdown_inline(node.children, style + ';9') }
			.autolink { markdown_style(node.literal, style + ';4;36') }
			.link, .image {
				label := markdown_inline(node.children, style + ';4;36')
				if node.dest == '' {
					label
				} else if label == '' {
					markdown_style(node.dest, style + ';4;36')
				} else {
					label + markdown_style(' (${node.dest})', style + ';36')
				}
			}
			.hard_break, .soft_break { '\n' }
			.task_checkbox {
				if node.checked { '[x] ' } else { '[ ] ' }
			}
			else { markdown_inline(node.children, style) }
		}
		out.write_string(part)
	}
	if literal.len > 0 { out.write_string(markdown_style(literal.str(), style)) }
	return out.str()
}

fn markdown_block(node &markdown.Node, md &markdown.Markdown) string {
	match node.kind {
		.heading, .paragraph, .table_cell {
			style := if node.kind == .heading { '1;36' } else { '0' }
			prefix := if node.kind == .heading {
				markdown_style('${'#'.repeat(node.level)} ', style)
			} else {
				''
			}
			return prefix + markdown_inline(markdown.parse_inline(node.literal, md.opts, md.ref_map), style)
		}
		.fenced_code {
			language := node.fence_info.fields()[0] or { '' }
			if language in ['diff', 'patch'] {
				return color_diff_lines(node.literal.trim_right('\n').split('\n')).join('\n')
			}
			code := markdown_style(node.literal.trim_string_right('\n'), '33')
			return markdown_style('```${node.fence_info}', '2') + '\n' + code + '\n' + markdown_style('```', '2')
		}
		.code_block {
			return node.literal.split_into_lines().map(markdown_style('    ${it}', '33')).join('\n')
		}
		.thematic_break { return markdown_style('---', '2') }
		.html_block {
			html := node.literal.trim_left(' \t')
			if !html.starts_with('<!--') { return node.literal.trim_right('\n') }
			end := if html.starts_with('<!-->') || html.starts_with('<!--->') {
				html.index_u8(`>`) + 1
			} else {
				closing := html.index_after_('-->', 4)
				if closing < 0 { return '' }
				closing + 3
			}
			tail := html[end..].trim_space()
			return markdown_inline(markdown.parse_inline(tail, md.opts, md.ref_map), '0')
		}
		.blockquote {
			inner := node.children.map(markdown_block(it, md)).filter(it != '').join('\n\n')
			if inner == '' && node.children.len > 0 { return '' }
			return inner.split('\n').map(markdown_style('> ', '2') + it).join('\n')
		}
		.list {
			mut items := []string{cap: node.children.len}
			for i, item in node.children {
				marker := if node.is_ordered { '${node.list_start + i}. ' } else { '- ' }
				item_text := item.children.map(markdown_block(it, md)).filter(it != '').join(if node.is_tight {
					'\n'
				} else {
					'\n\n'
				})
				if item_text == '' && item.children.len > 0 { continue }
				items << markdown_style(marker, '36') + item_text.replace('\n', '\n' + ' '.repeat(marker.len))
			}
			return items.join(if node.is_tight { '\n' } else { '\n\n' })
		}
		.table_row { return '| ' + node.children.map(markdown_block(it, md)).join(' | ') + ' |' }
		.table { return markdown_table(node, md) }
		.table_head, .table_body {
			return node.children.map(markdown_block(it, md)).join('\n')
		}
		else { return node.children.map(markdown_block(it, md)).filter(it != '').join('\n\n') }
	}
}

fn markdown_table(node &markdown.Node, md &markdown.Markdown) string {
	mut rows := [][]string{}
	mut widths := []int{}
	for section in node.children {
		for table_row in section.children {
			cells := table_row.children.map(markdown_block(it, md).replace('\n', ' '))
			for column, cell in cells {
				if column == widths.len { widths << 0 }
				widths[column] = int_max(widths[column], tui_text_width(cell))
			}
			rows << cells
		}
	}
	mut lines := []string{}
	for index, cells in rows {
		mut padded := []string{}
		for column, width in widths {
			cell := cells[column] or { '' }
			padded << cell + ' '.repeat(width - tui_text_width(cell))
		}
		lines << '| ' + padded.join(' | ') + ' |'
		if index == 0 { lines << '+-' + widths.map('-'.repeat(it)).join('-+-') + '-+' }
	}
	return lines.join('\n')
}
