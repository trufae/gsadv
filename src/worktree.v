module main

import json2
import os
import rand

fn prepare_worktree(dir string) ! {
	session := read_edit_session(dir)!
	root := git_checkout_root() or { return error('--worktree requires a Git checkout with a commit') }
	if session.kind == 'issue-fix' {
		verify_issue_checkout(repository_location(session.repo, session.provider, session.host)!)!
	}
	path, branch := create_worktree(root, '${session.kind}-${rand.ulid().to_lower()}', 'HEAD')!
	eprintln('Worktree: ${path} (branch ${branch})')
	write_private_file(os.join_path(dir, 'session.json'), json2.encode(EditSession{
		...session
		worktree: path
		branch: branch
	}))!
}

fn create_worktree(root string, name string, revision string) !(string, string) {
	configured := os.expand_tilde_to_home(project_setting('worktree_dir'))
	base := if configured == '' {
		'/tmp'
	} else if os.is_abs_path(configured) {
		configured
	} else {
		os.join_path(os.dir(settings_path()), configured)
	}
	os.mkdir_all(base, mode: 0o700)!
	branch := 'gsadv/${name}'
	path := os.join_path(os.real_path(base), 'gsadv-${name}')
	os.mkdir(path, mode: 0o700)!
	result := os.exec(['git', '-C', root, '-c', 'core.hooksPath=/dev/null', 'worktree', 'add', '-b', branch, '--', path, revision])
	if result.exit_code != 0 {
		os.rmdir(path) or {}
		return error('could not create worktree at ${path}: ${result.output.trim_space()}')
	}
	return path, branch
}

fn pr_fetch_args(remote string, refspec string) []string {
	return ['fetch', '--no-tags', '--no-recurse-submodules', '--no-write-fetch-head', '--refmap=',
		'--', remote, refspec]
}

fn (session EditSession) agent_cwd() string {
	if session.worktree != '' { return session.worktree }
	return if session.cwd == '' { os.getwd() } else { session.cwd }
}

fn enter_agent_checkout(session EditSession) ! {
	if session.worktree == '' && session.cwd == '' { return }
	path := session.agent_cwd()
	os.chdir(path) or { return error('cannot enter saved agent directory ${path}: ${err}') }
	if session.worktree == '' { return }
	root := git_checkout_root() or { '' }
	if root == '' || os.real_path(root) != session.worktree {
		return error('saved worktree is no longer a Git checkout: ${session.worktree}')
	}
}
