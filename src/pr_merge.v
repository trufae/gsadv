module main

import gsadv { AgentRun, EditSession, Repository }
import crypto.sha256
import os
import os.filelock
import time

const prompt_pr_resolve = $embed_file('prompts/pr_resolve.txt').to_string().trim_right('\n')
const prompt_pr_merge = $embed_file('prompts/pr_merge.txt').to_string().trim_right('\n')
const prompt_pr_single = $embed_file('prompts/pr_merge_single.txt').to_string().trim_right('\n')
const prompt_pr_follow_up = $embed_file('prompts/pr_merge_follow_up.txt').to_string().trim_right('\n')

// Only the user's merge context can request another commit or supply its
// author. An empty identity means the local Git author, none means no request.
fn requested_follow_up(ctx string) ?string {
	words := ctx.fields()
	tokens := words.map(it.to_lower().trim('.,:;!?'))
	mut requested := false
	mut sentence := 0
	for i, word in tokens {
		if i > 0 && words[i - 1].trim_right('.!?;') != words[i - 1] { sentence = i }
		if i == sentence || word !in ['commit', 'commits'] { continue }
		if word == 'commits' {
			if tokens[i - 1] !in ['two', '2'] { continue }
		} else if tokens[i - 1] !in ['second', '2nd', 'follow-up', 'followup', 'separate', 'another', 'extra', 'own'] {
			continue
		}
		mut start := i - 1
		if start > sentence && tokens[start - 1] in ['a', 'an', 'the', 'its', 'their'] { start-- }
		// Require a directive, not a reference to a commit in PR history.
		if start > sentence && tokens[start - 1] !in ['make', 'create', 'add', 'write', 'do', 'use', 'want',
			'need', 'prepare', 'in', 'into', 'as'] { continue }
		if !requested && start > sentence && tokens[start - 1] == 'in' && tokens[start] == 'the' { continue }
		if tokens[sentence..start].any(it in ['no', 'not', "don't", 'never', 'avoid', 'without']) { continue }
		requested = true
		mut rest := i + 1
		if rest + 1 < tokens.len && tokens[rest] == 'with' && tokens[rest + 1] == 'author' {
			rest += 2
		} else {
			if rest < tokens.len && tokens[rest] == 'authored' { rest++ }
			if rest >= tokens.len || tokens[rest] !in ['as', 'by'] { continue }
			rest++
		}
		if rest < tokens.len && tokens[rest] in ['me', 'myself'] { return '' }
		// Keep incomplete identities visible for correction before launching.
		value := words[rest..].join(' ').trim_left("`'\"")
		if end := value.index('>') { return value[..end + 1] }
		return if value == '' { '?' } else { value }
	}
	if requested { return '' }
	return none
}

// A bare name passed to git commit --author can match an unrelated author
// in the repository history. Require an explicit identity instead.
fn follow_up_identity(value string) !string {
	author := value.trim_space()
	name := author.all_before('<').trim_space()
	email := author.all_after_first('<').all_before('>')
	if value.bytes().any(it < 32 || it == 127) || name == '' || author.count('<') != 1
		|| author.count('>') != 1 || !author.ends_with('>') || email.contains(' ')
		|| email.count('@') != 1 || email.starts_with('@') || email.ends_with('@') {
		return error('Use Name <email> for the follow-up author, for example Alex Chen <alex@example.com>')
	}
	return '${name} <${email}>'
}

fn start_pr_merge(api Repository, cli Cli) !string {
	s := api.discussion_source(cli.target(), .pulls)!
	ctx := cli.context()
	mut split := cli.has('follow-up-commit', 'follow-up-author')
	mut author := if value := cli.options['follow-up-author'] { follow_up_identity(value)! } else { '' }
	root := gsadv.git_checkout_root() or { return error('pr-merge requires a Git checkout with a commit') }
	api.checkout_remote(root) or {
		return error('Run pr-merge in a Git checkout with a remote for ${api.url()}')
	}
	branch := pr_merge_git('branch', '--show-current')!
	if selected := os.getenv_opt('_GSADV_MERGE_BRANCH') {
		os.unsetenv('_GSADV_MERGE_BRANCH')
		if selected != branch {
			return error('The branch changed since the merge panel opened. Reopen it to select the destination.')
		}
	} else if !cli.has('follow-up-author') {
		// The TUI already applied the context and let the user override it.
		if requested := requested_follow_up(ctx) {
			split = true
			if requested != '' { author = follow_up_identity(requested)! }
		}
	}
	target := api.discussion_source(s.ref.u64().str(), .pulls)!
	return gsadv.start_session(EditSession{
		repo: api.repo, id: target.url, kind: 'pr-merge', provider: api.provider, host: api.host
		cwd: os.real_path(root), branch: branch
		advisory_label: gsadv.gitlab_advisory_label()
		reuse_squash: cli.has('reuse-squash')
		follow_up_commit: split
		follow_up_author: author
	}, ctx, '')
}

