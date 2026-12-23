module main

import gsadv
import os

const help = 'Usage: gsadv [-r namespace/repo|url] [--provider github|gitlab] [--host hostname] [--remote name] [--label label] [--grep regex] [command] [args]
  --version, -v, version   print the tool version
  -U, update               pull and rebuild the installed source checkout
  tui [label]              advisories, commits, issues, PRs/MRs, reports, follow-ups, unstaged reviews and agents (default)
  ls [state]               GitHub advisories or GitLab disclosure issues (opened/closed)
  search-advisories [state] --keyword <text>
                           search advisory summaries and descriptions
  search-reports --keyword <text> [--include-attic]
                           search local ANTFIND report metadata
  log                     list matching commits and their advisories
  issues [label] [--kind all|issue|pr] [--state all|open|closed] [--mark kind]
                           list tracker items (default: all types, states and labels)
  prs [--state all|open|closed|merged] [--mark kind] list pull/merge requests
  issue <URL|number>       print issue and discussion
  pr <URL|number> [--diff] print pull/merge request discussion or raw diff
  close <issue|PR/MR URL> [text] close with an optional discussion comment
  close --kind issue|pr <number> [text] close by number in the selected repository
  watch [--kind all|issue|pr] [--name name] [--include-existing] [--new-only]
                           poll for tracker changes and advance a local checkpoint
  new                     write a draft by hand in \$EDITOR from a template
  new <commit|url> [context] analyze a commit, issue or PR/MR with AI and create a draft
  import <commit|ADVISORY.md|REPORT.md> edit the ADVISORY.md of a finding, found by
                          the finding ID in a fix commit message, and create a draft
  new --file <path|->      create a draft from reviewed advisory text (use - for stdin)
  show <id>               print advisory
  status <id>             show lifecycle, CVE and private report details
  credits <id>            manage credited people and roles in the TUI
  edit <id>               edit advisory in \$EDITOR
  edit <id> --file <path|-> update an advisory from reviewed text
  review <id|commit|url> [context] review an advisory or source with AI, then edit
  review <id> --batch      save an advisory proposal and diff without opening an editor
  apply-review <directory> save a reviewed proposal if the advisory still matches its original
  post-review <directory> --yes  post a saved issue or PR/MR review comment
  review-drafts           list unposted review drafts for the repository as JSON
  pr-review <PR URL|number> [context] [--batch] [--quick] draft a review comment
                           --quick uses only the description and diff
                           --detach --yes posts the completed review automatically
  pr-chat <PR URL|number> [context] open an interactive chat in a worktree at the PR/MR head
                           --diff chats here with the diff and discussion, without a checkout
  pr-merge <PR URL|number> [context] squash locally with an AI-written commit message
                           --reuse-squash continues an unchanged staged squash in this checkout
                           --follow-up-commit keeps requested edits in a second local commit
                           --follow-up-author "Name <email>" creates a second commit by this author
  classify <issue|PR URL> [context] propose GitHub labels and confirm changes
  comment <issue|PR URL> [text] edit a discussion comment, then confirm posting
  comment <issue|PR URL> --file <path|-> --yes  post prepared text
  issue-fix <issue URL|number> [context] implement the issue in the local checkout
  issue-review <issue URL|number> [context] [--batch] draft an issue investigation
  issue-related <issue URL|number> [context] find related issues and draft cross-references
  similar <id|commit|url> [context] find similar bugs using the selection as a template
  fix <REPORT.md> [context] fix and commit, opening a PR/MR for verified fixes
  --no-pr                  keep the fix commit local
  quickfix <REPORT.md> [context] review and apply the suggested patch without builds or tests
  --no-commit              leave fix or quickfix edits uncommitted for review
  follow-up <RESULT.md> <item number> [context] ask the AI to fix one follow-up locally
  --worktree               run an AI task in a new Git worktree and branch from HEAD
  --detach                 start an AI task in a separate process and return immediately
  --sandbox                use the selected agent preset sandbox or GSADV_SANDBOX_RUNNER
  --box <project|id>       run the task with pmai in an enabled Docker or Podman project box
  agents [--running] [--detached] [--json]
                           list local AI runs across projects, with optional active and background filters
  agent-show <id>          show status, task, checkout and recovery path for a run
  agent-log <id> [--follow] [--stdout]  read progress or raw agent stdout
  agent-stop <id>          interrupt a running agent
  agent-delete <id> [--yes]  delete logs and detached recovery for a stopped run
  resume <directory> [--batch] continue saved work without running the AI again
  continue <directory>     rerun the AI of a failed run in its saved conversation
  recover <log|directory> [opts] turn a saved claude.jsonl into Markdown (partial replies)
  cve <id>                 GitHub: request CVE; GitLab: show CVE request instructions
  approve <id>            alias for cve
  draft <id>              accept a report or reopen as a draft
  publish <id> [--yes]    publish the advisory
  close <id>               close the advisory/disclosure
  reopen <id>              reopen a closed advisory/disclosure
  mark <id|commit|url> [kind] [note] read or set a local mark
  marks                    list local marks
  invalid <id|commit|url> [reason] show its local tag, or mark invalid with a reason
  unmark <id|commit|url>  remove its local mark (invalid, important, wip, pin, ignore or fixed)
