module main

import os
import rand

const prompt_pr_chat = $embed_file('prompts/pr_chat.txt').to_string().trim_right('\n')

struct PrChatDetails {
	title string
	description string
	base string
}

fn pr_chat_checkout(api Repository, target Source, root string, remote string, base string) !(string, string, string, string) {
	if !is_full_commit_sha(base) { return error('The forge did not return a comparison base for ${target.url}') }
	name := 'pr-chat-${target.ref}-${rand.ulid().to_lower()}'
	ref := 'refs/gsadv/${name}'
	defer { os.exec(['git', 'update-ref', '-d', ref]) }
	pr_merge_git(...pr_fetch_args(remote, '${api.pr_head_ref(target.ref)}:${ref}'))!
	if local_commit_sha(base) == none { pr_merge_git(...pr_fetch_args(remote, base))! }
	common := pr_merge_git('merge-base', base, ref) or {
		return error('Could not find the PR/MR merge base in this checkout: ${err}')
	}
	if !is_full_commit_sha(common) { return error('Invalid PR/MR merge base returned by Git') }
	range := '${common}..HEAD'
	history := pr_merge_git('log', '--no-show-signature', '--no-color', '--format=%h %s',
		'--max-count=30', '${common}..${ref}', '--')!
	path, branch := create_worktree(root, name, ref)!
	return path, branch, range, history
}

fn cmd_pr_chat(api Repository, input string, ctx string) ! {
	if os.is_atty(0) <= 0 || os.is_atty(1) <= 0 {
		return error('pr-chat requires an interactive terminal')
	}
	agent := project_setting('ai_chat').trim_space()
	if agent == '' { return error('Set GSADV_AI_CHAT to an interactive chat command') }
	target := api.discussion_source(input, .pulls)!
	root := git_checkout_root() or { return error('pr-chat requires a Git checkout') }
	remote := api.checkout_remote(root) or { return error('No remote for ${api.url()} in ${root}') }
	details := api.pr_chat_details(target)!
	path, branch, range, history := pr_chat_checkout(api, target, root, remote, details.base)!
	os.chdir(path)!
	recent := if history == '' { '(no commits ahead of the comparison base)' } else { history#[..12000] }
	prompt := render(prompt_pr_chat, {
		'url': target.url
		'title': details.title#[..1000]
		'description': details.description#[..12000]
		'branch': branch
		'path': path
		'range': range
		'commits': recent
		'ctx': ctx
	})
	display_history := document_lines(recent, .plain).join('\n')
	println('${target.url}\nWorktree: ${path}\nBranch: ${branch}\n\nPR/MR commits (up to 30)\n${display_history}\n\nFull PR/MR commit log: git log --oneline ${range}\n')
	os.flush()
	if sh('exec ${agent} "\$1"', prompt) != 0 {
		return error('Interactive chat exited unsuccessfully. Worktree kept at ${path}')
	}
}