// The launch panel selects the destination. A worker or saved retry must never
// adopt a different checkout or branch just because it has the same HEAD.
fn verify_pr_merge_target(checkout string, branch string, head string) ! {
	root := gsadv.git_checkout_root() or { return error('The selected checkout is no longer available: ${checkout}') }
	if os.real_path(root) != checkout || pr_merge_git('symbolic-ref', 'HEAD')! != branch
		|| pr_merge_git('rev-parse', '--verify', 'HEAD')! != head {
		return error('The selected checkout, branch or HEAD changed. Expected ${branch} at ${head} in ${checkout}.')
	}
}

fn pr_merge_git(args ...string) !string {
	return pr_merge_index_git('', ...args)
}

fn pr_merge_index_git(index string, args ...string) !string {
	cmd := if index == '' { ['git'] } else { ['env', 'GIT_INDEX_FILE=${index}', 'git'] }
	result := os.exec([...cmd, ...args])
	if result.exit_code != 0 { return error('git ${args[0]} failed: ${result.output.trim_space()}') }
	return result.output.trim_right('\r\n')
}

const merge_mode_conflict = 'One squash commit was selected, but the agent requested two. No commit was made.\n' +
	'Use o for a local follow-up (--follow-up-commit) or u in the launch panel to set its author (--follow-up-author "Name <email>").'

fn pr_merge_blocked(reply string, split bool) string {
	if !split && reply.starts_with('Blocked: Select the follow-up commit option') {
		return merge_mode_conflict
	}
	return reply
}

fn pr_merge_messages(reply string, split bool) !(string, string) {
	parts := reply.split('\nFollow-up message:\n')
	message := parts[0].all_after_first('\n').trim_space()
	if !parts[0].starts_with('Commit message:\n') || message == '' || message.starts_with('```') {
		return error('The agent did not return a plain commit message')
	}
	if !split && parts.len > 1 { return error(merge_mode_conflict) }
	follow_up := if parts.len == 2 { parts[1].trim_space() } else { '' }
	if split && (follow_up == '' || follow_up.starts_with('```')) {
		return error('The agent did not return a plain follow-up message')
	}
	return message, follow_up
}

// Keep the agent's staged edits in the real index while committing the original
// PR tree through a private index. Neither commit sweeps up unstaged files.
fn commit_pr_squash(tree string, author string, message_path string) ! {
	mut index := ''
	if tree != '' {
		index = os.join_path(gsadv.create_temp_dir('gsadv-index-')!, 'index')
	}
	defer { if index != '' { os.rmdir_all(os.dir(index)) or {} } }
	if index != '' { pr_merge_index_git(index, 'read-tree', tree)! }
	println(pr_merge_index_git(index, 'commit', '--cleanup=whitespace', '--author', author, '--file', message_path)!)
}

fn pr_merge_result(branch string, parent string, tree string) !string {
	commit := pr_merge_git('rev-parse', 'HEAD')!
	if pr_merge_git('symbolic-ref', 'HEAD')! != branch
		|| pr_merge_git('rev-list', '--parents', '-1', commit)! != '${commit} ${parent}'
		|| (tree != '' && pr_merge_git('rev-parse', '${commit}^{tree}')! != tree) {
		return error('Unexpected commit, branch or tree. Inspect ${os.getwd()} before continuing.')
	}
	return commit
}

fn check_pr_merge_operations(git_dir string) ! {
	for marker in ['MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-apply', 'rebase-merge', 'sequencer'] {
		if os.exists(os.join_path(git_dir, marker)) {
			return error('Finish the existing Git operation or choose a new worktree')
		}
	}
}