GitLab disclosure IDs use GL-<issue number>; publish/draft/credits are GitHub-only.
  --json  machine-readable output for lists, views, watch, marks and batch review/write commands.
  --yes   confirm an explicit state change or comment in scripts.
  --      treat remaining arguments as literal text.
Environment:
  GSADV_PROVIDER  github or gitlab (default: detect from Git remote or source URL)
  GSADV_HOST      server hostname (custom hosts also need a provider)
  GSADV_REMOTE    Git remote to use instead of upstream/origin
  GSADV_ADVISORY_LABEL  GitLab disclosure label (default: security-advisory)
  GSADV_REPO   default repository (otherwise taken from the cwd checkout)
  GSADV_GREP   git log -E --grep (default: empty, all commits)
  GSADV_LABEL  issues/PRs label (default: empty, all labels)
  --label and --grep override these settings; use an empty value to disable a filter.
  Per-repository defaults: git config --local gsadv.label security; git config --local gsadv.grep fix
  Per-project settings: .gsadv.ini at the checkout root (key=value; press , in the TUI)
  GSADV_ANTFIND  directory scanned for REPORT.md and RESULT.md files (default: ANTFIND, or the project root without it)
  GSADV_ATTIC    directory name skipped below it (default: Attic)
  GSADV_WORKTREE_DIR  parent directory for new AI worktrees (default: /tmp)
  GSADV_PMAI_BOX       default box selector when opting into the pmai sandbox
  GSADV_SANDBOX_RUNNER  absolute path to a custom sandbox launcher used by --sandbox
  GSADV_AI     agent command, prompt is piped to stdin (default: claude -p)
               progress goes to stderr; replies are saved for recovery
  GSADV_AI_CHAT  interactive chat command, prompt passed as an argument (default: claude)
               e.g. "codex exec -", \'pmai --progress "\$(cat)"\', \'opencode run "\$(cat)"\''

const cli_globals = {
	'-r': 'GSADV_REPO'
	'--provider': 'GSADV_PROVIDER'
	'--host': 'GSADV_HOST'
	'--remote': 'GSADV_REMOTE'
	'--label': 'GSADV_LABEL'
	'--grep': 'GSADV_GREP'
}

const cli_flags = ['json', 'batch', 'yes', 'diff', 'include-existing', 'new-only', 'worktree', 'detach',
	'follow', 'stdout', 'running', 'detached', 'sandbox', 'include-attic', 'quick', 'no-pr', 'no-commit', 'follow-up-commit', 'reuse-squash']
const cli_values = ['kind', 'state', 'name', 'file', 'mark', 'box', 'keyword', 'follow-up-author']

struct Cli {
mut:
	command string
	args []string
	env map[string]string
	options map[string]string
}

