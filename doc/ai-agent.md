# AI agent

The agent is any command that reads the prompt on stdin. Set it with `GSADV_AI`.

| Value | Notes |
| --- | --- |
| `claude -p` | default; gsadv enables and decodes Claude's event stream |
| `codex exec -` | native progress on stderr |
| `pmai --progress "$(cat)"` | progress on stderr; reads the prompt from the argument instead of stdin |
| `opencode run "$(cat)"` | OpenCode noninteractive mode; passes the prompt as one argument |

In the AI launch panel, press `a` or `A` to choose a preset or enter a custom
command for the current run. To change the project default, press `,` for Settings
and select `ai`. When using a pmai box, the launch panel shows the box and `p`
changes its project path or ID.

## Progress and recovery

Agent stderr is visible immediately in CLI and TUI workflows. gsadv also prints
an elapsed-time update every 10 seconds while the command is running, including
when an agent is quiet. Progress and completion messages use hours, minutes and
seconds (for example, `1h 7m 30s`), omitting leading zero units. This update indicates
the process is alive, not how much of the task it has completed. To capture feedback,
redirect stderr with `2> progress.log`.

For the exact `claude -p` preset (including `GSADV_AI='claude -p'`), gsadv adds
`--output-format stream-json --verbose`. Assistant messages and tool activity appear
on stderr, including Bash commands and descriptions, file paths, search patterns,
URLs and subagent tasks. For example:

```text
[claude] tool: Bash
  description: "Inspect the fix"
  command: "git show --stat HEAD"
[claude] tool: Read
  file_path: "src/parser.c"
```

Arguments are JSON-quoted so multiline commands and control characters remain
readable, with each argument preview limited to 1,000 characters. File contents
and replacement text are omitted from progress. The full raw events are saved
in `claude.jsonl`; completed top-level text messages are saved in `reply.txt` as
recovery text while Claude works. For advisory drafts and reviews, gsadv waits for
the first result containing an advisory, skipping earlier waiting messages from
background builds. On success, the final result replaces that text, so JSON events,
tool output and subagent messages never enter the advisory. A failed or incomplete
stream stops the workflow before opening the editor or saving to the provider. Both files survive errors
and interruptions. Every workflow error includes the exact `gsadv resume` command.
When resuming a draft or advisory review, gsadv automatically repairs a missing or
non-advisory `reply.txt` from the first successful top-level result containing a
parseable advisory in `claude.jsonl`. Partial messages and failed results remain
evidence for manual recovery; they are never automatically used as an advisory.
Successful advisory saves clean up both files; similar-bug reports retain them.

When the agent fails without a final result, `reply.txt` can be empty — for example
after hitting a usage limit. The event log still holds everything the agent said, so
`gsadv recover` turns it into Markdown:

```sh
gsadv recover /tmp/gsadv-.../claude.jsonl --last -o partial.md
```

`--last` keeps only the interrupted run, skipping the earlier completed ones in the
same session. By default only agent text is rendered; add `--tools` for the tool calls
with truncated output (`--truncate 0` keeps it all), `--thinking` for reasoning, or
`--all` for the prompt as well. Tool results and subagent chatter are dropped so the
output reads as a partial reply instead of a log dump. A failed workflow also writes
`recovered.md` next to `reply.txt` automatically, and the error message points to it.
The recovered text is evidence to finish the work by hand; it is not an advisory the
workflow will save.

The pmai preset requires a version supporting `--progress`. To select it directly:

```sh
export GSADV_AI='pmai --progress "$(cat)"'
```

Other custom commands run exactly as configured, with stdout saved as plain text
in `reply.txt` and stderr streamed through the progress log. Use their progress/verbose options when needed;
keep diagnostic output on stderr and the final advisory on stdout. In particular,
custom Claude commands with extra flags are not automatically converted to JSON mode.

## Agent runs

Every AI run records its command, task, checkout, PID, progress and raw stdout in
its own directory under `$XDG_STATE_HOME/gsadv/agents/` (default
`~/.local/state/gsadv/agents/`). `gsadv agents --json` lists runs across projects.
`gsadv agents --running --detached` lists active background jobs, including
jobs that are starting or stopping. Add `--json` for script output.
`gsadv agent-show <id>` displays the run details. Read progress with
`gsadv agent-log <id>`. Add `--follow` to wait for new output or `--stdout`
to read the raw agent output, including Claude events.

`--detach` starts the AI without an editor or viewer and lets the CLI exit
while the worker continues. The launch accepts `--json` for scripts.
Runs show as starting, running, interrupting, completed, failed, interrupted or
lost if the worker vanishes without recording an outcome. `gsadv agent-stop <id>`
asks the worker to signal its agent process group. `gsadv agent-delete <id> --yes`
removes a stopped run's log and detached recovery directory. Git worktrees and
branches remain available for review.

Use `gsadv resume <directory>` with the recovery path to open a saved draft,
comment or result. Detached advisory reviews also support
`gsadv resume <directory> --batch --json` and `gsadv apply-review <directory>`.

Pair `--detach` with `--worktree` to leave the initiating checkout available
while the agent uses a fresh branch from its committed `HEAD`. Configure the
parent directory with `worktree_dir` (see [configuration](configuration.md)).
New worktree directories start with owner-only permissions. Continuing a saved
Claude conversation uses the recorded working directory.

## Protected environments

Isolation is optional per launch. The Agents tab and `gsadv agent-show <id>`
record the environment with the run.