// A retry that stopped before the agent ran has no reply of its own. Look up
// the earlier run only for inspection, never as permission to change the index.
fn previous_pr_merge(checkout string, target string) ?AgentRun {
	git_dir := pr_merge_git('-C', checkout, 'rev-parse', '--absolute-git-dir') or { return none }
	if !os.is_file(os.join_path(git_dir, 'SQUASH_MSG')) { return none }
	base := local_commit_sha_at(checkout)
	if base == '' { return none }
	for run in gsadv.agent_runs() or { return none } {
		if run.kind != 'pr-merge' || run.target != target || run.base_commit != base
			|| run.state !in ['failed', 'interrupted', 'lost']
			|| !os.is_file(os.join_path(run.recovery, 'reply.txt'))
			|| !os.is_file(os.join_path(run.recovery, 'session.json')) { continue }
		previous := pr_merge_git('-C', run.cwd, 'rev-parse', '--absolute-git-dir') or { continue }
		if previous == git_dir { return run }
	}
	return none
}

fn check_pr_merge_checkout(git_dir string, session EditSession) ! {
	check_pr_merge_operations(git_dir)!
	pending := os.is_file(os.join_path(git_dir, 'SQUASH_MSG'))
	if session.reuse_squash {
		if !pending { return error('No unfinished squash in this checkout. Launch a new merge instead.') }
		if pr_merge_git('ls-files', '--unmerged')! != '' || pr_merge_git('diff', '--name-only', '--ignore-submodules=none')! != '' {
			return error('Cannot reuse a squash with conflicts or unstaged edits. Inspect git status or choose a new worktree.')
		}
		return
	}
	if pending {
		checkout := os.getwd()
		extra := if session.follow_up_author != '' {
			' --follow-up-author ${os.quoted_path(session.follow_up_author)}'
		} else if session.follow_up_commit { ' --follow-up-commit' } else { '' }
		mut msg := 'An unfinished squash exists in ${checkout}. Inspect git status, git diff --cached and git diff.\n' +
			'To continue an unchanged squash here: gsadv pr-merge ${os.quoted_path(session.id)} --reuse-squash${extra}\n' +
			'To start separately: gsadv pr-merge ${os.quoted_path(session.id)} --worktree${extra}'
		if previous := previous_pr_merge(checkout, session.id) {
			msg += '\nEarlier run ${previous.id}: gsadv resume ${os.quoted_path(previous.recovery)}'
		}
		return error(msg)
	}
	if pr_merge_git('status', '--porcelain', '--untracked-files=no', '--ignore-submodules=none')! != '' {
		return error('Clean the tracked changes in this checkout or choose a new worktree')
	}
}

// Compare the entire index with a fresh merge of the fetched head. This
// also protects older attempts that never saved a squash tree or agent reply.
fn verify_staged_squash(base string, head string) ! {
	expected := pr_merge_git('merge-tree', '--write-tree', base, head) or {
		return error('Could not verify a clean squash with git merge-tree. Choose a new worktree or inspect the checkout.\n${err}')
	}
	if expected != pr_merge_git('write-tree')! || expected == pr_merge_git('rev-parse', '${base}^{tree}')! {
		return error('The staged changes do not match the current PR/MR squash. Inspect git diff --cached or choose a new worktree.')
	}
}

fn pr_merge_authors(base string, head string) ![]string {
	author_format := '--format=%an <%ae>%n%(trailers:key=Co-authored-by,valueonly,unfold=true)'
	mut identities := pr_merge_git('log', '--no-show-signature', '--reverse', '--topo-order',
		'--no-merges', author_format, '${base}..${head}', '--')!
	if identities == '' {
		identities = pr_merge_git('log', '--no-show-signature', '-1', author_format, head, '--')!
	}
	mut authors := []string{}
	for line in identities.split_into_lines() {
		identity := line.trim_space()
		if identity != '' && identity !in authors { authors << identity }
	}
	if authors.len == 0 { return error('Could not read the source commit author') }
	return authors
}

