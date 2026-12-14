module main

import os
import term

struct TuiAction {
	key string
	label string
	group string
}

fn action_rows(group string, items ...string) []TuiAction {
	return items.map(TuiAction{it.all_before(' '), it.all_after_first(' '), group})
}

fn (action TuiAction) hint() string {
	return '${action.key} ${action.label}'
}

fn tui_import_path(view int, entry []string) string {
	if view == 1 { return entry[3] or { '' } }
	if view == 4 && entry.len > 0 {
		path := advisory_path(entry[0])
		if os.is_file(path) { return path }
	}
	return ''
}

fn tui_actions(api Repository, view int, input string, id string, lifecycle []string, selected []string, run_id string, checkout_diff bool, mark Mark) []TuiAction {
	mut actions := []TuiAction{}
	if selected.len > 0 {
		match view {
			4 {
				path := selected[0]
				actions << action_rows('View', 'v view REPORT.md')
				if os.is_file(result_path(path)) { actions << action_rows('View', 'o view RESULT.md') }
				if os.is_file(advisory_path(path)) { actions << action_rows('View', 'd view ADVISORY.md') }
				if os.is_file(wip_path(path)) { actions << action_rows('View', 'w view WIP.txt') }
				if os.is_file(similar_path(path)) { actions << action_rows('View', 's view SIMILAR.md') }
				actions << action_rows('AI', 'f fix with AI and choose commit options', 'F quickfix with AI using the suggested patch', 'b find similar bugs')
				actions << action_rows('Edit', 'e edit REPORT.md', 't move to the attic')
			}
			tui_follow_ups {
				actions << action_rows('View', 'v view this item', 'o view its RESULT.md', 'O open parent report')
				actions << action_rows('AI', 'f fix locally with AI (leaves edits for review)')
			}
			tui_unstaged {
				actions << action_rows('View', 'v preview draft', 'O open source')
				actions << action_rows('Edit', 'e edit draft', 'd discard draft')
				actions << action_rows('Submit', if selected[4] in ['new', 'review'] { 'p apply advisory draft' } else { 'p post comment' })
			}
			tui_agents {
				actions << action_rows('View', 'v live log', 'O open source')
				if selected[12] != 'pmai-box' && selected[2] in ['issue-fix', 'follow-up', 'pr-merge'] {
					actions << action_rows('View', 'D review checkout changes')
				}
				if selected[1] in ['starting', 'running', 'interrupting'] {
					actions << action_rows('Run', 'x interrupt')
				} else {
					if selected[10] != '' { actions << action_rows('Run', 'u open saved draft in Unstaged') }
					if os.is_file(os.join_path(selected[11], 'session.json')) { actions << action_rows('Run', 'r open saved result') }
					if selected[1] in ['failed', 'interrupted', 'lost'] && selected[5] == agents[0]
						&& selected[2] != 'pr-merge' && os.is_file(os.join_path(selected[11], 'claude.jsonl')) {
						actions << action_rows('Run', 'C continue saved conversation')
					}
					if selected[1] in ['failed', 'interrupted', 'lost'] && os.is_file(os.join_path(selected[11], 'prompt.txt')) {
						actions << action_rows('Run', 'T retry saved task')
					}
					actions << action_rows('Run', 'd delete run')
				}
			}
			else {
				if view in [1, 3] { actions << action_rows('View', 'v view diff') }
				if view == 2 { actions << action_rows('View', 'v view conversation') }
				if view in [2, 3] { actions << action_rows('View', 'u unstaged reviews') }
				if id != '' {
					actions << action_rows('View', if input == '' { 'v view advisory' } else { 'V view linked advisory' }, 's status details')
					actions << action_rows('Advisory lifecycle', ...lifecycle)
				}
				if view in [2, 3] { actions << action_rows('Post', 'D post a discussion comment') }
				if view == 2 {
					actions << action_rows('AI', 'S implement the issue locally with AI', 'R investigate requirements and draft a comment', 'B find related issues and draft cross-references')
				}
				if view == 3 {
					actions << action_rows('AI', 'M merge with AI into one local commit', 'Q quick review from description and diff', 'R review for the contributor', 'A open AI chat in a PR/MR worktree')
				}
				if view in [2, 3] { actions << action_rows('Edit', 't change title', 'E edit description in \$EDITOR') }
				if view in [2, 3] && api.provider == 'github' { actions << action_rows('AI', 'T classify with AI and apply labels') }
				if input != '' { actions << action_rows('AI', 'r review source with AI', 'b find similar bugs') }
				if id != '' {
					actions << action_rows('AI', if input == '' { 'r review advisory with AI' } else { 'Y review linked advisory with AI' })
					if input == '' { actions << action_rows('AI', 'b find similar bugs') }
					actions << action_rows('Edit', 'e edit advisory')
					if api.provider == 'github' { actions << action_rows('Edit', 'C manage credits') }
				}
			}
		}
		if run_id != '' { actions << action_rows('View', 'W open run in Agents') }
		if checkout_diff { actions << action_rows('View', 'z review checkout changes') }
		if tui_import_path(view, selected) != '' { actions << action_rows('Advisory drafts', '+ import existing ADVISORY.md') }
		if api.repo != '' && view !in [tui_unstaged, tui_agents] {
			actions << action_rows('Edit', 'm mark')
			if mark.kind == 'invalid' {
				actions << action_rows('Edit', 'i view or edit invalid reason', 'I remove invalid mark')
			} else {
				actions << action_rows('Edit', 'i mark invalid')
			}
		}
	}
	if api.repo != '' && view !in [tui_agents, tui_unstaged, tui_follow_ups] {
		actions << action_rows('Advisory drafts', 'n draft or import an advisory', 'N write a draft manually')
	}
	if view == tui_unstaged && input != '' && selected.len == 0 { actions << action_rows('View', 'O return to source') }
	if view == tui_agents { actions << action_rows('Filter', 'P toggle current project') }
	actions << action_rows('Project', ', settings', 'Ctrl+R reload', '? help')
	return actions
}