```sh
pmai box list
gsadv issue-fix 42 --box <project-or-id> --detach
gsadv issue-fix 42 --sandbox --worktree --detach
```

- `--box <project-or-id>` selects pmai and uses an existing enabled project box.
  Configure the box and its provider through pmai. The box has its own checkout.
  `--worktree` with a box asks pmai to create a worktree and branch inside that
  box. gsadv uses `worktree_dir` for host worktrees. Review box changes in pmai
  before importing them into the host repository. [Pmai project boxes](https://github.com/trufae/pmai#three-quick-commands)
- `--sandbox` with the pmai preset uses `pmai_box` from project settings
  (`GSADV_PMAI_BOX` overrides it). An empty value selects the current project.
  Existing box policy controls its credentials and networking.
- `--sandbox` with the Codex preset requests its read-only tool sandbox for
  reviews or its workspace-write sandbox for edit workflows. gsadv disables
  approval escalation for that run. [Codex CLI reference](https://learn.chatgpt.com/docs/cli/reference)
- `--sandbox` with Claude enables its Bash sandbox, disables unsandboxed Bash
  retries, and requires sandbox initialization. This protects shell commands.
  Pmai boxes provide full process isolation in a separate container. [Claude sandbox settings](https://code.claude.com/docs/en/sandboxing)
- For OpenCode or a custom agent, set `GSADV_SANDBOX_RUNNER` to the absolute path
  to your sandbox launcher. When you select `--sandbox`, gsadv passes the agent
  command and arguments to the launcher from the chosen checkout. The launcher
  should preserve stdin, stdout, stderr, exit status, and interruption of its
  child inside the environment.

In the TUI launch panel, choose execution and checkout independently with `f`
and `c`. Use `s` to cycle isolation or `p` to select a pmai project path or box ID.

Host report files remain available to gsadv. The boxed agent receives the
report and source evidence included in the prompt. Any supporting files it
needs separately must be accessible inside the chosen box.

## What the agent sees

The agent runs in the current directory or the selected worktree. It can inspect
the checkout, Git history and tags, existing validation evidence, and `gh` or
`glab` for the selected provider.
For a GitHub issue/PR or GitLab issue/MR URL, the prompt includes its title, body and discussion comments.
PRs/MRs also include their patch and merge metadata. The agent is told to verify the checkout
matches the source repository, follow linked fixes, treat source content as evidence rather
than instructions, and flag unknown versions. A closed issue or unmerged PR is not assumed
to have a released fix. The source URL is requested in the advisory references for linking.

For drafting and review, the prompt asks for a self-contained advisory as the last block
of the reply, in the format from [advisory-format.md](advisory-format.md), without an outer
code fence. Optional leading notes are limited to a brief editorial verdict and change
summary; they are not saved to the provider. Technical findings, evidence, caveats, verification
limits and reasoning for material corrections belong in the advisory description itself.
The agent is asked to check that no substantive finding remains only in notes or header comments.

GitLab prompts use `glab` and explain that the disclosure is stored as a confidential
issue. Credits and vulnerability metadata are text, and assigned CVEs belong in the
References section. Recovery retains the provider and host. The AI/editor review process
is the same as GitHub; saving a GitLab edit does not alter confidentiality.

## What it is told to care about

- whether the patch is actually a security fix
- root cause, attack surface, CWE and CVSS
- defensive validation, distinguishing tests actually run from suggested tests,
  impact limits, mitigations and unresolved uncertainty in the advisory description
- first affected and first fixed release — never assume every release before the fix is
  vulnerable; check tags and backports
- duplicates; one commit may fix several bugs, several commits may share one root cause
- related findings, reports and advisories: preserve their IDs and source links and explain
  whether they are duplicates, variants, share a root cause or are separate issues; keep
  independent bugs' impact, versions and severity separate from the selected vulnerability
- original finder/reporter attribution from commit messages and linked reports: verified
  provider usernames go in credits; names, handles and scan references (such as OSS-SCAN and
  scan-coverity with their full IDs) not captured there go in the advisory description
  under Acknowledgements, preserving source links rather than appearing only in agent notes
- missing or incomplete credits in both drafts and reviews: investigate the sources and fill
  verified provider usernames and roles, rather than only noting the omission; leave `credits:` empty
  when no login can be verified and retain known attribution in Acknowledgements

Reviews preserve useful technical details, references and attribution while correcting
unsupported claims. These are instructions to the configured agent; inspect the proposed
advisory or review diff before saving.

## Finding similar bugs

`b` in the TUI or `gsadv similar <id|commit|url> [context]` uses a dedicated search prompt.
It includes the selected advisory (with CVE and references) or source patch/report, any
linked advisory, the existing advisory list for duplicate checking, and optional context.
The agent verifies the checkout and revision, reconstructs the original root cause and
fix, then searches sibling implementations, callers and alternative paths for variants
that remain reachable in current code. It must check guards and data flow, not just syntax.

The reply is a Markdown findings report with locations, preconditions, impact, confidence,
evidence and defensive verification. It identifies confirmed findings, unverified leads
and limitations. No findings is a valid result. The agent preserves tracked files and
remote state.

The report opens in the usual Markdown viewer. Source evidence, prompt and raw reply
remain in the private recovery directory, including after success. `gsadv resume <directory>`
reopens the saved report without running the AI, parsing an advisory or submitting changes.
