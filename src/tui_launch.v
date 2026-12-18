module main

import gsadv
import os
import term

struct WorkflowLaunch {
	initial []string
	args []string
	agent string
	branch string
	cwd string
	settings LaunchSettings
}

enum FixMode {
	automatic
	local
	edits
}

fn (mode FixMode) next(can_publish bool) FixMode {
	return match mode {
		.automatic { if can_publish { FixMode.local } else { FixMode.edits } }
		.local { .edits }
		.edits { .automatic }
	}
}

struct LaunchSettings {
mut:
	background bool
	worktree bool
	post_review bool
	follow_up_commit bool
	follow_up_author string
	fix_mode FixMode
	isolation string
	box string
}

fn launch_isolation() string {
	isolation := gsadv.project_setting('ai_isolation')
	return if isolation in ['sandbox', 'box'] { isolation } else { 'default' }
}

fn launch_settings() LaunchSettings {
	return LaunchSettings{
		background: gsadv.project_setting('ai_execution') == 'background'
		worktree: gsadv.project_setting('ai_checkout') == 'worktree'
		isolation: launch_isolation()
		box: default_pmai_box()
	}
}

fn (launch LaunchSettings) options() []string {
	mut options := []string{}
	if launch.background {
		options << '--detach'
		if launch.post_review { options << '--yes' }
	}
	if launch.worktree { options << '--worktree' }
	if launch.follow_up_commit {
		if launch.follow_up_author == '' { options << '--follow-up-commit' }
		else { options << ['--follow-up-author', launch.follow_up_author] }
	}
	if launch.fix_mode == .local { options << '--no-pr' }
	if launch.fix_mode == .edits { options << '--no-commit' }
	match launch.isolation {
		'sandbox' { options << '--sandbox' }
		'box' { options << ['--box', launch.box] }
		else {}
	}
	return options
}

// Suggest a mode when the request changes. Preserve a manual choice when
// the user only edits the description of the work.
fn (mut launch LaunchSettings) merge_context(old string, ctx string) {
	previous := requested_follow_up(old)
	if previous != none && launch.follow_up_commit && launch.follow_up_author != previous { return }
	if author := requested_follow_up(ctx) {
		if previous != none && previous == author { return }
		if previous == none && author == '' && launch.follow_up_commit { return }
		launch.follow_up_commit = true
		launch.follow_up_author = author
	} else if previous != none {
		launch.follow_up_commit = false
		launch.follow_up_author = ''
	}
}

fn (run WorkflowLaunch) configurable() bool {
	command := run.args[0]
	return command in ['review', 'pr-review', 'pr-merge', 'issue-review', 'issue-fix', 'issue-related', 'classify', 'similar',
		'fix', 'quickfix', 'follow-up'] || (command == 'new' && run.args.len > 1)
}

fn choose_run_agent(current string) ?string {
	choice := tui_choice('Choose agent for this run', setting_choices('ai'), current) or { return none }
	selected := if choice == 'custom…' {
		tui_input('Custom agent for this run', 'Command: ', current, false) or { return none }
	} else { choice }
	if selected.trim_space() == '' { return none }
	return selected.trim_space()
}

fn (run WorkflowLaunch) checkout() string {
	return if run.cwd == '' { os.getwd() } else { run.cwd }
}

fn (run WorkflowLaunch) unfinished_squash() bool {
	git_dir := pr_merge_git('-C', run.checkout(), 'rev-parse', '--absolute-git-dir') or { return false }
	return os.is_file(os.join_path(git_dir, 'SQUASH_MSG'))
}