fn action_panel(title string, detail string, actions []TuiAction) string {
	mut screen := TuiScreen{}
	mut ordered := []TuiAction{}
	mut groups := []string{}
	for action in actions {
		if action.group !in groups { groups << action.group }
	}
	for group in groups { ordered << actions.filter(it.group == group) }
	mut selection := 0
	mut top := 0
	for {
		w, h := terminal_size()
		layout := tui_layout(h, 2, 1)
		selection = int_min(int_max(0, selection), ordered.len - 1)
		top = list_top(top, selection, ordered.len, layout.page)
		mut body := []string{}
		for i in top .. int_min(ordered.len, top + layout.page) {
			action := ordered[i]
			category := if w >= 80 && (i == top || ordered[i - 1].group != action.group) { action.group } else { '' }
			accent := match action.group {
				'AI', 'Run' { '35' }
				'Advisory lifecycle', 'Submit', 'Post' { '33' }
				else { '36' }
			}
			line := if w >= 80 { '${tui_accent('${category:-20}', accent)}  ${action.hint()}' } else { action.hint() }
			body << if i == selection { tui_selection(line) } else { line }
		}
		screen.draw(list_frame(layout, [term.bold(title), detail], body, ['Choose a key or Enter · ↑/↓ move · Esc back']), w, h)
		pressed := key(w, h)
		match pressed {
			'\n', '\r' { return ordered[selection].key }
			'j', '\x1b[B' { selection++ }
			'k', '\x1b[A' { selection-- }
			'J', '\x1b[6~' { selection += layout.page }
			'K', '\x1b[5~' { selection -= layout.page }
			'q', '\x1b', '\x03', '\x04' { return '' }
			'\x12' { return 'Ctrl+R' }
			else { if ordered.any(it.key == pressed) { return pressed } }
		}
	}
	return ''
}