// Fetch into a run-specific ref so fetches in other worktrees cannot change the input.
fn fetch_pr_merge_head(path string, run AgentRun, remote string, source string, dest string) ! {
	mut process := os.new_process('git')
	process.set_args(pr_fetch_args(remote, '${source}:${dest}'))
	mut env := os.environ()
	env['GIT_TERMINAL_PROMPT'] = '0'
	process.set_environment(env)
	process.set_stdin_path('/dev/null')
	process.use_pgroup = true
	process.run()
	defer { process.close() }
	if process.pid <= 1 { return error('Could not start git fetch') }
	for process.is_alive() {
		if stop_requested(run, path) {
			C.kill(-process.pid, int(os.Signal.kill))
			process.wait()
			return error_with_code('Fetch interrupted', 130)
		}
		time.sleep(agent_poll)
	}
	if process.code != 0 { return error('Could not fetch ${source} from ${remote} (git exit ${process.code})') }
}

// Replay onto the index without moving HEAD or creating a sequencer. A
// non-linear request may contain manual merge resolutions. Replay its net
// change once so flattening its history cannot silently discard those edits.
fn pr_replay_commits(base string, head string) ![]string {
	common := pr_merge_git('merge-base', '--all', base, head)!
	if common.contains('\n') { return error('Multiple merge bases. Rebase the source branch before retrying.') }
	history := pr_merge_git('rev-list', '--reverse', '--topo-order', '--parents',
		'--right-only', '--cherry-pick', '${base}...${head}', '--')!
	mut commits := []string{}
	for line in history.split_into_lines() {
		if line.fields().len > 2 {
			tree := pr_merge_git('rev-parse', '${head}^{tree}')!
			return [pr_merge_git('commit-tree', tree, '-p', common, '-m', 'Replay PR/MR changes from ${head}')!]
		}
		if line != '' { commits << line.all_before(' ') }
	}
	return commits
}

// cherry-pick can overwrite ignored files. Include ignored paths in the
// untracked check, including file/directory collisions.
fn check_pr_replay_paths(commit string) ! {
	added := pr_merge_git('diff', '--name-only', '--no-renames', '--diff-filter=A', '-z',
		'${commit}^', commit, '--')!
	if added == '' { return }
	// Avoid scanning ignored build directories when all destinations are new.
	mut candidates := []string{}
	for name in added.split('\x00') {
		if name == '' { continue }
		mut path := name
		for path != '.' {
			if os.is_link(path) || (os.exists(path) && (path == name || !os.is_dir(path))) {
				candidates << path
				break
			}
			path = os.dir(path)
		}
	}
	if candidates.len == 0 { return }
	args := ['--literal-pathspecs', 'ls-files', '--others', '-z', '--', ...candidates]
	untracked := pr_merge_git(...args)!
	if untracked != '' {
		return error('Cannot replay ${commit} over an untracked or ignored path: ${untracked.all_before('\x00')}')
	}
}

fn check_pr_resolution() ! {
	if pr_merge_git('ls-files', '--unmerged')! != '' { return error('The squash still has unresolved conflicts') }
	check := os.exec(['env', 'LC_ALL=C', 'git', 'diff', '--cached', '--check', '--no-color'])
	if check.output.contains('leftover conflict marker') { return error('Staged changes still contain conflict markers') }
	if check.exit_code !in [0, 2] { return error('Could not check staged conflict markers: ${check.output}') }
	if pr_merge_git('diff', '--name-only', '--ignore-submodules=none')! != '' {
		return error('The squash has unstaged tracked changes. Review git diff --cached and git diff separately. No commit was made.')
	}
}