// A merge prompt contains a checkout, base and PR head from the previous
// attempt. Regenerate it from the saved context in the original repository.
fn retry_saved_merge(id string) !WorkflowResult {
	previous := gsadv.agent_status(gsadv.agent_run_dir(id)!)!
	if previous.kind != 'pr-merge' || previous.state !in tui_failed_states { return error('Select a failed merge') }
	session := gsadv.read_edit_session(previous.recovery)!
	root := pr_merge_git('-C', session.cwd, 'rev-parse', '--show-toplevel')!
	if session.cwd == '' || os.real_path(root) != session.cwd { return error('Original merge checkout is unavailable') }
	if previous.worktree == '' && pr_merge_git('-C', root, 'branch', '--show-current')! != previous.branch {
		return error('The branch in ${root} changed. Open M on the PR/MR to choose a new destination.')
	}
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	ctx := os.read_file(os.join_path(previous.recovery, 'original.md'))!
	run := WorkflowLaunch{
		args: ['pr-merge', session.id, ctx]
		agent: previous.agent
		cwd: session.cwd
		settings: LaunchSettings{
			background: previous.detached
			worktree: previous.worktree != ''
			follow_up_commit: session.follow_up_commit
			follow_up_author: session.follow_up_author
			isolation: if previous.isolation.kind == '' { 'default' } else { 'sandbox' }
		}
	}
	launch := workflow_launch(api, run, 'T') or { return WorkflowResult{} }
	return run_workflow_launch(api, launch, true)
}

