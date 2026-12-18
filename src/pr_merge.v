module main

import gsadv { AgentRun, EditSession, Repository }
import crypto.sha256
import os
import os.filelock
import time

const prompt_pr_merge = $embed_file('prompts/pr_merge.txt').to_string().trim_right('\n')
const prompt_pr_single = $embed_file('prompts/pr_merge_single.txt').to_string().trim_right('\n')
const prompt_pr_follow_up = $embed_file('prompts/pr_merge_follow_up.txt').to_string().trim_right('\n')

fn start_pr_merge(api Repository, input string, ctx string, follow_up_commit bool) !string {
	s := api.discussion_source(input, .pulls)!
	api.checkout_remote(os.getwd()) or {
		return error('Run pr-merge in a Git checkout with a remote for ${api.url()}')
	}
	target := api.discussion_source(s.ref.u64().str(), .pulls)!
	return gsadv.start_session(EditSession{
		repo: api.repo, id: target.url, kind: 'pr-merge', provider: api.provider, host: api.host
		advisory_label: gsadv.gitlab_advisory_label(), follow_up_commit: follow_up_commit
	}, ctx, '')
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

fn pr_merge_messages(reply string, split bool) !(string, string) {
	parts := reply.split('\nFollow-up message:\n')
	message := parts[0].all_after_first('\n').trim_space()
	if !parts[0].starts_with('Commit message:\n') || message == '' || message.starts_with('```') {
		return error('The agent did not return a plain commit message')
	}
	if !split && parts.len > 1 { return error('A second commit requires --follow-up-commit') }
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
	if os.exists(os.join_path(git_dir, 'SQUASH_MSG')) {
		checkout := os.getwd()
		extra := if session.follow_up_commit { ' --follow-up-commit' } else { '' }
		mut msg := 'An unfinished squash exists in ${checkout}. Inspect git status, git diff --cached and git diff.\n' +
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

fn run_pr_merge(path string, mut run AgentRun, session EditSession) ! {
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	target := api.discussion_source(session.id, .pulls)!
	checkout := gsadv.git_checkout_root() or { return error('pr-merge requires a Git checkout with a commit') }
	os.chdir(checkout)!
	git_dir := os.real_path(pr_merge_git('rev-parse', '--absolute-git-dir')!)
	lock_path := os.join_path(gsadv.agent_runs_dir(), 'checkout-locks', sha256.hexhash(git_dir))
	os.mkdir_all(os.dir(lock_path), mode: 0o700)!
	mut lock_file := os.open_file(lock_path, 'ab', 0o600)!
	lock_file.close()
	mut guard := filelock.new_file(lock_path)
	if !guard.try_acquire() { return error('A PR/MR merge is already running in ${checkout}') }
	defer { guard.release() }
	check_pr_merge_checkout(git_dir, session)!
	branch := pr_merge_git('symbolic-ref', 'HEAD') or { return error('Check out a branch or choose a new worktree') }
	base := pr_merge_git('rev-parse', '--verify', 'HEAD')!
	remote := api.checkout_remote(checkout) or { return error('No remote for ${api.url()} in ${checkout}') }
	ref := 'refs/gsadv/${run.id}'
	defer { pr_merge_git('update-ref', '-d', ref) or {} }
	println('Fetching ${target.url} into ${checkout}')
	fetch_pr_merge_head(path, run, remote, api.pr_head_ref(target.ref), ref)!
	head := pr_merge_git('rev-parse', '--verify', '${ref}^{commit}')!
	comments := if session.follow_up_commit {
		api.source_comments(target) or { return error('Could not read the PR/MR discussion for follow-ups: ${err}') }
	} else { '' }
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	check_pr_merge_checkout(git_dir, session)!
	if pr_merge_git('symbolic-ref', 'HEAD')! != branch || pr_merge_git('rev-parse', 'HEAD')! != base {
		return error('The checked-out branch or its HEAD changed while fetching')
	}
	squash := os.exec(['git', 'merge', '--squash', '--no-commit', '--no-autostash', '--no-overwrite-ignore', '--', head])
	println(squash.output.trim_space())
	conflicts := pr_merge_git('diff', '--name-only', '--diff-filter=U')!
	if squash.exit_code != 0 && conflicts == '' { return error('Git could not squash ${target.url}: ${squash.output.trim_space()}') }
	if conflicts == '' && pr_merge_git('diff', '--cached', '--name-only')! == '' {
		// A successful squash can write a message even when it leaves the index unchanged.
		squash_message := os.join_path(git_dir, 'SQUASH_MSG')
		if os.is_file(squash_message) { os.rm(squash_message)! }
		return error('The PR/MR has no changes to squash onto this branch')
	}
	if session.follow_up_commit && conflicts != '' {
		return error('A separate follow-up commit requires a clean squash. Resolve the conflicts in ${checkout} or retry with one commit in a new worktree.')
	}
	squash_tree := if session.follow_up_commit { pr_merge_git('write-tree')! } else { '' }
	authors := pr_merge_authors(base, head)!
	dir := run.recovery
	ctx := os.read_file(os.join_path(dir, 'original.md'))!
	gsadv.write_private_file(os.join_path(dir, 'prompt.txt'), render(prompt_pr_merge, {
		'url': target.url
		'head': head
		'base': base
		'branch': branch
		'conflicts': if conflicts == '' { 'None' } else { conflicts }
		'mode': if session.follow_up_commit { prompt_pr_follow_up } else { prompt_pr_single }
		'discussion': comments
		'ctx': ctx
	}))!
	run_agent(path, mut run, AgentInvocation{edits: true})!
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	if pr_merge_git('symbolic-ref', 'HEAD')! != branch || pr_merge_git('rev-parse', 'HEAD')! != base {
		return error('The agent changed the branch or HEAD. Inspect ${checkout} before continuing.')
	}
	check_pr_merge_operations(git_dir)!
	reply := os.read_file(os.join_path(dir, 'reply.txt'))!.replace('\r\n', '\n').trim_space()
	if reply.starts_with('Blocked:') { return error(reply) }
	if pr_merge_git('ls-files', '--unmerged')! != '' { return error('The squash still has unresolved conflicts') }
	if pr_merge_git('diff', '--name-only', '--ignore-submodules=none')! != '' {
		return error('The squash has unstaged tracked changes. Review git diff --cached and git diff separately. No commit was made.')
	}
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
	commit_pr_squash(squash_tree, authors[0], message_path)!
	commit := pr_merge_result(branch, base, squash_tree)!
	saved_message := pr_merge_git('log', '-1', '--format=%B', commit)!
	mut result := '✅ Squashed ${target.url} into ${commit} on ${branch.all_after_first('refs/heads/')}\nCheckout: ${checkout}\n\n${saved_message}\n'
	mut last := commit
	if session.follow_up_commit {
		println('Squash committed as ${commit}. Preparing the local follow-up in ${checkout}.')
		gsadv.write_private_file(os.join_path(dir, 'squash.commit'), commit)!
		check_pr_merge_operations(git_dir)!
		if pr_merge_git('write-tree')! != final_tree || pr_merge_git('symbolic-ref', 'HEAD')! != branch
			|| pr_merge_git('rev-parse', 'HEAD')! != commit {
			return error('The index, branch or HEAD changed after the squash. Inspect ${checkout} before committing the follow-up.')
		}
		if stop_requested(run, path) { return error_with_code('Interrupted after the squash. Review the staged follow-up in ${checkout}.', 130) }
		output := pr_merge_git('commit', '--cleanup=whitespace', '--file', follow_up_path) or {
			return error('Squash ${commit} succeeded. The follow-up commit failed in ${checkout}: ${err}')
		}
		println(output)
		last = pr_merge_result(branch, commit, final_tree)!
		result += '\nFollow-up commit: ${last}\n\n' + pr_merge_git('log', '-1', '--format=%B', last)! + '\n'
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
