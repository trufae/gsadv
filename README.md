# gsadv

A CLI and terminal UI for managing GitHub security advisories and GitLab security
disclosures, written in [V](https://vlang.io).

- Browse advisories, fix commits, issues and pull/merge requests.
- Use AI to draft and review disclosures from commits or issue/PR/MR URLs, and
  search for similar bugs.
- Edit advisories as plain text in your editor and review changes before accepting them.
- Request CVEs and publish advisories on GitHub; manage confidential disclosure
  issues on GitLab.

Both frontends use the [gsadv V module](#using-gsadv-from-v). Other programs can
import it directly to work with advisories, tracker items and local review data.

## Batch use

Use the same CLI in cron or from an agent. The examples below use GitHub; pass a
GitLab project URL to use the same tracker and local triage commands there.

```sh
gsadv -r owner/repo search-advisories --keyword RPRJ --json
gsadv -r owner/repo issues --kind issue --state open --json
gsadv -r owner/repo prs --state open --json
gsadv -r owner/repo pr 42 --diff
gsadv -r owner/repo mark https://github.com/owner/repo/pull/42 pinned
gsadv -r owner/repo watch --name reminders --new-only --json
```

`search-advisories` matches a literal keyword, ignoring case, in advisory IDs,
CVE IDs, summaries and descriptions. Use the resulting IDs with
`gsadv show <id>` to print the advisory. An optional state limits the search,
using the same states as `gsadv ls`.

`gsadv issue <number>` and `gsadv pr <number>` render descriptions and discussion
as Markdown in the terminal. Rendered views hide standalone HTML comments and
comments inline with Markdown text. Redirected output, `--batch` and `--json`
keep the source Markdown.

Use `gsadv close https://github.com/owner/repo/pull/42 "Superseded by #53"`
to post a comment and close a PR. Issue and GitLab MR URLs work too. In a
checkout, use `gsadv close --kind issue 17` or `gsadv close --kind pr 42`.
Omit the text to close without commenting. Review the target and comment at
the confirmation prompt, or pass `--yes` in scripts. On GitHub, gsadv first
checks that the number identifies the requested kind of item. If the check
fails, gsadv skips both the comment and the close.

From a checkout, use `gsadv search-reports --keyword RPRJ --json` to search
local ANTFIND report metadata, including titles, IDs and paths. The search
ignores case and uses the Reports tab's directory settings. Add
`--include-attic` to include archived reports. JSON results include the path
of each `REPORT.md` and require no forge access. Searching can fetch
offloaded reports from cloud storage.

The first watch run establishes a baseline. Later runs report newly seen items
from every page, with `[]` when nothing changed. Omit `--new-only` to receive
updates as well. Marks are shared with the TUI. Run `review <id> --batch --json`
to generate an advisory proposal, `apply-review <session>` to save it, and
`publish <id> --yes` for the separate GitHub publication step.
See [batch commands and examples](doc/usage.md#batch-use).

Add `--worktree` to an AI command, for example
`gsadv issue-fix 42 --worktree`, to run it in a fresh checkout and branch
from the current `HEAD`. Set `worktree_dir` in the TUI settings or
`GSADV_WORKTREE_DIR` to choose where to create it. The default is `/tmp`.
gsadv prints the path and branch and keeps them for you to review the changes.

Add `--detach` to run the agent in a separate process and return before it
finishes. Use `--json` to capture its run ID in a script.

```sh
gsadv issue-fix 42 --worktree --detach --json
gsadv agents --json
gsadv agents --running --detached
gsadv agent-show <id>
gsadv agent-log <id> --follow
gsadv agent-stop <id>
gsadv agent-delete <id> --yes
```

Detached drafts and comments are saved for review. Use `gsadv resume <directory>`
with the recovery path from `agent-show` to open them. For issue and PR/MR
reviews, `resume --batch` preserves edits saved in Unstaged and returns a file
with those edits. See [agent runs](doc/ai-agent.md#agent-runs).

For an opt-in protected run, use `gsadv issue-fix 42 --box <project-or-id> --detach`
with an enabled pmai project box. Use `--sandbox` to select the configured agent's
sandbox. In the TUI launch panel, `s` cycles through isolation options and
`p` selects a pmai box when available. Local PR/MR merges do not use boxes.
See [protected environments](doc/ai-agent.md#protected-environments).

## Terminal UI

Run `gsadv` inside a repository to open the terminal UI. Reports is selected while
the local scan runs, and reports appear as they are found. The other tabs load in
parallel. The active tab shows the current loading step, and you can switch tabs
or quit while it runs. If the scan finds no reports, the initial view switches to
Advisories or Disclosures unless you've already interacted with it.
Press `N` to write a draft by hand in `$EDITOR`, starting from an advisory template.
Fill in the fields and sections or paste a complete advisory; leaving the template
unchanged or emptying it cancels. `gsadv new` opens the same template from the CLI.
In the list, `n` opens the new advisory menu. Press `a` to generate a draft with AI
from the selected commit, issue or PR/MR (`gsadv new <commit|url>`). The menu and
the list both use `N` for a manual draft and `+` to import an available `ADVISORY.md`.
The list footer shows navigation, filters and how to open Actions. Press `a` in
any tab or split preview for the actions panel. Move with the arrows and press
Enter, or use the displayed keys. Numbered menus use `1` through `9`, then `0`
for the tenth row. Use arrows and Enter for later rows.
The panel and `?` help show actions that apply
to the selection. Use `/` to filter by text or `=` to choose a state wherever the
tab supports state filters. Use `>` and `<` to cycle states in lists, split
previews and Actions. `f` starts a fix in Issues, Reports and Follow-ups.
In Reports, press `a` then `f` for a full fix or `a` then `F` for quickfix.
Both keys also work directly. `Q` still starts a quick review in PRs/MRs. A commit
linked to a draft GitHub advisory offers `p publish` in Actions. Select it to
open the publish confirmation. Linked actions show the advisory or disclosure
ID. Use `V` to view it, `e` to edit it or `Y` to review it with AI. In a split
preview, `?` shows which actions require opening the menu with `a` first.

Press `P` in Commits or Advisories to see link and CVE counts. Press `t` in
the panel to switch between all tags and `##crash`. Enter replaces the text
filter with the selected group, keeping the lifecycle state. Use `/` then
Enter to clear it. Commits starts on `##crash` and counts each commit once,
using the advisory shown on its row. Advisories counts each advisory once,
even when several commits reference it. Links cover up to 2,000 loaded
commits matching the configured Git grep. A missing link is a review cue.

Try `/##crash link:missing` in Commits for unlinked fixes or `/link:draft`
for local drafts without an advisory link. In Advisories, `/cve:requestable`
lists drafts and published advisories with neither an ID nor a local receipt.
Use `/cve:requested` for receipts, `/cve:followup` for those at least 72 hours
old, and `/cve:assigned` for assigned IDs.

On a GitHub draft or published advisory, `c` asks for confirmation before
requesting a CVE. A successful request saves a local receipt (`requested*`).
Only a CVE ID confirms assignment. A dash means no ID and no local receipt.
Use `.` to refresh and `s` for the receipt time and GitHub link. After
[GitHub's usual 72-hour review window](https://docs.github.com/en/code-security/concepts/vulnerability-reporting-and-management/repository-security-advisories#cve-identification-numbers),
check the advisory for updates before retrying. GitHub can reserve IDs for
eligible drafts before publication. GitLab shows CVE references and instructions.

Panels use colors for action groups and state, and document views support `[` and
`]` to jump between sections or diff hunks. Set `GSADV_ICONS=text` for text badges.
In Issues and PRs/MRs, choose `t` to change the title or `E` to edit the
description in `$EDITOR`. Both actions start with the current text and ask for
confirmation before saving.
Press `X` on an open issue or PR/MR to close it from the list or preview.
Type a comment or leave it blank, press Enter, then confirm with `y`.
Esc cancels. Lowercase `x` controls the linked advisory or disclosure.
Press `S` on an open PR/MR to squash and merge it on GitHub or GitLab, or `B` to
rebase and merge it on GitHub. gsadv shows the base branch and head commit, and
merges after you confirm with `y`. The merge fails if the head changed since then.
On GitLab, the project settings control rebase merges, so only `S` is available.
Use `M` to squash into your local checkout without changing the remote.
In Issues, `f` asks the agent to implement the issue in the
local checkout, `R` investigates requirements against `AGENTS.md` and drafts a
recommendation, and `B` searches for related issues and drafts useful cross-references.
The agent leaves edits in the working tree. Press `D` in the Issues or PRs/MRs list or
split preview to write a comment in `$EDITOR`, then confirm posting.
In the PRs/MRs tab, `R` asks the AI to review the selected pull/merge request for its
contributor: merge blockers, logic bugs and similar bugs nearby, questions about the
approach and follow-ups, written as a short comment. In the foreground, edit it in
`$EDITOR` and confirm posting (`gsadv pr-review <PR URL|number> [context]`). A
background review saves its final response as an unposted draft. From the PR/MR,
press `u` to open it and `p` to confirm posting. To authorize posting the final
reply automatically, press `o` in the background review launch panel before
starting, or run `gsadv pr-review 42 --detach --yes`. If posting fails, the draft
remains in Unstaged and the agent log gives the command to retry.
Press `Q` for a quick review based on the description and diff
(`gsadv pr-review <PR URL|number> --quick`).

In the PR/MR review launch panel, press `v` to read the diff in `less` or
your configured `PAGER`. Press `q` to return with your choices intact.
Use `e` to add or revise the context, then Enter to start the review.
If you set `ai_quick_launch=direct`, `Q` skips this panel. Choose
`ai_quick_launch=confirm` (the default) to inspect the diff before a quick review.

Press `Z` on a PR/MR to discuss the diff in a fresh AI chat in the current
directory. The CLI equivalent is `gsadv pr-chat 42 --diff [context]`. gsadv
passes the title, description, discussion and diff directly to the chat.
GitHub discussions include general comments, inline comments and submitted
reviews. gsadv does not fetch commits, create a branch or worktree, or save
the diff to a file. The default `claude` command runs with built-in tools
disabled. Custom chat commands control their own file access and chat clients
may save transcripts. Prompts of 128 KiB or more are rejected.

Press `A` on a PR/MR to open an interactive AI chat in a worktree. The CLI equivalent is
`gsadv pr-chat <PR URL|number> [context]`. gsadv checks out the PR/MR head in a
new local worktree and branch, shows its commits, and opens the chat with the
request description and commit history. The worktree remains available after
the chat exits. Use the `ai_chat` setting or `GSADV_AI_CHAT` to choose the
interactive command (default `claude`). [PR/MR chat usage](doc/usage.md#chat-about-a-pr-or-mr).

In GitHub Issues and PRs, press `T` or choose **Classify with AI and apply labels**
from Actions. The agent sees the item's current labels and the repository's label
catalog. Review the proposed additions and any new repository labels before applying
them. Existing labels stay assigned. The CLI equivalent is `gsadv classify <issue-or-PR-URL> [context]`.
For a background classification, press `r` on the finished run in Agents to review its proposal.

Press `M` in PRs/MRs to squash the selected request into one local commit by default. Add
optional instructions for conflict resolution, adjustments, or the commit message.
gsadv replays linear PR commits in order onto the selected local HEAD, pausing
for the agent to resolve conflicts before continuing. For PRs containing merges,
it replays the net change once to preserve earlier merge resolutions. The result
has one parent. gsadv leaves the source branch and remote unchanged.
Requested fixes go into that squash by default. To split them out, press `e`
and write “Add the missing test in a second commit as Alex Chen <alex@example.com>”
or “Add the missing test in a separate commit as me”. Check the commit mode
and author in the panel before pressing Enter.
Press `c` to open **Choose merge destination**. Press `1` to commit directly to
the checked-out branch, such as `master`, in the same worktree. Press `2` to
create a new worktree and a separate `gsadv/…` branch from `HEAD`. Check the
branch and path in the panel, then press Enter to start. Use `f` to change
foreground/background independently. Both commits go to the same destination.
The agent writes a commit message from the staged squash. gsadv
keeps the first source commit's author and credits additional contributors with
`Co-authored-by` trailers. To keep review fixes separate, press `o` in the launch
panel or run `gsadv pr-merge 42 --follow-up-commit` in the current checkout. gsadv saves
the resolved squash before asking for review fixes. It supplies the discussion to the agent and commits
the follow-up using your local Git identity. Both commits stay local.
To credit a different author for the follow-up, press `u` in the merge panel
and enter `Name <email>`, or run
`gsadv pr-merge 42 "Add the missing test" --follow-up-author "Alex Chen <alex@example.com>"`.
This selects two commits. The squash keeps its PR/MR attribution and your
local Git identity remains the committer for both.
A background merge shows 🤖 on the
PR/MR row and in the status line. Press `W` to see its run in **Agents**. Use
`gsadv pr-merge <PR URL|number> [context] --worktree --detach` for the same workflow
from the CLI. If a foreground merge fails in the current checkout, press `u` to
inspect the saved work or `w` to retry in a new worktree without touching the
existing squash. To retry in the same checkout, run
`gsadv pr-merge 42 --reuse-squash`. gsadv verifies that the staged changes
match the latest PR/MR and that there are no unstaged tracked edits.
[Merge and recovery details](doc/usage.md#merge-a-pr-or-mr-locally).

Unposted comments and advisory proposals appear under **Unstaged**. Press `u`
on a commit, issue, PR/MR or advisory to focus its drafts. Enter previews the
selected draft, `v` opens its full text or diff, `e` saves edits, and `p` confirms posting or
applying it. Use `d` to discard, or `O` to return to its source. Drafts are stored
per repository and remain available after deleting an agent log.
Use `J`/`K` or AvPág/RePág (Page Down/Page Up) to move down/up ten rows.
Use `g`/`G` to jump to the first/last row in the current list. `.` reloads the lists.
Press `Ctrl+Z` to suspend the interface and return to the shell; use `fg` to resume.
Switch to the next/previous tab with Tab/Shift-Tab or `l`/`h`.
The left and right arrows are ignored in the tab lists.
`H` and `L` jump to Commits and Failed from lists and split previews.
The tabs are ordered Commits, Issues, PRs/MRs, Advisories/Disclosures, Reports,
Follow-ups, Unstaged, Agents and Failed. Each tab has an icon. The selected tab shows
its count and status details, and the other tabs shorten to their icons as space
runs out.

The AI launch panel shows the target and agent before starting. Change execution,
checkout and isolation independently, and press `e` to add instructions. Press
`a` or `A` to choose an agent for this run, or `,` to open Settings and edit defaults
for future launches. Enter starts the run with the displayed choices. Background
runs keep the current tab and selection.

After a foreground AI failure, press `r` to retry, `a` to change the agent,
`e` to revise the context or `T` for all launch options. Edited retries wait
for Enter. Esc returns to the failure screen. For a merge, `o` changes the
commit mode and `v` in the launch panel shows the PR/MR diff. Press `c` on
the failure screen to choose a destination. If a squash is unfinished,
`1` continues it after verification and `2` leaves it intact and starts
from `HEAD` in a new worktree.

**Agents** and **Failed** show runs for the current project by default, including
local tasks from the current checkout. Press `P` in either tab to show runs from
all projects, and press it again to return to this project. Each tab keeps its
own setting. Retrying a run from another project keeps it in that project.
The `gsadv agents` command lists runs across projects.

The **Agents** tab lists the local start date (`YYYY-MM-DD`) first.
Preview progress with Enter or open the live log with `v`. Press `o`
in the log to switch to stdout. Press `x` to interrupt, `d` to delete a stopped
run, or `r` to open saved output. `W` opens the linked run from any source tab.
From Agents, use `O` to return to the source or `u` for its pending draft.
Use `z` to open a local implementation run's checkout diff from Agents or
its source.
Press `L` to jump to **Failed**, even after restarting gsadv. It lists failed,
interrupted and lost agent runs, including tasks where processing the agent's
reply failed. Use `v` for the log, `r` to resume saved work
without running the AI, or `T` to retry. For a merge, `r` inspects the squash
and saved reply. Press `T` on a failed merge to reopen the launch panel
with its saved repository, agent, instructions and commit mode. A retry
fetches the PR/MR again. If the squash already committed and its follow-up
failed, use `r` to inspect the remaining changes. Recovery actions require
the saved files. Press `h` to return to Agents.

For other saved tasks, `T` lets you pick an agent with `a` or edit a copy
of the saved prompt in `$EDITOR` with `e`. Press `r` to start a new background
run in the saved checkout. Esc cancels. Retried PR/MR reviews save a draft
unless you select automatic posting again with `o`.
Use `+` on a report or commit that has an `ADVISORY.md` to import it directly.

In extra-context prompts, forms, and viewer commands, use Left/Right to move and
Home/End or `Ctrl+A`/`Ctrl+E` to jump to either end. Backspace and Delete remove a
character, `Ctrl+W` deletes the previous word, `Ctrl+K` deletes to the end of the
line, and `Ctrl+U` clears the line. Enter accepts and Esc or `Ctrl+C` cancels.

Press `v` to open the full-screen viewer. In PRs/MRs, `v` opens the colored diff
from the list or preview. Use `o` to open the description from the list or the
current document from a split preview.
Use Enter to scroll down one line. Use `j`/`k`, the arrows, the mouse wheel or Page Down/Page Up to scroll, and
`g`/`G` to jump to the beginning/end. The viewer and split preview wrap Markdown
and advisories between words. They split a word only if it's wider than a full
line. The viewer keeps your place when the window resizes. Type `:e` and press Enter to
open a copy in `$EDITOR` (default `vim`). Save and exit the editor to see your
edits in the viewer. Type `:w <path>` to save the source text to a new file.
Paths can contain spaces and start with `~/`. Press `q`, type `:q` or press Esc
to close. `NO_COLOR=1` disables document colors. Set `PAGER` to open the
original text in an external pager.

Press Enter to preview the selected item. The list stays above and the preview takes roughly
the lower two thirds of the terminal. Issue and PR/MR descriptions and comments
render as Markdown, including when colors are disabled. Comment headings show the
creation time in UTC as `YYYY-MM-DD HH:mm:ss @author`. In a PR/MR preview, Tab
and Shift-Tab cycle through Description, Comments, Diff and Agent. The Agent tab
shows the newest saved agent document for that request. The GitHub PR Comments
tab shows conversation and inline review comments in chronological order, with file
locations for inline comments. In other split previews, Tab and Shift-Tab switch
the top tabs and preview the selected item there. Use Down/Up or `j`/`k`
to select the next or previous item. Enter or `n` scrolls the preview down one line.
Use the mouse wheel to scroll in either direction. In Unstaged, `p` opens the
submission confirmation. In other previews, `p` scrolls up.
Use `h`/`l`, Left/Right or Page Up/Page Down to scroll by page. Use `:e` to edit a copy,
`:w <path>` to save it, or `q` to close the preview and return to the full list.

The shared issue/PR/MR label filter is the `label` setting (press `,`); it is empty
by default, which shows all labels. The Issues and PRs/MRs tabs load open items by default.
Press `>` for closed items or `<` for all states from the default view. GitLab MRs
also have a merged filter. Each tab remembers its state and text filters.
The Issues and PRs/MRs tabs show the item number and title, with state and comment
count when space allows. The `MSGS` column shows the count, unread updates,
agent status and GitHub PR review status. Wider terminals show the last update
date and author's username in fixed columns. In narrow terminals these details
appear in the status line for the selected row.
Results load in the background. The last complete result for each repository,
label and state appears immediately on later runs while gsadv refreshes it.
The cache lives under `$XDG_CACHE_HOME/gsadv/` or `~/.cache/gsadv/` by default.
PR/MR descriptions, discussion comments and diffs reuse cached copies across runs.
While the PRs/MRs tab is open, gsadv checks for tracker updates every minute.
A changed row refreshes the visible preview tab in the background and refreshes
the other preview tabs when you open them. If a refresh fails, the last cached copy
is available. Viewing an issue with `v` or opening a PR/MR description or comments tab records its
update time and comment count there. When it changes later, its title turns bold
and a red badge shows the new comments (`❶`..`❿`, `❿+`), or `●` for other updates.
Items never viewed are not badged.
The `gsadv issues` CLI command lists all states.

GitHub PR review badges appear in `MSGS`. Statuses load in the
background for the visible rows, and the selected row's status line explains
its badge.

| Badge | Review status |
| --- | --- |
| 👀 | Awaiting review |
| 💬 | A reviewer asked the contributor to respond or follow up |
| 🛠 | A reviewer formally requested changes |
| 🔁 | A contributor replied or pushed commits since the review |
| ✅ | Approval or positive feedback on the current revision |
| 📝 | Draft |
| 🔀 / 🔒 | Merged / closed |

Review badges use recent reviews, discussion and unresolved review threads.
For example, “LGTM” and “looks good” signal approval, while “please rebase”
or “can you add a test?” signal that the contributor has something to address.
Requests take priority in mixed messages. Bot comments and quoted text are ignored.

The commits tab only lists commits whose message matches the `grep` setting,
a `git log -E --grep` regex such as `##(crash|security|vuln|sandbox)`;
it is empty by default, which shows all commits.
At 80 columns or wider, the Commits tab shows the Git author's name between
the date and advisory. Narrower terminals show the selected commit's author
in the status line. Use `/` to filter by name, even when the column is clipped.
Local Git tags through the oldest displayed commit appear as separator lines, even
when their tagged commits are filtered out. Selection and previews skip the separators.
Commit previews and reviews show the diff against the first parent of a merge.
The built-in commit viewer and split preview color added lines green and removed
lines red.
Press `r` to review a commit from the checkout, including commits you have yet to
push. `gsadv review <commit>` works without a Git remote. `gsadv new <commit>` and
`gsadv similar <commit>` also use the local patch when Git can resolve the ref.
Those two workflows use the configured forge to look up existing advisories.
Commit URLs load from the forge.

The Reports tab lists every `REPORT.md` below the `antfind` directory (default
`ANTFIND` at the project root, or up to three levels below the root if that
directory does not exist; hidden directories and the insides of a finding are not searched), skipping any directory named by `attic` (default
`Attic`). Rows come from the fenced header at the top of each report
(`ID  [severity]  CWE-N  class`, title and `Location:` lines) and are sorted by
severity. The severity circle uses the advisory colors; ⚫ marks reports tagged
`[NOT SECURITY]`. The type column (UAF, DOUBLE-FREE, STACK-OVF, HEAP-OVF,
OOB-READ, INT-UNDERFLOW, CMD-INJ, OOM, HANG, ...) is derived from the CWE, or from
keywords in the title or body when the CWE is missing or unknown. Press `>`/`<`
to filter by severity, Enter to preview a report and `e` to edit it. `t` moves the
finding's directory into the attic next to it (`wave1/X` becomes `wave1/Attic/X`;
an `attic` value containing `/` is a path below `antfind`).

Press **`P`** in Reports to see progress by type. From there `u` filters for
open reports and `s` for saved similar results. Each row shows the total,
solved and remaining counts with an ASCII progress bar. Types with the most
reports left come first. The summary follows the current severity and text
filters and updates as fixes finish. Use `j`/`k` to select a type and Enter to
apply its name as the Reports `/` text filter, keeping the current severity.
Press `/` then Enter to clear the filter. To leave the summary without changing
the filter, press `P`, Esc or `q`.

Use `S` in Reports or Advisories to sort by last work (`r`), priority (`p`)
or the default order (`d`). Recent work includes local marks, report and
companion file changes, advisory updates and CVE request receipts. Dates
are UTC. Priority puts important marks first, then open reports by severity.
On GitHub it favors requests due for follow-up, then drafts and published
advisories with no ID or local receipt. Pins and ignores keep their positions.
Filter Reports with `/is:open`, `/is:solved` or `/has:similar`. On a saved
result, press `s` to read `SIMILAR.md`.

The solved count includes confirmed, already fixed and false positive verdicts
and reports marked fixed or invalid. It tracks report decisions and does not
verify that a fix was merged. Inconclusive results and runs without a verdict
stay open unless marked fixed or invalid.

On macOS, offloaded reports appear by directory name as soon as they are found.
Opening one downloads it and makes its title, severity and other fields available.

Press `f` from the list, split preview or Actions menu, or run
`gsadv fix <REPORT.md> [context]` to ask the AI agent to confirm the bug from
source and existing evidence. The agent checks a confirmed fix with ordinary
builds and regression tests and creates one commit. Its subject ends in
`##crash`, `##sandbox`, `##security` or `##vuln` and the third line reads
`* OSS-SCAN - <report id>`. The reply starts with a verdict (confirmed, false
positive, already fixed or inconclusive) and its reason. gsadv marks false
positives invalid with that reason.

Press **`o` in the AI launch panel** to cycle through the commit options before
starting a foreground or background run.

| Commit option | CLI equivalent | Result |
|---|---|---|
| Commit, push and open a PR/MR | `gsadv fix <REPORT.md>` | The fix commit and report ID become visible to repository readers. |
| Commit locally only | `gsadv fix <REPORT.md> --no-pr` | Keep the commit and advisory draft local. |
| Leave changes uncommitted | `gsadv fix <REPORT.md> --no-commit` | Leave edits for review and suggest a commit message in `RESULT.md`. Skip the advisory draft. |

Full fixes default to opening a GitHub PR or GitLab MR. Quickfix, pmai box runs
and reports without a usable ID default to local commits and also offer
`--no-commit`. Use a local option when the fix must stay private.

Any directory with a `REPORT.md` is a finding. Its ID comes from the report header,
or from the directory name when there is no header. IDs need no particular prefix,
but must contain a digit and a dash, like `BUG-0067`. To link commits and
advisories to a report, name its directory after its ID.

With automatic PR/MR creation selected, gsadv checks for a confirmed verdict
and a single new tagged commit referencing the report. It pushes that commit
to `gsadv/fix-<lowercase report id>` and uses the
commit subject and body to open a request against the remote's default branch.
The checkout keeps the local commit. Use `--worktree` to leave your current
branch unchanged. gsadv skips publication if the starting revision includes
commits outside the default branch, the remote branch already exists, or the
push destination differs from the selected project. The link or failure reason
appears in `RESULT.md`, including for background runs. For `fix`, `quickfix`
and `similar`, `gsadv resume` only displays the saved reply. It leaves the
finding's files and triage marks untouched and never posts again.

A confirmed verdict means the agent found the bug. If it cannot verify the
change or create the commit, gsadv leaves the checkout as it is. With automatic
publication selected, the run stops before pushing and saves a suggested commit
message in `RESULT.md`. Review the changes and verification results before using
it. Press `u` at the failure prompt to read the summary. To finish the checks
and commit in the same Claude conversation, press `c` or run
`gsadv continue <recovery-directory>`. The original publication choice still applies.

`F` in Reports, or `gsadv quickfix <REPORT.md> [context]`, checks the
reported issue and suggested patch by reading the source. If inspection confirms
the issue and the patch addresses it, the agent applies and commits the patch
locally and writes `ADVISORY.md` using the evidence already in the finding
directory. Quickfix skips builds, tests and reproducers. If the patch is missing
or unsuitable, the agent reports an inconclusive result. When a local commit
is requested, gsadv checks that HEAD changed after a confirmed quickfix.
If it did not, the run fails and keeps the summary and recovery files.

While either fix runs, its output is copied to `WIP.txt` next to `REPORT.md`.
The first line names the fixing process. Press `w` to read it. Once the summary is
saved as `RESULT.md`, gsadv removes `WIP.txt` and cleans up the recovery session
after viewing. After a failed or interrupted run, `WIP.txt` stays for inspection.
These files move to the attic with the finding. The STATE column
refreshes each second and shows every applicable icon.

- 🤖 Agent running or 🛑 run stopped. Press `w` to read `WIP.txt`.
- 👍 Confirmed, ❌ marked invalid or false positive, 🔧 already fixed,
  ❓ inconclusive, or ✅ finished without a verdict. Press `o` to read `RESULT.md`.
- 📝 Advisory draft exists. Press `V` to read `ADVISORY.md`.
- 🔍 Similar bugs were searched. Press `s` to read `SIMILAR.md`.

Both fix prompts point the agent at the report's directory and list its supporting
files. After committing a confirmed fix, the agent writes `ADVISORY.md` next to
the report. Press `V` to read it. If the agent leaves the draft in the checkout,
gsadv moves it next to the report. The full fix prompt includes the `antfind`
directory so the agent can check other findings for duplicates and variants.
When you later draft an advisory from the fix commit (`n`
in the commits tab or `gsadv new <commit>`), gsadv takes the finding ID from the
commit message (`* OSS-SCAN - <report id>`, or any mention of a finding directory), finds the finding under `antfind`, attic
included, and gives the agent its `ADVISORY.md` to trust as the starting point, or
its `REPORT.md` as evidence when there is no draft.
To skip the AI, press `+` on the fix commit or report. gsadv opens
that `ADVISORY.md` in `$EDITOR` and creates the draft when you save it. From the CLI,
`gsadv import <commit|ADVISORY.md|REPORT.md>` does the same. The commits tab and
`gsadv log` show the linked advisory ID, with a 📝 when a local draft exists.
A local draft awaiting a linked advisory shows `📝 ADVISORY.md`. The link can come
from the commit hash or a matching `OSS-SCAN - <report id>` acknowledgement.

Press `O` on a report, commit or advisory to see related items in the loaded
lists. Enter jumps to the selected item, clearing destination filters only if
they hide it. Links use the loaded Git history and exclude attic reports.

`b`, or `gsadv similar <REPORT.md> [context]`, searches for similar bugs using the
report as a template (the agent first confirms the report's bug pattern, since it
may be a false positive) and saves the findings as `SIMILAR.md` next to the report.
After viewing the saved result, gsadv cleans up the recovery session. Press `s`
to reopen `SIMILAR.md`.

Outside a sandbox, the default Claude preset uses automatic permission review
for full fixes, quickfixes with commits enabled and separate PR/MR follow-up
commits. It passes [`--permission-mode auto`](https://code.claude.com/docs/en/permission-modes)
so Claude can review build, test and Git commands in noninteractive runs.
Claude can still deny commands, and auto mode requires a supported model and
account policy. Quickfix with `--no-commit` and sandboxed Claude runs keep
`acceptEdits`.
Outside a sandbox, the `claude`, `codex` and `pmai` presets get
`--add-dir <report directory>` so the agent can read it and write `ADVISORY.md`
there. A custom `GSADV_AI` command uses its own permissions. The prompts are
`src/prompts/fix.txt` and `src/prompts/quickfix.txt`. The chosen commit mode
adds instructions from `fix_commit.txt`, `quickfix_commit.txt` or `fix_edits.txt`.

The **Follow-ups** tab lists items under “Left unfixed” in `RESULT.md` files. It
uses the same `antfind` and `attic` settings as Reports. Press Tab from Reports
to open it. Each bullet gets its own row, and inline entries such as
`**Left unfixed:** Check the empty input case` appear as rows too. Checked Markdown
tasks are skipped.

Press Enter to preview an item and `o` to open its full `RESULT.md`. The Actions
menu (`a`) includes `f` to ask the configured AI agent for a fix to the selected
item. Review the edits in your Git working tree. You can also run
`gsadv follow-up <RESULT.md> <item number> [context]` from the checkout. The item
number appears in the preview. Use `m` then `f` to mark an item fixed in a
configured repository, and `>`/`<` in the list to switch between all, open, and
fixed items. Press `.` to rescan after editing the result files.

Press `,` to open Settings. Move with `j`/`k` or the arrows, press Enter to change
a value, Space to cycle choices, or `d` to reset it. Project settings are saved in
`.gsadv.ini` at the root of the Git checkout (or the current directory outside Git),
with one `key=value` per line. Lines starting with `#` or `;` are comments.
`GSADV_*` environment variables and the `--label`/`--grep` flags override the
file for that run, and the file overrides `git config gsadv.*`. The AI prompts
are text files in `src/prompts`, embedded at build time.

Set `ai_execution (global)` to `background` or `foreground` to set the default for
AI launches across projects. This saves to `git config --global gsadv.ai-execution`.
A project can override it with `ai_execution` in Settings or `gsadv.ai-execution` in
local Git config. `GSADV_AI_EXECUTION` takes precedence for the current process.

Press `m` to mark the selected item. Use `p` to pin it to the top of the list (📌).
In the mark menu, use `*` for important, `w` for work in progress, `-` to ignore
(dimmed, listed last), `i` for invalid (requires a reason) and `u` to remove a mark.
In Advisories/Disclosures, press `m` then `f` to mark the selected advisory or
disclosure fixed (`✓`).
Each item has one mark, with an optional note and the user and time that set it,
shown below the list when the item is selected. Marks are stored in the local state
directory per repository and item, and every running `gsadv` for the repository
picks up changes within about a second, so analysts in several terminals see who
is working on what. Reports are marked by finding ID, which survives moving them to
the attic. Marks are manual triage decisions, separate from advisory and release
state. In the list, `i` sets or edits the invalid reason and `I` removes an invalid mark.
From the CLI, `gsadv ls`, `log` and `issues` show the mark symbols,
`gsadv invalid <id|commit|url>` reads an invalid reason and
`gsadv unmark <id|commit|url>` removes a mark.

## Install

Requires `git` and [gh](https://cli.github.com) for GitHub or
[glab](https://gitlab.com/gitlab-org/cli) for GitLab. Authenticate with
`gh auth login` or `glab auth login`. AI features use Claude by default;
set `GSADV_AI` to use another agent command.

Agent progress and completion messages show elapsed time in hours, minutes and
seconds, for example `1h 7m 30s`.

For advisory drafts and reviews, Claude's first completed advisory is kept even if
background tasks emit later follow-up messages. Waiting messages do not replace it.
Recovery sessions and scratch files use `$TMPDIR` when set. The full conversation
remains in the transcript while a recovery session is kept. Failures include a copyable
`gsadv resume <directory>` command; resuming automatically restores a completed
advisory from that transcript if `reply.txt` is missing or contains no advisory.
`gsadv continue <directory>` reruns the AI of a failed action in the same saved
Claude conversation (`src/prompts/continue.txt`), so the context it gathered and
the work it already did are kept instead of starting over.

When an action started from the TUI fails, the error is repeated in red below its
output with the keys that apply: `r` retries the action from scratch, `u` resumes
it without the AI when recovery files exist, `c` continues it in the same Claude
conversation when one was saved (the default `claude -p` agent only), and Enter
returns. The error and its resume and continue commands stay in the status line
after returning.

Commit and PR analysis accepts patches containing literal terminal escape bytes,
such as terminal output test fixtures.

Download the archive for your platform from [Releases](https://github.com/trufae/gsadv/releases).
Each release includes `SHA256SUMS` for verifying the downloads.

| Platform | Archive | Executable |
| --- | --- | --- |
| Linux x86-64 (static musl) | `gsadv-linux-musl-x86_64.tar.gz` | `gsadv` |
| macOS Apple silicon | `gsadv-macos-arm64.tar.gz` | `gsadv` |
| Windows x86-64 | `gsadv-windows-x86_64.zip` | `gsadv.exe` |

Extract the archive and place the executable in a directory on your `PATH`.
On Windows, the TUI and shell-based workflows still need Unix tools such as
`stty` and `sh`. Ctrl+Z job suspension is unavailable.

Or install a recent [V](https://vlang.io) with `vlib/x/markdown` and build from source:

```sh
git clone https://github.com/trufae/gsadv.git
cd gsadv
make install
```

`make install` puts a symlink in `~/.local/bin` pointing to the executable in
the checkout. Keep the checkout in place and add `~/.local/bin` to your `PATH`.
Set `PREFIX` or `BINDIR` on the `make` command line to install elsewhere.

CI runs on Ubuntu. It installs [CFabric](https://github.com/cfabricorg/cfabric)
with the [cfabricorg/github-actions](https://github.com/cfabricorg/github-actions)
action, which sets `VROOT` and `VLIBROOT` for the V frontend. The Linux build is
available as a workflow artifact.
The pinned CFabric version truncates NUL-separated Git output, so the Linux
release uses the V build tested on Alpine. CI cross-compiles macOS with V and
Zig and Windows with V and MinGW-w64.

Run `gsadv -U` from any directory to fast-forward the installed checkout's
tracked branch and rebuild with `make`. Git, Make, and V must be on your `PATH`.
Rerun `make install` from the checkout to replace an older copied installation
with the symlink. For a downloaded release executable, install a fresh archive
to upgrade.

## Using gsadv from V

Import `gsadv` from the checkout's `src` directory. This read-only example
returns the titles of open pull or merge requests for an explicit repository.

```v
module main

import gsadv

fn open_requests(url string) ![]string {
    repo := gsadv.repository_location(url, '', '')!
    items := repo.tracker(gsadv.IssueQuery{kind: .pulls, state: 'open'})!
    return items.map(it.title)
}

fn main() {
    println(open_requests('https://github.com/owner/repo')!)
}
```

Save the example as `requests.v`, replace the URL with a repository you can
access, and build it from the gsadv checkout with
`v -path "$PWD/src|@vlib|@vmodules" -o requests requests.v`.
Provider calls use the same authenticated `gh` or `glab` as the CLI.

Use `gsadv.configured_repository('')` to follow the current project's settings
and Git remotes. See [the module guide](doc/how-it-works.md#v-module) for
advisory editing, local state and polling, and [the standalone test](test/api_test.v)
for an offline example with a stub provider.