fn cli_options(command string) []string {
	return match command {
		'search-advisories' { ['json', 'batch', 'keyword'] }
		'search-reports' { ['json', 'batch', 'keyword', 'include-attic'] }
		'issues' { ['json', 'batch', 'kind', 'state', 'mark'] }
		'prs' { ['json', 'batch', 'state', 'mark'] }
		'watch' { ['json', 'batch', 'kind', 'name', 'include-existing', 'new-only'] }
		'issue' { ['json', 'batch'] }
		'pr' { ['json', 'batch', 'diff'] }
		'pr-chat' { ['diff'] }
		'mark', 'marks', 'unmark', 'ls', 'show', 'review-drafts' { ['json', 'batch'] }
		'status', 'log', 'invalid', 'cve', 'approve' { ['batch'] }
		'close' { ['json', 'batch', 'yes', 'kind'] }
		'draft', 'publish', 'reopen' { ['json', 'batch', 'yes'] }
		'review', 'issue-review' { ['json', 'batch', 'worktree', 'detach', 'sandbox', 'box'] }
		'pr-review' { ['json', 'batch', 'worktree', 'detach', 'sandbox', 'box', 'quick', 'yes'] }
		'pr-merge' { ['json', 'batch', 'worktree', 'detach', 'sandbox', 'follow-up-commit', 'follow-up-author', 'reuse-squash'] }
		'resume', 'apply-review' { ['json', 'batch'] }
		'fix' { ['json', 'batch', 'worktree', 'detach', 'sandbox', 'box', 'no-pr', 'no-commit'] }
		'quickfix' { ['json', 'batch', 'worktree', 'detach', 'sandbox', 'box', 'no-commit'] }
		'issue-fix', 'issue-related', 'classify', 'similar', 'follow-up' { ['json', 'batch', 'worktree', 'detach', 'sandbox', 'box'] }
		'post-review' { ['json', 'batch', 'yes'] }
		'comment' { ['file', 'batch', 'yes', 'json'] }
		'new' { ['file', 'batch', 'json', 'worktree', 'detach', 'sandbox', 'box'] }
		'edit' { ['file', 'batch', 'json'] }
		'agents' { ['json', 'batch', 'running', 'detached'] }
		'agent-show', 'agent-stop' { ['json', 'batch'] }
		'agent-log' { ['follow', 'stdout'] }
		'agent-delete' { ['yes', 'json', 'batch'] }
		else { []string{} }
	}
}

fn parse_cli(args []string) !Cli {
	mut cli := Cli{}
	mut positional := false
	mut i := 0
	for i < args.len {
		arg := args[i]
		i++
		if cli.command == 'recover' {
			cli.args << arg
		} else if !positional && arg in ['-h', '--help', 'help'] && (cli.command == '' || cli.args.len == 0) {
			return Cli{command: 'help'}
		} else if !positional && cli.command == '' && arg in ['-v', '--version', 'version'] {
			return Cli{command: 'version'}
		} else if !positional && cli.command == '' && arg == '-U' {
			cli.command = 'update'
		} else if !positional && arg == '--' {
			positional = true
		} else if !positional && arg in cli_globals && (cli.command == '' || (arg == '--label' && cli.command in ['issues', 'prs', 'watch'])) {
			cli.env[cli_globals[arg]] = args[i] or { return error('missing value for ${arg}') }
			i++
		} else if !positional && arg.starts_with('--') {
			name := arg[2..]
			if name in cli_flags {
				cli.options[name] = ''
			} else if name in cli_values {
				cli.options[name] = args[i] or { return error('missing value for ${arg}') }
				i++
			} else {
				return error('unknown option ${arg}; see gsadv --help')
			}
		} else if cli.command == '' {
			if arg.starts_with('-') { return error('unknown option ${arg}; see gsadv --help') }
			cli.command = arg
		} else {
			cli.args << arg
		}
	}
	if cli.command == '' { cli.command = 'tui' }
	for name, _ in cli.options {
		if name !in cli_options(cli.command) { return error('gsadv ${cli.command} does not accept --${name}') }
	}
	min_args, max_args := match cli.command {
		'tui', 'ls', 'search-advisories', 'issues' { 0, 1 }
		'log', 'prs', 'watch', 'marks', 'review-drafts', 'agents', 'search-reports', 'update' { 0, 0 }
		'issue', 'pr', 'show', 'status', 'credits', 'edit', 'import', 'continue', 'resume',
		'apply-review', 'post-review', 'unmark', 'cve', 'approve', 'draft', 'publish', 'reopen',
		'agent-show', 'agent-log', 'agent-stop', 'agent-delete' { 1, 1 }
		'close' { 1, if cli.closes_tracker() { -1 } else { 1 } }
		'mark', 'invalid', 'comment', 'review', 'pr-review', 'pr-chat', 'pr-merge', 'issue-fix', 'issue-review', 'issue-related',
		'classify', 'similar', 'fix', 'quickfix' { 1, -1 }
		'follow-up' { 2, -1 }
		'new', 'recover' { 0, -1 }
		else { return error('unknown command ${cli.command}; see gsadv --help') }
	}
	if cli.args.len < min_args || (max_args >= 0 && cli.args.len > max_args)
		|| (min_args > 0 && cli.args[0] == '') {
		return error('invalid arguments for gsadv ${cli.command}; see gsadv --help')
	}
	if cli.command in ['search-advisories', 'search-reports'] && cli.options['keyword'].trim_space() == '' {
		return error('${cli.command} requires a non-empty --keyword')
	}
	if 'file' in cli.options {
		if cli.options['file'] == '' { return error('--file requires a path or - for stdin') }
		if cli.command == 'new' && cli.args.len > 0 { return error('new --file takes no source argument') }
		if cli.command == 'comment' && (cli.args.len != 1 || 'yes' !in cli.options) {
			return error('use comment <URL> --file <path|-> --yes')
		}
	} else if cli.command in ['new', 'edit', 'comment'] && cli.has('batch', 'json', 'yes') && !cli.has('detach') {
		return error('gsadv ${cli.command} requires --file for batch or JSON use')
	}
	if cli.command == 'new' && cli.args.len == 0 && cli.has('worktree', 'detach', 'sandbox', 'box') {
		return error('AI launch options for new require a source argument')
	}
	if cli.has('sandbox') && cli.has('box') {
		return error('choose --sandbox for the configured agent or --box for an explicit pmai box')
	}
	if cli.has('reuse-squash') && cli.has('worktree') {
		return error('--reuse-squash requires the current checkout and cannot be used with --worktree')
	}
	if cli.command in ['pr-merge', 'issue-fix', 'issue-related', 'classify', 'similar', 'fix', 'quickfix', 'follow-up']
		&& cli.has('batch', 'json') && !cli.has('detach') {
		return error('gsadv ${cli.command} requires --detach for batch or JSON use')
	}
	if cli.command == 'agent-delete' && cli.has('batch', 'json') && !cli.has('yes') {
		return error('agent-delete requires --yes for batch or JSON use')
	}
	if cli.command == 'post-review' && !cli.has('yes') { return error('post-review requires --yes') }
	if cli.command == 'pr-review' && cli.has('yes') && !cli.has('detach') {
		return error('pr-review --yes requires --detach')
	}
	if cli.command in ['draft', 'publish', 'close', 'reopen'] && cli.has('batch', 'json') && !cli.has('yes') {
		return error('gsadv ${cli.command} requires --yes for batch or JSON use')
	}
	return cli
}

