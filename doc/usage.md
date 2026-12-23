# Usage

`gsadv` is a CLI with an interactive TUI mode on top of it. GitHub uses native repository
advisories; GitLab uses labeled disclosure issues. See [GitLab support](gitlab.md) for
its workflow and platform differences. `<id>` means `GHSA-…` on GitHub or `GL-123` on GitLab.

```
gsadv [-r namespace/repo|url] [--provider github|gitlab] [--host hostname] [--remote name] [--label label] [--grep regex] [command] [args]
  --version, -v, version   print the tool version
  tui [label]              advisory, commit, issue and PR/MR tabs (default)
  ls [state]               GitHub advisories or GitLab disclosure issues (opened/closed)
  log                     list tagged fix commits and their advisories
  issues [label]           list issues and PRs/MRs across all states
  prs                      list only pull/merge requests
  issue <URL|number>       print an issue and its discussion
  pr <URL|number> [--diff] print a pull/merge request discussion or diff
  watch                    poll a checkpoint for new and updated tracker items
  mark <target> [kind] [note] read or set a local mark
  marks                    list local marks
  new                     write a draft by hand in $EDITOR from a template
  new <commit|url> [context] analyze a commit, issue or PR/MR with AI and create a draft
  show <id>               print advisory
  status <id>             show lifecycle, CVE and private report details
  credits <id>            manage credited people and roles in the TUI
  edit <id>               edit advisory in $EDITOR
  review <id|commit|url> [context] AI review an advisory or source, then edit
  comment <issue|PR URL> [text] edit and confirm a discussion comment
  issue-fix <issue URL|number> [context] implement the issue in the local checkout
  issue-review <issue URL|number> [context] investigate requirements and draft a comment
  issue-related <issue URL|number> [context] find related issues and draft cross-references
  similar <id|commit|url> [context] find similar bugs using the selection as a template
  resume <directory>       continue saved work without running the AI again
  recover <log|directory>  render a saved claude.jsonl as Markdown (partial replies)
  cve <id>                 GitHub: request CVE; GitLab: show CVE request instructions
  approve <id>            alias for cve
  draft <id>              accept a report or reopen as a draft
  publish <id> [--yes]    publish the advisory
  close <id>               close the advisory/disclosure
  close <issue|PR/MR URL> [text] close with an optional discussion comment
  close --kind issue|pr <number> [text] close by number
  reopen <id>              reopen a closed advisory/disclosure
  invalid <id|commit|url> [reason] show its local tag, or mark invalid with a reason
  unmark <id|commit|url>  remove a local mark
GitLab disclosure IDs use GL-<issue number>; publish/draft/credits are GitHub-only.
```

`-h`, `--help` or `help` prints command help. Global options go before the command.
`draft`, `publish` and structured `credits` are GitHub-only. Use `--` before
positional arguments that start with a dash.

## Repository

A repository/source URL identifies its host and project; explicit settings must agree.
For a checkout, detection selects `--remote`, the current branch's upstream remote,
`origin`, or a sole remaining remote. Unknown custom hosts require `--provider`.
`-r` overrides `GSADV_REPO`; a bare project path uses the selected provider/host or
inherits the checkout's identity. Outside a checkout, a bare path defaults to GitHub.
A GitLab source URL can also select the repository without `-r`.