fn run_pr_merge(path string, mut run AgentRun, session EditSession) ! {
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	target := api.discussion_source(session.id, .pulls)!
	checkout := run.cwd
	if run.branch == '' { return error('Check out a branch and relaunch the merge or choose a new worktree') }
	branch := 'refs/heads/${run.branch}'
	base := run.base_commit
	verify_pr_merge_target(checkout, branch, base)!
	git_dir := os.real_path(pr_merge_git('rev-parse', '--absolute-git-dir')!)
	lock_path := os.join_path(gsadv.agent_runs_dir(), 'checkout-locks', sha256.hexhash(git_dir))
	os.mkdir_all(os.dir(lock_path), mode: 0o700)!
	mut lock_file := os.open_file(lock_path, 'ab', 0o600)!
	lock_file.close()
	mut guard := filelock.new_file(lock_path)
	if !guard.try_acquire() { return error('A PR/MR merge is already running in ${checkout}') }
	defer { guard.release() }
	check_pr_merge_checkout(git_dir, session)!
	remote := api.checkout_remote(checkout) or { return error('No remote for ${api.url()} in ${checkout}') }
	ref := 'refs/gsadv/${run.id}'
	defer { pr_merge_git('update-ref', '-d', ref) or {} }
	destination := if run.worktree == '' { 'Current checkout' } else { 'Separate worktree' }
	println('${destination}: ${checkout} (commit to ${run.branch})')
	println('Fetching ${target.url} into ${checkout}')
	fetch_pr_merge_head(path, run, remote, api.pr_head_ref(target.ref), ref)!
	head := pr_merge_git('rev-parse', '--verify', '${ref}^{commit}')!
	comments := if session.follow_up_commit {
		api.source_comments(target) or { return error('Could not read the PR/MR discussion for follow-ups: ${err}') }
	} else { '' }
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	check_pr_merge_checkout(git_dir, session)!
	verify_pr_merge_target(checkout, branch, base)!
	authors := pr_merge_authors(base, head)!
	dir := run.recovery
	ctx := os.read_file(os.join_path(dir, 'original.md'))!
	commits := if session.reuse_squash {
		verify_staged_squash(base, head)!
		println('Continuing the verified staged squash on ${run.branch}.')
		[]string{}
	} else {
		pr_replay_commits(base, head)!
	}
	marker := os.join_path(git_dir, 'SQUASH_MSG')
	for i, commit in commits {
		if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
		check_pr_replay_paths(commit)!
		verify_pr_merge_target(checkout, branch, base)!
		println('Replaying ${commit} (${i + 1}/${commits.len})')
		pick := os.exec(['git', '-c', 'rerere.autoupdate=false', 'cherry-pick', '--no-commit', commit])
		if pick.output != '' { println(pick.output.trim_space()) }
		conflicts := pr_merge_git('diff', '--name-only', '--diff-filter=U')!
		if pick.exit_code != 0 && conflicts == '' { return error('Could not replay ${commit}: ${pick.output.trim_space()}') }
		if i == 0 { gsadv.write_private_file(marker, 'Replaying ${target.url} onto ${base}\n')! }
		if conflicts == '' { continue }
		gsadv.write_private_file(os.join_path(dir, 'prompt.txt'), render(prompt_pr_resolve, {
			'url': target.url
			'commit': commit
			'base': base
			'branch': branch
			'checkout': checkout
			'destination': destination
			'conflicts': conflicts
			'ctx': ctx
		}))!
		verify_pr_merge_target(checkout, branch, base)!
		run_agent(path, mut run, AgentInvocation{edits: true, resolving: true})!
		verify_pr_merge_target(checkout, branch, base)!
		check_pr_merge_operations(git_dir)!
		resolution := os.read_file(os.join_path(dir, 'reply.txt'))!.trim_space()
		if resolution.starts_with('Blocked:') { return error(resolution) }
		check_pr_resolution()!
		if resolution != 'Resolved' { return error('The agent did not confirm conflict resolution for ${commit}') }
	}
	if pr_merge_git('diff', '--cached', '--name-only')! == '' {
		if commits.len > 0 { os.rm(marker)! }
		return error('The PR/MR has no changes to squash onto this branch')
	}
	check_pr_resolution()!
	squash_tree := if session.follow_up_commit { pr_merge_git('write-tree')! } else { '' }
	gsadv.write_private_file(os.join_path(dir, 'prompt.txt'), render(prompt_pr_merge, {
		'url': target.url
		'head': head
		'base': base
		'branch': branch
		'checkout': checkout
		'destination': destination
		'mode': if session.follow_up_commit {
			render(prompt_pr_follow_up, {
				'author': if session.follow_up_author == '' { 'the local Git author' } else { session.follow_up_author }
			})
		} else { prompt_pr_single }
		'discussion': comments
		'ctx': ctx
	}))!
	verify_pr_merge_target(checkout, branch, base)!
	run_agent(path, mut run, AgentInvocation{edits: true})!
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	verify_pr_merge_target(checkout, branch, base)!
	check_pr_merge_operations(git_dir)!
	reply := os.read_file(os.join_path(dir, 'reply.txt'))!.replace('\r\n', '\n').trim_space()
	if reply.starts_with('Blocked:') { return error(pr_merge_blocked(reply, session.follow_up_commit)) }
	check_pr_resolution()!
	if pr_merge_git('diff', '--cached', '--name-only')! == '' { return error('No staged changes to commit') }
	message, follow_up := pr_merge_messages(reply, session.follow_up_commit)!
	final_tree := if session.follow_up_commit { pr_merge_git('write-tree')! } else { '' }
	if session.follow_up_commit && final_tree == squash_tree { return error('No follow-up changes were staged. No commit was made.') }
	message_path := os.join_path(dir, 'edit.md')
	mut commit_message := message + '\n'
	if authors.len > 1 {
		commit_message += '\n' + authors[1..].map('Co-authored-by: ${it}').join('\n') + '\n'
	}
	gsadv.write_private_file(message_path, commit_message)!
	follow_up_path := os.join_path(dir, 'follow-up.md')
	if session.follow_up_commit { gsadv.write_private_file(follow_up_path, follow_up + '\n')! }
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	verify_pr_merge_target(checkout, branch, base)!
	commit_pr_squash(squash_tree, authors[0], message_path)!
	commit := pr_merge_result(branch, base, squash_tree)!
	saved_message := pr_merge_git('log', '-1', '--format=%B', commit)!
	location := if run.worktree == '' { 'Current checkout: ${checkout}' } else {
		'Separate worktree: ${checkout}\nThe original branch was left unchanged.'
	}
	mut result := '✅ Squashed ${target.url} into ${commit} on ${run.branch}\n${location}\n\n${saved_message}\n'
	mut last := commit
	if session.follow_up_commit {
		println('Squash committed as ${commit}. Preparing the local follow-up in ${checkout}.')
		gsadv.write_private_file(os.join_path(dir, 'squash.commit'), commit)!
		check_pr_merge_operations(git_dir)!
		verify_pr_merge_target(checkout, branch, commit)!
		if pr_merge_git('write-tree')! != final_tree {
			return error('The index changed after the squash. Inspect ${checkout} before committing the follow-up.')
		}
		if stop_requested(run, path) { return error_with_code('Interrupted after the squash. Review the staged follow-up in ${checkout}.', 130) }
		mut args := ['commit', '--cleanup=whitespace', '--file', follow_up_path]
		if session.follow_up_author != '' { args << ['--author', session.follow_up_author] }
		output := pr_merge_git(...args) or {
			return error('Squash ${commit} succeeded. The follow-up commit failed in ${checkout}: ${err}')
		}
		println(output)
		last = pr_merge_result(branch, commit, final_tree)!
		result += '\nFollow-up commit: ${last}\n' + pr_merge_git('log', '-1', '--format=Follow-up author: %an <%ae>%n%n%B', last)! + '\n'
	}
	gsadv.write_private_file(os.join_path(dir, 'result.md'), result)!
	gsadv.write_private_file(os.join_path(dir, 'result.commit'), last) or { eprintln('Could not save result commit reference: ${err}') }
	if run.detached { print(result) }
}

