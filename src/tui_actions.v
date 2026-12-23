module main

import gsadv { AgentRun, Mark, Repository }
import os
import term

struct TuiAction {
	key string
	label string
	group string
	detail string
}

// Keep a unique return value for rows beyond the ten digit shortcuts.
fn choice_key(index int) string {
	return if index == 9 { '0' } else { (index + 1).str() }
}

fn action_rows(group string, items ...string) []TuiAction {
	return items.map(TuiAction{
		key: it.all_before(' ')
		label: it.all_after_first(' ')
		group: group
	})
}

fn (action TuiAction) hint() string {
	if action.key.len > 1 { return '  ${action.label}' }
	return '${action.key} ${action.label}'
}

fn (action TuiAction) accepts(k string) bool {
	return (action.key.len == 1 && action.key == k) || (action.key == '=' && k in ['<', '>'])
}

// Keep earlier shortcuts only where the corresponding action is available.
fn normalize_action_key(actions []TuiAction, k string) string {
	alias := match k {
		'\x06' { 'f' }
		'\x12' { '.' }
		'Q' { 'F' }
		else { return k }
	}
	return if actions.any(it.key == alias) { alias } else { k }
}

struct TuiActionContext {
	view int
	split bool
	input string
	id string
	lifecycle []string
	selected []string
	linked_run AgentRun
	mark Mark
	draft_source string
	state_count int
}

fn tui_import_path(view int, entry []string) string {
	if view == 1 { return entry[3] or { '' } }
	if view == 4 && entry.len > 0 {
		path := gsadv.advisory_path(entry[0])
		if os.is_file(path) { return path }
	}
	return ''
}

