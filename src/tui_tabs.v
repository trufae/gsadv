module main

import gsadv { PrDocumentKind }
import term

// List state is indexed by view. The display and navigation share this order.
const tui_follow_ups = 5
const tui_unstaged = 6
const tui_agents = 7
const tui_failed = 8
const tui_run_tabs = [tui_agents, tui_failed]
const tui_failed_states = ['failed', 'interrupted', 'lost']
const tui_tab_order = [1, 2, 3, 0, 4, tui_follow_ups, tui_unstaged, tui_agents, tui_failed]
const pr_preview_tabs = [PrDocumentKind.description, .comments, .diff, .agent]

fn pr_preview_tab_line(active PrDocumentKind, width int) string {
	mut labels := []string{cap: pr_preview_tabs.len}
	active_label := '[${active.str().capitalize()}]'
	for kind in pr_preview_tabs {
		labels << if kind == active { term.inverse(active_label) } else { kind.str().capitalize() }
	}
	line := labels.join('  ')
	if tui_text_width(line) > width { return term.inverse(clip_line(active_label, width)) }
	hints := key_hints(['Tab/Shift-Tab switch'], width - tui_text_width(line) - 2)
	return if hints == '' { line } else { line + '  ' + hints }
}

struct TuiTab {
	title   string
	emoji   string
	initial string
mut:
	details string
}

fn tui_tabs(tabs []TuiTab, view int, width int) string {
	if view < 0 || view >= tabs.len || width <= 0 { return '' }
	// Each tab needs at least one cell. Keep the selection in view below that limit.
	count := int_min(tabs.len, width)
	start := int_min(tabs.len - count, int_max(0, view - count / 2))
	visible := tabs[start..start + count]
	selected := view - start
	mut icons := visible.map(status_icon(it.emoji, it.initial))
	mut icon_width := 0
	for icon in icons { icon_width += tui_text_width(icon) }
	if icon_width > width {
		icons = visible.map(it.initial)
		icon_width = count
	}

	// Reserve every icon first, then give the selected tab priority for text.
	mut space := width - icon_width
	active := visible[selected]
	label := '${active.title} ${active.details}'.trim_space()
	mut selected_tab := icons[selected]
	if space >= 4 {
		text_width := space - 3 // Space and brackets around the label.
		text := if tui_text_width(label) <= text_width { label } else { clip_line(label, text_width - 1) + '…' }
		selected_tab += ' [${text}]'
		space -= tui_text_width(text) + 3
	}

	mut names_width := 0
	for i, tab in visible {
		if i != selected { names_width += 1 + tui_text_width(tab.title) }
	}
	mut inactive := count - 1
	separator := if space >= names_width + 3 * inactive { ' | ' } else if space >= inactive { ' ' } else { '' }
	space -= separator.len * inactive
	mut rendered := []string{cap: count}
	for i, tab in visible {
		if i == selected {
			rendered << term.inverse(selected_tab)
			continue
		}
		allowance := space / inactive
		name := clip_line(tab.title, allowance - 1)
		rendered << if name == '' { icons[i] } else { '${icons[i]} ${name}' }
		if name != '' { space -= tui_text_width(name) + 1 }
		inactive--
	}
	return rendered.join(separator)
}