See [repository selection and custom hosts](gitlab.md#setup-and-repository-selection)
for complete examples and the `GSADV_*` overrides.

## Batch use

Run from the checkout or pass `-r` with the repository or project URL. Set the
same working directory and environment on each scheduled run. The commands use
the configured `gh`, `glab` and `GSADV_AI` as applicable. JSON commands write one
value to stdout and send diagnostics or AI progress to stderr. Errors exit
nonzero. A successful empty list or poll returns `[]`.

### List, view and triage

```sh
gsadv -r owner/repo issues --kind issue --state open --json
gsadv -r owner/repo prs --state closed --mark pinned --json
gsadv -r owner/repo issue 17 --json
gsadv -r owner/repo pr 42
gsadv -r owner/repo pr 42 --diff
gsadv -r owner/repo mark https://github.com/owner/repo/pull/42 important "Needs maintainer review"
gsadv -r owner/repo mark https://github.com/owner/repo/pull/42 resolved --json
gsadv -r owner/repo marks --json
gsadv -r owner/repo unmark https://github.com/owner/repo/pull/42
```

`issues` defaults to both kinds and all states for compatibility. `prs` limits
results to PRs or MRs. Use `--state open`, `closed` or `all` on either forge, and
`--state merged` for GitLab MRs. GitHub lists merged PRs under `closed`. Use
`--label ''` to override a configured label and include all labels. A tracker row
includes its URL, number, kind (`issue`, `pr` or `mr`), provider state, title,
comment count, update time and local mark. Detail commands return the URL and
text in JSON mode.

`mark` and `--mark` accept `important`, `wip`, `pin`, `ignore`, `invalid`
and `fixed`. `pinned` means `pin` and `resolved` means `fixed`. Each item has
one local mark, shared with the TUI. Invalid marks require a reason. Pass an
issue or PR/MR URL to distinguish their number spaces. Other targets include
advisory IDs, commit hashes, and the `report:` or `follow-up:` keys used by the TUI.
Read a mark by omitting the kind. An absent mark returns JSON `null`.
Marking an issue resolved records a local triage decision. It leaves the forge
issue state as it was.

### Check for new issues and PRs/MRs

```sh
gsadv -r owner/repo watch --name reminders --new-only --json
gsadv -r https://gitlab.com/group/project watch --kind pr --name merge-queue --json
```

Schedule the same command in cron and pass its output to your notification
consumer. On the first successful run, gsadv saves the current list as a
baseline. Use `--include-existing` on that run to emit all matching items.
Later calls return an array with `event` (`new` or `updated`) and `item`. A
`new` event means the item entered this checkpoint's results for the first
time, including an older item that newly matches a tracked label. Updates track
changes to the forge timestamp, state, title or comment count. `--new-only`
still advances the checkpoint past updates. In text mode, each event is written
as a tab-separated event, kind, URL and title.

Checkpoints live below `$XDG_STATE_HOME/ghadv/tracker-v1` (default
`~/.local/state/ghadv/tracker-v1`). The provider, host, project, label, kind and
`--name` define independent checkpoints. Polling fetches all states and advances
the checkpoint after all pages load and output is written. Keep the output if
delivery needs to be retried downstream. Opening an item in the TUI uses
separate read state.

### Review, save and publish

```sh
gsadv -r owner/repo review GHSA-xxxx-yyyy-zzzz --batch --json
gsadv apply-review /path/to/review-session --json
gsadv -r owner/repo publish GHSA-xxxx-yyyy-zzzz --yes --json
```

Batch advisory review runs the configured AI and saves the original, proposal,
notes and diff in a recovery directory. The JSON result names the `session`,
proposal `file`, `diff` and `changed_fields`. Inspect the proposal before
applying it. `apply-review` reads the recorded repository and rechecks the
current advisory fields before saving. Use `resume <session> --batch --json` to
recover saved review output without another AI run. `ls --json` lists advisory
metadata and `show <id> --json` returns the editable advisory text.

Use `new --file <path|->` to create a draft from reviewed text or
`edit <id> --file <path|->` to save edited text. A lone `-` reads stdin. These
commands also accept `--json`. Lifecycle commands accept `--yes` to confirm in a
script. On GitLab, use `close` and `reopen` for disclosures, which keep their
confidentiality.

`pr-review <URL|number> --batch --json` and `issue-review <URL|number> --batch --json`
save a local Markdown draft without opening an editor. The drafts appear in
`review-drafts` and the TUI's Unstaged tab. You can edit the returned `file`
directly. After editing in Unstaged, run `resume <session> --batch --json`
to refresh the file before making further changes. Use
`post-review <session> --yes --json` to post the review and record a receipt.

If you change both copies independently, `resume` and `post-review` stop
and keep both versions. Move `edit.md` aside, resume to restore the Unstaged
version, then merge your changes into the restored file before posting.
For older sessions without `edit.md.sync`, gsadv uses the Unstaged edit
and saves any differing file as `edit.md.previous` for comparison.

Add `--quick` to `pr-review` to base the draft on the description and diff only.
For `pr-review --detach`, use the recovery path from the completed agent run as
the session for `post-review`. Use `pr-review --detach --yes` to authorize
posting the generated comment as soon as the review finishes. Follow the run
with `gsadv agent-log <id> --follow` to see the posted URL. If the forge returns
an error, the run keeps its draft and logs the `post-review` command to retry.

For a comment you prepared separately, use `comment <URL> --file <path|-> --yes`.

### Chat about a PR or MR

```sh
gsadv pr-chat 42 --diff 'Which review concerns remain unresolved?'
gsadv pr-chat 42 'Walk me through the parser changes'
GSADV_AI_CHAT=codex gsadv pr-chat https://github.com/owner/repo/pull/42
```

Use `--diff` or press `Z` in the PRs/MRs tab to chat in the current directory.
gsadv sends the description, conversation and diff as a single prompt without
fetching Git objects or checking out files. You can run this outside a Git
checkout with `gsadv -r owner/repo pr-chat 42 --diff`. The chat is asked to
use only the supplied material. With the default `claude` command gsadv
disables built-in tools, slash commands and configured MCP servers. Custom
commands retain their own permissions and clients may store chat history.
The prompt must be smaller than 128 KiB.

For a worktree chat, run from a Git checkout with a remote for the selected
repository, or press `A` on the request in the PRs/MRs tab. gsadv fetches the
PR/MR head and creates a branch and worktree there using `worktree_dir`.
It prints the worktree path, branch, and recent commits since the comparison
base. The first chat prompt includes the request title, description, commit
summary, local Git range and any extra context. The worktree and branch remain
available after the chat closes.

Set `GSADV_AI_CHAT` (or `ai_chat` in Settings) to an interactive command.
gsadv appends the first prompt as a single argument and gives the command the
terminal in the chosen directory.

### Merge a PR or MR locally

```sh
gsadv pr-merge 42 'Keep the current parser API when resolving conflicts' --worktree
gsadv pr-merge 42 'Address the review comments' --follow-up-commit
gsadv pr-merge 42 'Add the missing test' --follow-up-author 'Alex Chen <alex@example.com>'
gsadv pr-merge 42 --worktree --detach --json
```

Run from a checkout with a remote for the selected repository. The current checkout
needs a branch and clean tracked files and index. By default the CLI commits directly
to that branch. For example, on `master` the second command above puts both commits
on `master`. `--worktree` creates a new branch from the current `HEAD` and puts all
commits there. The original branch stays unchanged. gsadv tells the agent which
checkout and branch to use and checks both before staging and committing. A branch
switch during launch or execution stops the merge.

gsadv fetches the PR/MR head using the Git remote's credentials
and replays its commits in order with `git cherry-pick --no-commit` onto the
selected local HEAD. This rebases the changes in the index without moving either
branch during replay. If the source range contains merges, gsadv replays the net
change from the common ancestor once to preserve manual merge resolutions.
Multiple merge bases require rebasing the source branch first.

At each conflict, the agent resolves and stages the affected paths before
gsadv proceeds. Unresolved entries, staged conflict markers or unstaged tracked
edits stop the run for inspection. After replay, the agent can adjust the staged
changes according to your instructions.
gsadv uses the agent's message to create one local commit and prints its hash.
The squash uses the first non-merge commit's author in PR/MR history, or the head
commit's author for merge-only history. gsadv credits additional authors and
existing `Co-authored-by` contributors from those commits in the squash message.
Git uses the local committer identity.

For a separate follow-up, press `o` in the merge launch panel or use
`--follow-up-commit`. gsadv reads the discussion through `gh` or `glab` before
applying the squash. It saves the resolved squash tree before asking
the agent for review fixes. The first commit contains exactly that tree with the original
authorship. The second contains the staged follow-up with your local Git
identity. Describe the requested changes in the context field with `e`.
The default Claude preset uses `--permission-mode auto` for conflict resolution and follow-ups
outside a sandbox so it can review build, test and staging commands.

`--follow-up-author "Name <email>"` enables the second commit and sets its Git
author. Use the full identity to avoid matching a different author from Git
history. The first commit retains its original attribution. Both commits use
your usual committer identity. The setting applies only to this merge and
leaves Git configuration unchanged.

You can also put the request directly in your merge context. For example,
`gsadv pr-merge 42 'Add the regression test in a second commit as Alex Chen <alex@example.com>'`
selects two commits. Use “in a separate commit as me” for your local identity.
gsadv recognizes these phrases in the context you supply, including with `e`
in the TUI. A username alone after “as” needs a full name and email before
launch. For other wording use the explicit author option or the `u` key.
The option overrides the author in the context. PR/MR comments and agent
replies cannot select an author.

Unresolved conflicts, unstaged tracked edits, missing follow-up changes or a missing
commit message stop this mode before either commit. If Git accepts the squash
and then rejects the follow-up, the first commit remains on the branch.
Review the staged follow-up with `git diff --cached` before finishing it.

Use `--sandbox` for a supported local agent sandbox. With `--detach`, use
`gsadv agent-log <id> --follow` to monitor progress. An interrupted or failed run
can leave staged changes or conflicts in its checkout. Use `gsadv resume <directory>`
to read the saved result or reply, and inspect Git status in the checkout to finish
the changes by hand. Both the checkout and recovery directory are listed by
`gsadv agent-show <id>`. When another attempt finds an unfinished squash,
gsadv leaves it intact. Press `u` to inspect the tracked files and saved
reply, or `w` to retry a foreground merge in a new worktree from `HEAD`.
The new worktree excludes staged and unstaged edits in the original checkout.
To continue an unfinished squash directly on the checked-out branch, use
`gsadv pr-merge 42 --reuse-squash` with the desired context and commit options.
gsadv fetches the PR/MR again and uses `git merge-tree --write-tree` to verify
the entire index against the expected result. If the check fails, conflicts
remain or tracked edits are unstaged, gsadv stops before starting the agent
and leaves your changes in place.
After leaving the screen, press `L` for Failed. Select the run and press
`r` to inspect it or `T` to review the saved launch options. The panel shows
the original repository. Enter starts a fresh merge with the selected settings
and the latest PR/MR head. Retries leave the previous recovery files intact.

## Typical flow

```sh
cd ~/radare2
gsadv new 8f3a2c1 found by fuzzing PDB files   # AI analysis -> $EDITOR -> draft
gsadv review GHSA-xxxx-yyyy-zzzz               # AI review as a diff -> $EDITOR
gsadv cve GHSA-xxxx-yyyy-zzzz                  # request the CVE id (async)
gsadv status GHSA-xxxx-yyyy-zzzz               # check assignment and lifecycle
gsadv publish GHSA-xxxx-yyyy-zzzz              # goes public
```

## Commands

### ls

The `FIXED IN` column contains the advisory's recorded patched versions. `RELEASE`
checks those versions against the repository's GitHub or GitLab releases, across all
pages. A leading `v` in a version or tag is optional. Plain Git tags do not count as
releases. `released` means a matching published release; `prerelease`, `draft`, and
GitLab `upcoming` remain distinct. `no release` means there is no matching release
tag, even if a later version has a release. Missing versions, unmatched version
ranges/prose, or a failed lookup show `unknown`. Different results across versions
show `mixed`; inspect the TUI status (`s`) for the per-version results and affected
ranges. The column displays a single emoji: 🟢 released, 🟡 prerelease, 🔵 draft,
🟠 upcoming, 🔴 no release, 🟣 mixed, or ⚪ unknown. Repository access still determines
who can see a release.

In the TUI, filter with `/` using a version or `no release` to see the matching
advisory count. This helps group fixes awaiting releases, but is not a count of bugs
introduced since the last release. Check the recorded affected range and introduction
evidence to determine whether release users are affected. Release checks do not change
advisory state or automatically authorize publication.

Lists GitHub advisories: GHSA id, state, CVE id, severity and summary.
For GitLab, lists disclosure issues labeled `GSADV_ADVISORY_LABEL`, with `GL-` IDs,
CVE references and separate confidentiality indicators. GitLab filters are `all`,
`opened` and `closed`; see [GitLab disclosure issues](gitlab.md#disclosure-issues).
On GitHub, an optional state filters the results: `gsadv ls triage`, `gsadv ls draft`,
`gsadv ls published`, or `gsadv ls closed`. Omitting it, or using `all`, lists every state.

### log

Lists local commits matching `GSADV_GREP` and the advisory that references each of them.
By default, it matches `##crash`, `##security`, `##vulnerability` and `##sandbox` tags.
Override with `--grep 'fix|bug'`, `GSADV_GREP`, or `git config --local gsadv.grep 'fix|bug'`.
`--grep ''` disables the pattern and lists the latest 2000 local commits.
This is how you spot fixes that nobody reported yet:

```
gsadv log
8f3a2c1    2024-05-03  Fix heap overflow in PDB parser     GHSA-xxxx-yyyy-zzzz
1c2d3e4f5a 2024-04-28  Fix OOB read in the ELF loader     --------------------
```

### new

`gsadv new` opens a manual advisory template in `$EDITOR`, as does `N` in the TUI.
Fill in the metadata and Markdown sections or paste a complete advisory in the
[editable format](advisory-format.md). Leaving the template unchanged or emptying it
cancels. Saving creates a draft through the usual provider workflow, with recovery
files available if the editor or save fails. No AI or source argument is needed.

`gsadv new <commit|url> [context]` sends the source and your optional context to the AI
agent, opens the resulting advisory in `$EDITOR`, and creates a draft when you save.
Empty the editor buffer to abort. GitHub source paths are `owner/repo/issues/123`,
`owner/repo/pull/456`, or `owner/repo/commit/sha`. GitLab paths are
`group/subgroup/project/-/issues/123`, `/-/merge_requests/456`, or `/-/commit/sha`.
Use HTTPS URLs; custom hosts need an explicit provider. GitLab creation saves a
confidential issue labeled `GSADV_ADVISORY_LABEL`.
Query strings and fragments are stripped from source references.

Issues supply their body and discussion comments; PRs/MRs also supply merge metadata and a
patch. The agent investigates linked fixes and flags unknown versions. Draft creation
does not request a CVE or publish; run `cve <id>` after reviewing the draft.

### issues / tui label

```sh
gsadv -r owner/repo issues              # defaults to all labels
gsadv -r owner/repo issues "needs-cve"
gsadv -r owner/repo tui "needs-cve"
```

Both commands accept an optional label, defaulting to `GSADV_LABEL`, `git config gsadv.label`
or all labels. Use `--label ''` or an empty `GSADV_LABEL` to include unlabelled items.
The TUI has separate issues and PRs/MRs tabs, each with its own state filter, search,
selection and scrolling. Both start with open items and load other states on demand.
The `issues` CLI command lists both types together. Items are fetched across
all pages and states, including closed issues and merged PRs/MRs. The list shows any advisory
referencing each item's URL. Press `n` in that tab to draft from the selected item.
The label is not removed after draft creation or CVE requests.

### issue-fix / issue-review / issue-related

Each command accepts an issue URL or a number in the selected repository and
optional context. `issue-fix` implements the issue in a matching local checkout.
It leaves the changes in the working tree and saves an implementation summary.
`issue-review` checks the discussion, code and `AGENTS.md` and drafts a comment
with requirements, tradeoffs and a recommendation. `issue-related` searches the
project tracker and drafts useful cross-references for the selected issue or its
matches. Review each draft in `$EDITOR` and confirm each post separately.
Drafts and posting receipts are kept in the recovery directory for `gsadv resume`.

### show / edit

`show` prints the advisory in the text format. `edit` opens it in `$EDITOR` and sends a
GitHub `PATCH` or GitLab issue `PUT` on save, followed by reloading and checking the fields.

### review

`gsadv review <id> [context]` asks the agent to critique and rewrite the advisory, then
opens a diff for you to accept or reject line by line. See [the advisory](advisory-format.md)
for the diff rules.

`gsadv review <commit|URL> [context]` instead reviews the source's diff and discussion
and opens a Markdown report in `$EDITOR`. PR/MR and issue reports can be posted as discussion
comments after a preview and `[y/N]` confirmation; commit reports remain local. No label or
linked advisory is required. These are discussion comments, not approvals, merge actions or
inline review threads. Empty the editor buffer to cancel. Recovery files keep the source,
prompt, AI reply, edited comment and a posting receipt; `resume` reopens saved work without AI
and prevents posting a saved comment twice after a successful recorded post.

### comment

`gsadv comment <issue|PR/MR URL> [text]` opens `$EDITOR` with optional initial text, previews
the result and asks before posting. It uses the same saved-text and resume workflow as source
reviews, without running an AI agent. Press `D` on an issue/PR/MR in the TUI for this action.

### Close an issue or PR/MR

```sh
gsadv close https://github.com/owner/repo/issues/17 "Fixed in #32"
gsadv -r owner/repo close --kind pr 42 --yes --json
gsadv close https://gitlab.com/group/repo/-/merge_requests/8
```

Use the URL or specify `--kind issue` or `--kind pr` with a number. The latter
also accepts `mr` for GitLab. An empty comment skips posting. Confirm with
`y` or supply `--yes`, which is required for `--batch` and `--json`. JSON
returns the target `url` and `state`. GitHub issues and PRs share a number
space, so gsadv checks the item type before posting or closing, even with
`--yes`. If the lookup fails or the type differs, gsadv stops without writing.
If posting fails, the item stays open. If closing fails after posting, retry
without the comment.

### similar

`gsadv similar <id|commit|url> [context]` asks the agent to find other bugs with the same
root cause as the selected advisory or source. It includes an advisory referencing the
commit or issue/PR when available, and lists existing advisories for duplicate checking.
The agent investigates the current checkout and returns a Markdown findings report with
locations, triggers, evidence and confidence. Optional context narrows the search.

The report opens in the Markdown viewer. For a `REPORT.md` input, gsadv saves the
findings as `SIMILAR.md` beside it and cleans up the recovery session after
viewing. For advisory and source inputs, `reply.txt` stays in the printed recovery
directory. Press `b` in the TUI for the same workflow. See [the search prompt](ai-agent.md#finding-similar-bugs).

### credits

`gsadv credits <id>` opens the credits TUI without running an AI agent. Add, edit or
delete username/role entries and browse the full role list with `?`. Press `s` to save
only the credits field. You can also reach this screen with `C` from the main TUI or
its actions menu. See [credits controls and roles](tui.md#credits-screen).

### resume

`gsadv resume <directory>` continues an interrupted or failed `new`, `edit` or `review`
using the recovery path printed before work began. It reopens the saved edits and uses
the saved repository and advisory ID, without calling the AI. Review errors offer
repairing the diff, using the full AI version, manual editing, or quitting while keeping
the files. See [recovery](advisory-format.md#recovery) for the files and Ctrl+C behavior.

For `fix`, `quickfix` and `similar`, it shows the saved reply, including partial
output. Viewing an older run leaves `RESULT.md`, `SIMILAR.md`, `WIP.txt` and
current triage marks unchanged. The recovery files stay available for
`gsadv continue` after viewing a partial reply.

### recover

`gsadv recover <claude.jsonl|directory>` renders a saved Claude event stream as Markdown
when the AI reply was lost, typically because the run died without a final result and left
an empty `reply.txt`. Pass the log or its recovery directory and redirect the output:

```sh
gsadv recover /tmp/gsadv-01ABC.../claude.jsonl --last -o partial.md
```

| Option | Effect |
| --- | --- |
| `--last` | only the interrupted run, not the completed ones before it |
| `--tools` | keep tool calls and their output (default: agent text only) |
| `--truncate <n>` | bytes kept per tool result; `0` keeps everything |
| `--thinking` | include reasoning blocks |
| `--all` | include the user prompt as well |
| `--raw` | plain text with role prefixes, no Markdown decoration |
| `-o, --output <file>` | write to a file instead of stdout |

Tool calls become a single line each and their output is omitted, so what remains reads
as a partial report instead of a transcript dump. The result is evidence for finishing the
work by hand; it is not parsed as an advisory, and nothing is saved to the provider.
A failed workflow also writes `recovered.md` and mentions it in the error message.

### cve / approve

On GitLab, these commands show the disclosure URL and instructions for the separate
CVE request process. They do not submit a request or save an accepted-request receipt.
The following asynchronous API workflow applies to GitHub.

`gsadv cve <id>` requests a CVE for the existing advisory, including an already published
advisory. It does not publish, unpublish, or otherwise change the advisory's state.
`approve` remains an alias. If a CVE is already assigned, the command prints it without
submitting another request.

GitHub accepts the request asynchronously. Check `gsadv status <id>` or `gsadv ls` later.
A missing CVE ID alone does not tell you whether a request is pending: the REST response
does not expose that information. Successful requests from the CLI or TUI are saved
locally and shown as `requested*` in lists across restarts. `gsadv status <id>` shows
the recorded acceptance time until a CVE is assigned. This records an accepted request,
not its current position or status in GitHub's queue. See
[local record storage](configuration.md#local-cve-request-records).

The TUI suppresses repeat requests with a saved record. An explicit `gsadv cve <id>`
or `gsadv approve <id>` still allows a retry when no CVE has been assigned.

The equivalent direct command is:

```sh
gh api --method POST repos/OWNER/REPO/security-advisories/GHSA-xxxx-yyyy-zzzz/cve
```

CVE requests require a public repository and repository administrator or security-manager
access. See the [GitHub CVE request endpoint](https://docs.github.com/en/rest/security-advisories/repository-advisories#request-a-cve-for-a-repository-security-advisory).

### status

On GitLab, this shows the native issue state, confidentiality, referenced CVEs, timestamps
and URL. CVE references in text are not verification of assignment or publication.

On GitHub, `gsadv status <id>` shows the advisory state, assigned CVE, private-report acceptance,
timestamps (including withdrawal), private fork, and GitHub URL. Withdrawal is metadata,
not an additional state that this CLI can set.

### invalid / unmark

Record a local triage decision for an advisory/disclosure, commit, issue or PR/MR:

```sh
gsadv invalid GHSA-xxxx-yyyy-zzzz "No tagged release shipped vulnerable code"
gsadv invalid 8f3a2c1 "Introduced after v1.0 and fixed before v1.1"
gsadv invalid https://github.com/OWNER/REPO/issues/123 "Duplicate report"
gsadv invalid GHSA-xxxx-yyyy-zzzz       # read the saved reason
gsadv unmark GHSA-xxxx-yyyy-zzzz        # remove the tag
```

A nonempty reason sets or replaces the tag. Omitting it displays the saved reason.
Commits are stored by full SHA; short hashes and refs resolve in the current checkout,
which must belong to the selected repository. A full commit SHA or full-SHA URL also
works outside a checkout. URL query strings and fragments are ignored.

The CLI lists and TUI show `[invalid]`. In the TUI, `i` adds or edits the reason, `I`
clears it, and `/` searches `invalid` or words in the reason. Tagged items remain visible.
Marking a commit or issue does not implicitly mark its linked advisory, or vice versa.
On GitLab, `GL-123` and its issue URL identify the same tag.
Tags persist per provider, host and repository on this machine; they are not shared with
collaborators. See [storage](configuration.md#local-invalid-tags).

GitHub advisories have no native `invalid` state or custom labels. To keep the decision
upstream, use `gsadv edit <id>` to explain why no released version is affected, then
`gsadv close <id>` for an unpublished advisory/report. The local tag does not close
an advisory, change issue/PR labels, publish anything, or reject an assigned CVE.
GitHub's supported fields are listed in the
[advisory API](https://docs.github.com/en/rest/security-advisories/repository-advisories#update-a-repository-security-advisory).

### draft / publish / close / reopen

On GitLab, only `close` and `reopen` are supported; they preserve confidentiality.
On GitHub, `reopen` is an alias for changing the state to draft.

Lifecycle changes ask for confirmation unless you pass `--yes`. On GitHub, `draft` sets the advisory to draft, allowing a private
report in triage to be accepted or a closed advisory to be reopened. GitHub validates
state transitions. `publish` makes the advisory public; `close` closes an unpublished
advisory or rejects a report.

| State | Meaning | TUI actions |
| --- | --- | --- |
| `triage` | private report awaiting acceptance | accept as draft, close |
| `draft` | unpublished advisory being prepared | request CVE, publish, close |
| `published` | public advisory | request CVE if unassigned |
| `closed` | closed advisory/report | reopen as draft |

Editing, AI review, viewing and status remain available for each advisory. CVE request
actions disappear after assignment or while a saved record of an accepted request exists.
The API defines these [advisory states](https://docs.github.com/en/rest/security-advisories/repository-advisories#list-repository-security-advisories).
