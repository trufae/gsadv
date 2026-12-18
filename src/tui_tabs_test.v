module main

import term

fn test_tab_bar_fits_all_icons_and_prioritizes_selected_text() {
	tabs := [
		TuiTab{'commits', '📜', 'C', '34'},
		TuiTab{'issues', '🐛', 'I', '5 (open)'},
		TuiTab{'PRs', '🔀', 'P', '7 (closed)'},
		TuiTab{'advisories', '🛡️', 'S', '12 (all)'},
		TuiTab{'Reports', '📋', 'R', '5 (all)'},
		TuiTab{'Follow-ups', '📌', 'F', '1 (all)'},
		TuiTab{'Unstaged', '✏️', 'U', '0'},
		TuiTab{'Agents', '🤖', 'A', '1 (running)'},
		TuiTab{'Failed', '❌', '!', '3 (all)'},
	]
	icons := tabs.map(status_icon(it.emoji, it.initial))
	wide := tui_tabs(tabs, 2, 140)
	assert wide.contains(term.inverse('${icons[2]} [PRs 7 (closed)]'))
	assert wide.contains('${icons[3]} advisories | ${icons[4]} Reports')
	assert !wide.contains('12 (all)')
	for view, tab in tabs {
		active := '[${tab.title} ${tab.details}]'
		assert tui_tabs(tabs, view, tui_text_width(icons.join('')) + 1 + tui_text_width(active)).contains(active)
		for width in 1 .. 101 {
			line := term.strip_ansi(tui_tabs(tabs, view, width))
			assert tui_text_width(line) <= width
			markers := if width >= tui_text_width(icons.join('')) { icons } else { tabs.map(it.initial) }
			if width >= tabs.len {
				mut rest := line
				for icon in markers {
					assert rest.contains(icon)
					rest = rest.all_after(icon)
				}
			} else {
				assert line.contains(tab.initial)
			}
		}
	}
}
