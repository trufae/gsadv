module main

import gsadv { AgentRun, EditSession, Repository }
import crypto.sha256
import os
import os.filelock
import time

const prompt_pr_merge = $embed_file('prompts/pr_merge.txt').to_string().trim_right('\n')

fn start_pr_merge(api Repository, input string, ctx string) !string {
	s := api.discussion_source(input, .pulls)!
	api.checkout_remote(os.getwd()) or {
		return error('Run pr-merge in a Git checkout with a remote for ${api.url()}')
	}
	target := api.discussion_source(s.ref.u64().str(), .pulls)!
	return gsadv.start_edit(api, target.url, 'pr-merge', ctx, '')
}

fn pr_merge_git(args ...string) !string {
	result := os.exec(['git', ...args])
	if result.exit_code != 0 { return error('git ${args[0]} failed: ${result.output.trim_space()}') }
	return result.output.trim_right('\r\n')
}

fn check_pr_merge_operations(git_dir string) ! {
	for marker in ['MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-apply', 'rebase-merge', 'sequencer'] {
		if os.exists(os.join_path(git_dir, marker)) {
			return error('Finish the existing Git operation or choose a new worktree')
		}
	}
}

fn check_pr_merge_checkout(git_dir string) ! {
	check_pr_merge_operations(git_dir)!
	if os.exists(os.join_path(git_dir, 'SQUASH_MSG')) {
		return error('Finish the existing squash or choose a new worktree')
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
	check_pr_merge_checkout(git_dir)!
	branch := pr_merge_git('symbolic-ref', 'HEAD') or { return error('Check out a branch or choose a new worktree') }
	base := pr_merge_git('rev-parse', '--verify', 'HEAD')!
	remote := api.checkout_remote(checkout) or { return error('No remote for ${api.url()} in ${checkout}') }
	ref := 'refs/gsadv/${run.id}'
	defer { pr_merge_git('update-ref', '-d', ref) or {} }
	println('Fetching ${target.url} into ${checkout}')
	fetch_pr_merge_head(path, run, remote, api.pr_head_ref(target.ref), ref)!
	head := pr_merge_git('rev-parse', '--verify', '${ref}^{commit}')!
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	check_pr_merge_checkout(git_dir)!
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
	authors := pr_merge_authors(base, head)!
	dir := run.recovery
	ctx := os.read_file(os.join_path(dir, 'original.md'))!
	gsadv.write_private_file(os.join_path(dir, 'prompt.txt'), render(prompt_pr_merge, {
		'url': target.url
		'head': head
		'base': base
		'branch': branch
		'conflicts': if conflicts == '' { 'None' } else { conflicts }
		'ctx': ctx
	}))!
	run_agent(path, mut run, AgentInvocation{edits: true})!
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	if pr_merge_git('symbolic-ref', 'HEAD')! != branch || pr_merge_git('rev-parse', 'HEAD')! != base {
		return error('The agent changed the branch or HEAD. Inspect ${checkout} before continuing.')
	}
	check_pr_merge_operations(git_dir)!
	if pr_merge_git('ls-files', '--unmerged')! != '' { return error('The squash still has unresolved conflicts') }
	if pr_merge_git('diff', '--name-only', '--ignore-submodules=none')! != '' {
		return error('The squash has unstaged tracked changes. Review and stage them before committing.')
	}
	if pr_merge_git('diff', '--cached', '--name-only')! == '' { return error('No staged changes to commit') }
	reply := os.read_file(os.join_path(dir, 'reply.txt'))!.replace('\r\n', '\n').trim_space()
	message := reply.all_after_first('\n').trim_space()
	if reply.starts_with('Blocked:') { return error(reply) }
	if !reply.starts_with('Commit message:\n') || message == '' || message.starts_with('```') {
		return error('The agent did not return a plain commit message')
	}
	message_path := os.join_path(dir, 'edit.md')
	mut commit_message := message + '\n'
	if authors.len > 1 {
		commit_message += '\n' + authors[1..].map('Co-authored-by: ${it}').join('\n') + '\n'
	}
	gsadv.write_private_file(message_path, commit_message)!
	if stop_requested(run, path) { return error_with_code('Merge interrupted', 130) }
	println(pr_merge_git('commit', '--cleanup=whitespace', '--author', authors[0], '--file', message_path)!)
	commit := pr_merge_git('rev-parse', 'HEAD')!
	if pr_merge_git('symbolic-ref', 'HEAD')! != branch || pr_merge_git('rev-list', '--parents', '-1', commit)! != '${commit} ${base}' {
		return error('The result is not a single commit on the starting branch. Inspect ${checkout}.')
	}
	saved_message := pr_merge_git('log', '-1', '--format=%B', commit)!
	result := '✅ Squashed ${target.url} into ${commit} on ${branch.all_after_first('refs/heads/')}\nCheckout: ${checkout}\n\n${saved_message}\n'
	gsadv.write_private_file(os.join_path(dir, 'result.md'), result)!
	gsadv.write_private_file(os.join_path(dir, 'result.commit'), commit) or { eprintln('Could not save result commit reference: ${err}') }
	if run.detached { print(result) }
}

fn show_pr_merge(dir string, session EditSession) ! {
	result := os.read_file(os.join_path(dir, 'result.md')) or { '' }
	if result != '' { return write_cli_output(result) }
	println('Checkout: ${session.agent_cwd()}\nInspect Git status in this checkout to see any staged changes or conflicts.')
	message := os.read_file(os.join_path(dir, 'reply.txt')) or { '' }
	if message.trim_space() != '' { println('\nSaved agent reply:\n${message}') }
}