fn workflow_launch(api gsadv.Repository, run WorkflowLaunch, retry_key string) ?WorkflowLaunch {
	if !run.configurable() { return run }
	args := run.args
	command := args[0]
	mut launch := run.settings
	unfinished := command == 'pr-merge' && retry_key != '' && run.unfinished_squash()
	if unfinished { launch.worktree = true }
	if retry_key == '' {
		launch = launch_settings()
		if '--quick' in run.initial && gsadv.project_setting('ai_quick_launch') == 'direct' {
			return WorkflowLaunch{...run, settings: launch}
		}
	}
	ctx_index := if command == 'follow-up' { 3 } else { 2 }
	mut ctx := args#[ctx_index..].join(' ')
	// Older failed merges may have a two-commit request in the saved context.
	if command == 'pr-merge' && !launch.follow_up_commit && run.cwd != '' {
		launch.merge_context('', ctx)
	}
	terminal := os.exec(['stty', '-g'])
	if terminal.exit_code != 0 || os.system_args(['stty', '-icanon', '-echo', '-isig', 'min', '0', 'time', '1']) != 0 { return none }
	enter_tui_screen()
	defer {
		leave_tui_screen()
		os.flush()
		os.system_args(['stty', terminal.output.trim_space()])
	}
	mut screen := TuiScreen{}
	mut review_ref := ''
	mut review_diff := ''
	if command in ['pr-review', 'review', 'pr-merge'] && args.len > 1 && args[1].contains('://') {
		if source := api.discussion_source(args[1], .pulls) { review_ref = source.ref }
	}
	mut default_agent := gsadv.project_setting('ai')
	mut agent_override := run.agent
	report_fix := command in ['fix', 'quickfix']
	ant_fix := command == 'fix' && is_ant_report(gsadv.report_id(args[1]))
	branch_lookup := os.exec(['git', '-C', run.checkout(), 'branch', '--show-current'])
	branch := if branch_lookup.exit_code == 0 { branch_lookup.output.trim_space() } else { '' }
	title := match command {
		'pr-merge' { 'Merge with AI locally' }
		'pr-review' { if '--quick' in run.initial { 'Quick review from description and diff' } else { 'Review the PR/MR for its contributor with AI' } }
		'issue-review' { 'Investigate this issue and draft a comment' }
		'issue-fix' { 'Implement the issue locally' }
		'issue-related' { 'Find related issues and draft cross-references' }
		'classify' { 'Classify with AI using GitHub labels' }
		'review' { 'Review with AI' }
		'new' { 'Draft an advisory with AI' }
		'similar' { 'Find similar bugs' }
		'fix' { 'Fix report with AI' }
		'quickfix' { 'Quickfix report with AI' }
		'follow-up' { 'Fix follow-up locally' }
		else { command }
	}
	mut top := 0
	mut shortcut := retry_key
	for {
		agent := if launch.isolation == 'box' { gsadv.agents[2] } else if agent_override == '' { default_agent } else { agent_override }
		w, h := terminal_size()
		layout := tui_layout(h, 2, 1)
		width := line_width(w)
		mode := if launch.background { 'Background' } else { 'Foreground' }
		mut where := if launch.worktree { 'New worktree from HEAD' } else { 'Current checkout' }
		if command == 'pr-merge' {
			where = if launch.worktree {
				'New worktree, separate branch' + if branch == '' { '' } else { ' (${branch} stays unchanged)' }
			} else if branch == '' {
				'Current checkout (no branch checked out)'
			} else {
				'Current checkout, commit directly to ${branch}'
			}
		} else if branch != '' {
			where += ' (${branch})'
		}
		agent_line := if launch.isolation == 'box' { '   Agent        Pmai (box)' } else { 'a  Agent        ${agent}' }
		checkout_key := if unfinished { ' ' } else { 'c' }
		mut lines := ['f  Execution    ${mode}', '${checkout_key}  Checkout     ${where}',
			's  Isolation    ${launch.isolation}', agent_line,
			'e  Context      ${if ctx == '' { 'optional' } else { ctx }}']
		if review_ref != '' { lines << 'v  View diff    q returns to this panel' }
		background_review := command == 'pr-review' && launch.background
		if background_review {
			lines.insert(2, 'o  Posting      ' + if launch.post_review { 'Post final reply automatically' } else { 'Save draft for confirmation' })
		}
		if command == 'pr-merge' {
			commits := if !launch.follow_up_commit { 'One squash commit' }
				else if launch.follow_up_author == '' { 'Squash + follow-up as local author' }
				else { 'Squash + follow-up' }
			lines.insert(2, 'o  Commits      ${commits}')
			author := if launch.follow_up_commit && launch.follow_up_author != '' { launch.follow_up_author }
				else { 'Set follow-up author (Name <email>)' }
			lines.insert(3, 'u  Author       ${author}')
		}
		boxed := launch.isolation == 'box' || (launch.isolation == 'sandbox' && pmai_sandbox(agent))
		box_merge := command == 'pr-merge' && boxed
		if command != 'pr-merge' {
			lines << if boxed { 'p  Pmai box     ${launch.box}' } else { 'p  Select box   Pmai project path or box ID' }
		}
		lines << if unfinished { 'w worktree foreground   b worktree background' } else {
			'w worktree foreground   d current background   b worktree background'
		}
		if report_fix {
			action := if launch.fix_mode == .edits { 'Leave changes uncommitted' }
				else if boxed { 'Commit in box only' }
				else if ant_fix && launch.fix_mode == .automatic { 'Commit, push and open a PR/MR' }
				else { 'Commit locally only' }
			lines.insert(2, 'o  Commit       ${action}')
		}
		if box_merge { lines.insert(0, 'Choose local isolation with s to merge.') }
		if unfinished { lines.insert(0, 'Unfinished squash in current checkout. Retry in a new worktree to preserve it.') }
		if run.cwd != '' { lines.insert(0, '   Repository   ${run.cwd}') }
		top = int_min(int_max(0, top), int_max(0, lines.len - layout.page))
		screen.draw(list_frame(layout, [term.bold('AI run [${title}]'), args[1] or { '' }],
			lines[top..int_min(lines.len, top + layout.page)], [key_hints(['Enter start', 'Esc cancel', ', settings', 'j/k scroll'], width)]), w, h)
		pressed := if shortcut in ['a', 'e', 'o', 'u'] { shortcut } else { key(w, h) }
		shortcut = ''
		match pressed {
			'\n', '\r' {
				if box_merge || (unfinished && !launch.worktree) { continue }
				if launch.follow_up_commit && launch.follow_up_author != '' {
					follow_up_identity(launch.follow_up_author) or {
						screen.width = 0
						shortcut = tui_dialog('${err}\nPress u to edit the follow-up author.')
						continue
					}
				}
				return WorkflowLaunch{...run, args: [...args[..int_min(ctx_index, args.len)], ctx], settings: launch,
					agent: agent_override, branch: branch}
			}
			'\x1b', '\x03', '\x04', 'q' { return none }
			'j', '\x1b[B' { top++ }
			'k', '\x1b[A' { top-- }
			'v' {
				if review_ref == '' { continue }
				screen.width = 0
				if review_diff == '' {
					results := chan TuiPreviewResult{cap: 1}
					spawn load_preview(api, 3, review_ref, results)
					diff := wait_for_pr_diff(review_ref, results, gsadv.PrDocument{}) or {
						if err.code() != 130 { tui_dialog('Could not load diff.\n\n${err}') }
						continue
					}
					review_diff = if diff.text.trim_space() == '' { 'No changes in this diff.' } else { diff.text }
				}
				view_review_diff(review_diff, terminal.output.trim_space()) or { tui_dialog('Could not view diff.\n\n${err}') }
			}
			'f' { launch.background = !launch.background }
			'c' { if !unfinished { launch.worktree = !launch.worktree } }
			'o' {
				if background_review { launch.post_review = !launch.post_review }
				if command == 'pr-merge' { launch.follow_up_commit = !launch.follow_up_commit }
				if report_fix { launch.fix_mode = launch.fix_mode.next(ant_fix && !boxed) }
			}
			'u' {
				if command != 'pr-merge' { continue }
				screen.width = 0
				if value := tui_input('Follow-up author, Name <email>. Blank uses your Git identity.',
					'Author: ', launch.follow_up_author, false) {
					launch.follow_up_author = if value.trim_space() == '' { '' } else {
						follow_up_identity(value) or {
							tui_dialog(err.msg())
							continue
						}
					}
					launch.follow_up_commit = true
				}
			}
			'w', 'd', 'b' {
				if unfinished && pressed == 'd' { continue }
				// These keys select the original combined modes in one step.
				launch.background = pressed != 'w'
				launch.worktree = pressed != 'd'
			}
			's' {
				launch.isolation = match launch.isolation {
					'default' { 'sandbox' }
					'sandbox' { if command == 'pr-merge' { 'default' } else { 'box' } }
					else { 'default' }
				}
			}
			'p' {
				if command == 'pr-merge' { continue }
				screen.width = 0
				if box := tui_input('Pmai project path or box ID', 'Box: ', launch.box, false) {
					launch.box = if box.trim_space() == '' { default_pmai_box() } else { box.trim_space() }
					launch.isolation = 'box'
				}
			}
			'e' {
				screen.width = 0
				if text := tui_input('Optional context for ${title}', 'Extra context: ', ctx, false) {
					if command == 'pr-merge' { launch.merge_context(ctx, text) }
					ctx = text
				}
			}
			'a', 'A' {
				if launch.isolation == 'box' { continue }
				screen.width = 0
				if selected := choose_run_agent(agent) { agent_override = selected }
			}
			',' {
				screen.width = 0
				mut live := map[string]string{}
				updated := settings_tui(mut live, 'ai')
				if 'ai' in updated { default_agent, agent_override = gsadv.project_setting('ai'), '' }
				if 'ai_execution' in updated { launch.background = gsadv.project_setting('ai_execution') == 'background' }
				if 'ai_checkout' in updated { launch.worktree = gsadv.project_setting('ai_checkout') == 'worktree' }
				if 'ai_isolation' in updated { launch.isolation = launch_isolation() }
				if 'pmai_box' in updated { launch.box = default_pmai_box() }
			}
			else {}
		}
	}
	return none
}