fn (cli Cli) has(names ...string) bool {
	return names.any(it in cli.options)
}

fn (cli Cli) target() string {
	return cli.args[0] or { '' }
}

fn (cli Cli) context() string {
	return cli.args#[1..].join(' ')
}

fn (cli Cli) closes_tracker() bool {
	return cli.command == 'close' && (cli.has('kind') || cli.target().contains('://'))
}

fn run_cli(cli Cli) ! {
	for name, value in cli.env {
		os.setenv(name, value, true)
	}
	if !cli.has('batch', 'json', 'file', 'yes') && os.is_atty(0) > 0 {
		state := os.exec(['stty', '-g'])
		os.setenv('_GSADV_TERMINAL_STATE', if state.exit_code == 0 { state.output.trim_space() } else { '' }, true)
	}
	os.setenv('_GSADV_ALT_SCREEN', '0', true)
	id := cli.target()
	match cli.command {
		'help' { println(help); return }
		'version' { println('gsadv ${version}'); return }
		'update' { return cmd_update() }
		'recover' { return cmd_recover(cli.args) }
		'search-reports' {
			return cli_search_reports(cli.options['keyword'], cli.has('include-attic'), cli.has('json'))
		}
		'agents', 'agent-show', 'agent-log', 'agent-stop', 'agent-delete' { return cli_agents(cli) }
		'continue' { return cmd_continue(os.real_path(id)) }
		'resume' {
			if cli.has('batch', 'json') { return cli_review(os.real_path(id), false, cli.has('json')) }
			return resume_edit(os.real_path(id), false)
		}
		'apply-review' { return cli_apply_review(os.real_path(id), cli.has('json')) }
		'post-review' { return cli_post_review(os.real_path(id), cli.has('json')) }
		'follow-up' {
			return cmd_follow_up(id, cli.args[1], cli.args[2..].join(' '), cli)
		}
		'tui' {
			tui(if cli.args.len > 0 { ?string(id) } else { none })
			return
		}
		else {}
	}
	input := if cli.command in ['new', 'review', 'pr-review', 'pr-chat', 'pr-merge', 'comment', 'close', 'similar', 'invalid', 'mark', 'unmark',
		'issue', 'pr', 'issue-fix', 'issue-review', 'issue-related', 'classify'] { id } else { '' }
	api := gsadv.configured_repository(input) or {
		if cli.command == 'review' && (!cli.has('batch', 'json') || cli.has('detach')) {
			if commit := gsadv.local_commit_source(id) { return cmd_local_review(commit, cli.context(), cli) }
		}
		return error('cannot select repository: ${err}')
	}
	return dispatch_cli(cli, api)
}