fn tui_actions(api Repository, ctx TuiActionContext) []TuiAction {
	view, selected := ctx.view, ctx.selected
	input, id := ctx.input, ctx.id
	connected := api.repo != ''
	mut actions := []TuiAction{}
	if selected.len > 0 {
		match view {
			4 {
				path := selected[0]
				actions << action_rows('View', 'v view REPORT.md')
				if os.is_file(gsadv.result_path(path)) { actions << action_rows('View', 'o view RESULT.md') }
				if os.is_file(gsadv.advisory_path(path)) { actions << action_rows('View', 'V view ADVISORY.md') }
				if os.is_file(gsadv.wip_path(path)) { actions << action_rows('View', 'w view WIP.txt') }
				if os.is_file(gsadv.similar_path(path)) { actions << action_rows('View', 's view SIMILAR.md') }
				if connected { actions << action_rows('AI', 'f fix with AI and choose commit options', 'F quickfix with AI using the suggested patch', 'b find similar bugs') }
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
			tui_agents, tui_failed {
				actions << action_rows('View', 'v live log', 'O open source')
				if gsadv.has_local_checkout_diff(selected[2], selected[12]) {
					actions << action_rows('View', 'z view checkout diff')
				}
				if selected[1] in ['starting', 'running', 'interrupting'] {
					actions << action_rows('Run', 'x interrupt')
				} else {
					if selected[10] != '' { actions << action_rows('Run', 'u open saved draft in Unstaged') }
					can_resume := os.is_file(os.join_path(selected[11], 'session.json'))
					if can_resume {
						actions << action_rows('Run', if selected[2] == 'pr-merge' { 'r inspect saved squash' } else { 'r resume without AI' })
					}
					if can_resume && selected[1] in tui_failed_states && selected[5] == gsadv.agents[0]
						&& selected[2] != 'pr-merge' && os.is_file(os.join_path(selected[11], 'claude.jsonl')) {
						actions << action_rows('Run', 'C continue saved conversation')
					}
					if can_resume && selected[1] in tui_failed_states && os.is_file(os.join_path(selected[11], 'prompt.txt'))
						&& !os.is_file(os.join_path(selected[11], 'squash.commit')) {
						actions << action_rows('Run', if selected[2] == 'pr-merge' { 'T retry merge with launch options' } else { 'T retry with agent and prompt options' })
					}
					actions << action_rows('Run', 'd delete run')
				}
			}
			else {
				if view in [1, 3] { actions << action_rows('View', 'v view diff') }
				if view == 2 { actions << action_rows('View', 'v view conversation') }
				if view == 3 {
					actions << action_rows('View', if ctx.split { 'o open current preview full screen' } else { 'o open description full screen' })
				}
				if connected && (input != '' || id != '') { actions << action_rows('View', 'u open drafts for this item') }
				if view in [2, 3] {
					actions << action_rows('Discussion', 'D write a discussion comment')
					if connected && input != '' && (selected[3] or { '' }) in ['open', 'opened'] {
						actions << action_rows('Discussion', 'X close ${selected[2]} with optional comment')
					}
					actions << action_rows('Edit', 't change title', 'E edit description in \$EDITOR')
				}
				if view == 2 {
					actions << action_rows('AI', 'f implement the issue locally with AI', 'R investigate requirements and draft a comment', 'B find related issues and draft cross-references')
				}
				if view == 3 {
					actions << action_rows('AI', 'R draft a review for the contributor', 'Q quick review from description and diff', 'A open AI chat in a PR/MR worktree', 'Z chat here with diff and discussion (no checkout)', 'M squash and commit locally with AI')
				}
				if view == 3 && connected && input != '' && (selected[3] or { '' }) in ['open', 'opened'] {
					forge := if api.provider == 'gitlab' { 'GitLab' } else { 'GitHub' }
					for method in api.merge_methods() {
						actions << action_rows('Merge', if method == .squash { 'S squash and merge on ${forge}' } else { 'B rebase and merge on ${forge}' })
					}
				}
				if view in [2, 3] && api.provider == 'github' { actions << action_rows('AI', 'T classify with AI and apply labels') }
				if input != '' { actions << action_rows('AI', 'r review source for correctness and security') }
				if connected && input != '' { actions << action_rows('AI', 'b find similar bugs') }
				if id != '' && input != '' {
					group := if api.provider == 'gitlab' { 'Linked disclosure' } else { 'Linked advisory' }
					actions << action_rows(group, 'V view ${id}', 's status of ${id}', 'e edit ${id}', 'Y review ${id} with AI')
					if api.provider == 'github' { actions << action_rows(group, 'C manage credits for ${id}') }
					actions << action_rows(group, ...ctx.lifecycle.map('${it} (${id})'))
				} else if id != '' {
					actions << action_rows('View', 'v view advisory', 's status details')
					actions << action_rows('Advisory lifecycle', ...ctx.lifecycle)
					actions << action_rows('AI', 'r review advisory with AI', 'b find similar bugs')
					actions << action_rows('Edit', 'e edit advisory')
					if api.provider == 'github' { actions << action_rows('Edit', 'C manage credits') }
				}
			}
		}
		if view in [0, 1, 4] { actions << action_rows('View', 'O linked reports, commits and advisories') }
		if ctx.linked_run.id != '' { actions << action_rows('View', 'W open run in Agents') }
		if ctx.linked_run.has_checkout_diff() { actions << action_rows('View', 'z view checkout diff') }
		if connected && tui_import_path(view, selected) != '' { actions << action_rows('Advisory drafts', '+ import existing ADVISORY.md') }
		if connected && view !in [tui_unstaged, tui_agents, tui_failed] {
			actions << action_rows('Edit', 'm mark')
			if ctx.mark.kind == 'invalid' {
				actions << action_rows('Edit', 'i view or edit invalid reason', 'I remove invalid mark')
			} else {
				actions << action_rows('Edit', 'i mark invalid')
			}
		}
	}
	if view in [0, 1, 4] {
		actions << action_rows('View', if view == 4 { 'P progress by report type' } else { 'P advisory links and CVE progress' })
	}
	if connected && view !in [tui_agents, tui_failed, tui_unstaged, tui_follow_ups] {
		actions << action_rows('Advisory drafts', 'n draft or import an advisory', 'N write a draft manually')
	}
	if view == tui_unstaged && ctx.draft_source != '' && selected.len == 0 { actions << action_rows('View', 'O return to source') }
	actions << action_rows('Filter', '/ filter text')
	if view in [0, 4] { actions << action_rows('Filter', 'S sort by last worked on or priority') }
	if ctx.state_count > 1 { actions << action_rows('Filter', '= choose state (< previous, > next)') }
	if view in tui_run_tabs { actions << action_rows('Filter', 'P toggle current project') }
	actions << action_rows('Project', ', settings', '. reload', '? help')
	return actions
}

fn grouped_actions(actions []TuiAction) []TuiAction {
	mut ordered := []TuiAction{}
	mut groups := []string{}
	for action in actions {
		if action.group !in groups { groups << action.group }
	}
	for group in groups { ordered << actions.filter(it.group == group) }
	return ordered
}

fn scrolls_preview(view int, k string) bool {
	return k == 'n' || (k == 'p' && view != tui_unstaged)
}

fn tui_action_help(actions []TuiAction, view int, split bool) string {
	mut lines := []string{}
	mut group := ''
	for action in grouped_actions(actions) {
		if action.group != group {
			group = action.group
			lines << '\n${group}'
		}
		prefix := if split && scrolls_preview(view, action.key) { 'a then ' } else { '' }
		lines << prefix + action.hint()
	}
	return lines.join('\n').trim_left('\n')
}

fn action_panel(title string, detail string, actions []TuiAction, initial ...int) string {
	if actions.len == 0 { return '' }
	mut screen := TuiScreen{}
	ordered := grouped_actions(actions)
	has_details := actions.any(it.detail != '')
	mut selection := initial[0] or { 0 }
	mut top := 0
	for {
		w, h := terminal_size()
		layout := tui_layout(h, 2, if has_details { 2 } else { 1 })
		selection = int_min(int_max(0, selection), ordered.len - 1)
		top = list_top(top, selection, ordered.len, layout.page)
		mut body := []string{}
		for i in top .. int_min(ordered.len, top + layout.page) {
			action := ordered[i]
			category := if w >= 80 && (i == top || ordered[i - 1].group != action.group) { action.group } else { '' }
			accent := match action.group {
				'AI', 'Run' { '35' }
				'Advisory lifecycle', 'Linked advisory', 'Linked disclosure', 'Submit', 'Discussion', 'Merge' { '33' }
				else { '36' }
			}
			line := if w >= 80 && action.group != '' { '${tui_accent('${category:-20}', accent)}  ${action.hint()}' } else { action.hint() }
			body << if i == selection { tui_selection(line) } else { line }
		}
		mut footer := if has_details { [ordered[selection].detail] } else { []string{} }
		footer << 'Choose a key or Enter · j/k or ↑/↓ move · q/Esc back' +
			if ordered.len > layout.page { ' · ${selection + 1}/${ordered.len}' } else { '' }
		screen.draw(list_frame(layout, [term.bold(title), detail], body, footer), w, h)
		pressed := normalize_action_key(ordered, key(w, h))
		if next := list_move(pressed, selection, ordered.len, layout.page) { selection = next; continue }
		match pressed {
			'\n', '\r' { return ordered[selection].key }
			'q', '\x1b', '\x03', '\x04' { return '' }
			else { if ordered.any(it.accepts(pressed)) { return pressed } }
		}
	}
	return ''
}