fn show_pr_merge(dir string, session EditSession) ! {
	result := os.read_file(os.join_path(dir, 'result.md')) or { '' }
	if result != '' { return write_cli_output(result) }
	checkout := session.agent_cwd()
	println('Checkout: ${checkout}')
	if session.follow_up_author != '' { println('Follow-up author: ${session.follow_up_author}') }
	squash := os.read_file(os.join_path(dir, 'squash.commit')) or { '' }
	if squash != '' { println('Squash committed as ${squash}. Check the follow-up before continuing.') }
	status := os.exec(['git', '-C', checkout, '--no-optional-locks', 'status', '--short', '--untracked-files=no'])
	if status.exit_code == 0 && status.output != '' {
		println(status.output.trim_right('\r\n'))
		println('Review staged changes with git diff --cached and unstaged edits with git diff.')
	} else if status.exit_code == 0 {
		println('No tracked changes in this checkout.')
	} else {
		println('Could not inspect Git status: ${status.output.trim_space()}')
	}
	message := os.read_file(os.join_path(dir, 'reply.txt')) or {
		previous := previous_pr_merge(checkout, session.id) or { return }
		println('Earlier run ${previous.id}: ${previous.message}\nRecovery files: ${previous.recovery}')
		os.read_file(os.join_path(previous.recovery, 'reply.txt'))!
	}
	if message.trim_space() != '' { println('\nSaved agent reply:\n${message}') }
}
