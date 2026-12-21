# TUI

At widths of 80 columns or more, the advisory tab includes `FIXED IN` and `RELEASE`.
Each RELEASE cell uses one colored emoji: 🟢 released, 🟡 prerelease, 🔵 draft,
🟠 upcoming, 🔴 no release, 🟣 mixed, or ⚪ unknown.
At 120 columns or more it also shows the CVE and severity text. The selection line
shows the patched versions, their release results, and recorded affected ranges;
press `s` for the complete scrollable details, including any release lookup error.
Use `/` to filter by version or release status and see the matching count in the tab.
Press `.` to refresh release data. See [release matching](usage.md#ls) for the status
meanings and limits.

Running `gsadv` with no command opens the TUI. The header identifies the provider, host
and project. GitLab uses a disclosures tab and calls pull requests MRs; see [GitLab support](gitlab.md).

```sh
cd ~/radare2
gsadv
```

Views, switched forward with `tab` and backward with `shift-tab`:

| View | Shows |
| --- | --- |
| commits | commits matching `GSADV_GREP` (empty: all of the latest 2000), date, Git author name, linked advisory, subject, and non-selectable Git tag separators |
| issues | issues matching `GSADV_LABEL` (default `cve`, or `gsadv tui <label>`), number, state, linked advisory and title |
| PRs / MRs | pull/merge requests matching the same label, number, state, linked advisory and title |
| advisories / disclosures | advisory ID, state, CVE ID, severity and summary |
| Reports | local findings and their triage state |
| Follow-ups | items left unfixed in report results |
| Unstaged | comments awaiting posting and advisory proposals awaiting application |
| Agents | running and completed AI tasks, logs and recovery options |
| Failed | failed, interrupted and lost runs, including earlier sessions |

The issues and PRs/MRs tabs keep their own state filter, search, selection and scroll
position. They request open items at startup. Press `>` for closed items or `<` for
all states from the default view. On GitHub, `closed` includes merged and unmerged PRs.
GitLab MRs also have a merged filter. These keys work in lists, split previews
and Actions wherever the tab has multiple states.

At 72 columns or more the lists include **UPDATED** (YYYY-MM-DD) and **AUTHOR**.
In narrower terminals the selected row's date and author appear in the status line.
At 110 columns or more, the linked advisory also has its own column.

Press `,` to edit the shared label in project settings. Ctrl+U then Enter clears
the label to include all labels. Escape or Ctrl+C cancels. Changing the label resets
both lists to their first row and preserves their state filters and text searches.

For GitLab, the disclosure tab lists `security-advisory` issues (configurable with
`GSADV_ADVISORY_LABEL`). Rows show the native `opened`/`closed` state and a separate
`[confidential]`/`[public]` indicator. Use `>`/`<` to cycle all/opened/closed.
The Actions menu offers `d` to reopen, `x` to close and `c` for CVE request
instructions.
Editing, closing and reopening preserve visibility. `p`/publish and draft transitions
are unavailable; `C` explains how to edit attribution in the disclosure text.
The action menu and help adapt to the provider. The table below describes GitHub keys
unless a shared action is specified.

Keys:

| Key | Action |
| --- | --- |
| `j` / `k` | move one row |
| mouse wheel down / up | move one row, like `j` / `k` |
| `J` / `K` | move ten rows |
| `g` / `G` | jump to the first / last row in the current list |
| `tab` / `shift-tab` | cycle views forward / backward, or cycle Description, Comments, Diff and Agent inside a PR/MR preview |
| Enter | preview the selected advisory, commit, issue, PR/MR or report below the list |
| `v` | open the selected item full screen. For commits and PRs/MRs this shows the diff. |
| `o` in PRs/MRs | open the description full screen from the list, or the current document from a split preview |
| `o` in Reports or Follow-ups | read the associated `RESULT.md` |
| `w` / `s` in Reports | read `WIP.txt` or `SIMILAR.md` |
| `O` | choose a linked advisory, commit or report. In Follow-ups, open the parent report. |
| `n` | open the new advisory menu. Use `a` to generate with AI, `N` to write manually or `+` to import a draft when available. |
| `N` | write a draft manually in `$EDITOR` from a template; no AI or source selection needed |
| `e` | edit the selected or linked advisory. In Reports, edit `REPORT.md`. |
| `t` / `E` in Issues and PRs/MRs | change the title or edit the description in `$EDITOR` |
| `t` in Reports | move the report to the attic |
| `r` | AI-review the selected advisory or source, including sources without a linked advisory |
| `M` | squash and commit the selected PR/MR locally with AI |
| `S` / `B` in PRs/MRs | squash and merge, or rebase and merge, the open request on the provider after confirmation. GitLab offers only `S`. |
| `D` | compose an issue or PR/MR comment in `$EDITOR` from the list or split preview, then confirm posting |
| `X` | close the selected open issue or PR/MR. Type an optional comment, press Enter and confirm with `y`. Esc cancels. |
| `Q` | draft a quick PR/MR review |
| `F` in Reports | quickfix the selected report using its suggested patch |
| `A` in PRs/MRs | open an interactive AI chat in a new worktree at the request head |
| `T` in GitHub Issues / PRs | classify the item with AI, then review and confirm label additions |
| `W` | open the linked run in Agents |
| `f` | fix the selected issue, report or follow-up with the configured agent |
| `S` in Reports or Advisories | sort the list |
| `P` in Commits, Advisories or Reports | show link and CVE counts or progress by report type |
| `R` | investigate issue requirements and draft a recommendation, or review a PR/MR for its contributor |
| `u` | show Unstaged reviews for the selected issue or PR/MR |
| `e` / `p` / `d` in Unstaged | edit, submit with confirmation, or discard the selected draft |
| `O` in Unstaged | return to the source with its list filters intact |
| `B` in Issues | find related issues and draft cross-references where useful |
| `b` | find similar bugs using the selected advisory or source as a template |
| `C` | manage credited people and roles for the linked advisory |
| `a` | open the actions panel, including from split preview and empty tabs |
| `m` | mark the selected item with `*` important, `w` work in progress, `p` pin, `-` ignore or `i` invalid. Use `u` to remove a mark. |
| `V` / `Y` | view / AI-review the advisory linked to the selected source. In Reports, `V` opens `ADVISORY.md`. |
| `+` | import the available local advisory draft for a report or commit |
| `z` | inspect the local checkout changes associated with the source |
| `i` | mark the selected advisory, commit or issue/PR invalid locally, or edit its reason |
| `I` | remove the selected item's local invalid tag |
| `c` | request a CVE when the selected advisory supports it |
| `d` | accept a triage report or reopen a closed advisory as draft |
| `p` | confirm publishing a draft advisory, including from the Actions menu for a linked commit |
| `x` | close the selected or linked advisory or disclosure after confirmation |
| `s` | show lifecycle, CVE, private-report status, timestamps and URL |
| `>` / `<` | cycle the current tab's state filter forward / backward, wrapping at either end |
| `=` | choose a state from the available filters |
| `/` | enter a case-insensitive text filter for the current list; empty input clears it |
| `,` | edit project settings, including the shared issues/PRs/MRs label |
| `.` | reload the current queries and local Git status |
| `?` | show all keys and the active AI agent |
| `q` / `Ctrl+C` | quit from the main list |

The previous shortcuts still work. `Ctrl+F` starts a fix, `Q` starts a quickfix
in Reports and `Ctrl+R` reloads the list.

## Agents

The launch panel shows the target, branch, agent and effective launch options.
For a PR/MR review (`R`, `Q` or `r`), press `v` to inspect the diff before
launching. Press `q` in `less` to return to the same panel, then `e` to edit
your review context. Reopening the diff in that panel reuses the first
successful fetch. A configured `PAGER` takes precedence over `less`. If
neither is available, gsadv uses its built-in viewer.

Use `f` to toggle foreground/background, `c` to choose the checkout,
`s` to cycle isolation and `e` to edit optional context. Enter starts the run
and Escape cancels it. Outside the merge panel, `c` toggles the checkout,
`p` selects a pmai box, and `w`, `d`, and `b` select worktree foreground,
current background, and worktree background respectively.
Open AI settings with `,` to save defaults, including `worktree_dir`.
Set `ai_execution (global)` to choose foreground or background across projects.
`ai_execution` sets an override for the current project.
For a background PR/MR review, press `o` in the launch panel to authorize posting
the final reply automatically. The default saves a draft for confirmation.
See [protected environments](ai-agent.md#protected-environments).

On failure, `r` repeats the run. Use `a` to choose a different agent, `e` to
edit the previous context, or `T` to review all settings before retrying.
Enter starts the edited run. Esc cancels the edit and returns to recovery
options. On a merge failure, `o` toggles the commit mode and opens the panel.
Press `u` to inspect the saved squash and return to the retry screen.
Press `c` to choose the merge destination directly from the failure screen.

For `M` in PRs/MRs, press `c` to open **Choose merge destination**.

- `1` commits directly to the checked-out branch in this worktree. For
  example, on `master` this updates `master`. With an unfinished squash,
  this continues only if the staged tree matches the latest PR/MR squash
  and there are no conflicts or unstaged tracked edits.
- `2` creates a new worktree and a separate branch from `HEAD`. Changes
  in the original worktree stay there. This is the available option when
  HEAD is detached.

Use the arrow keys and Enter or press a number. Escape or `q` keeps your
previous choice. Review the destination, path and execution mode in the
launch panel before pressing Enter to start.

Use `s` for an optional local agent sandbox. Press `o` to keep the original
squash intact and commit review fixes separately as the local Git author.
To credit another author, press `u` in the merge panel and enter
`Name <email>`. This enables the second commit. Clear the field with
Ctrl+U and press Enter to use your local identity. The retry panel
restores the previous author for you to review or edit.
You can also use `e` and write “Add the tests in a second commit as
Alex Chen <alex@example.com>” or “Make a follow-up commit as me”.
Check the commit mode and author above the context before pressing Enter.
For a failed merge, press `L`, select the run and press `T` to reopen these
settings with your previous instructions.
After a foreground failure in the current checkout, `u` inspects saved work
and `w` retries in a fresh worktree. The PR/MR row and status line show
🤖 while a merge is running, ✅ on completion, 🛑 on interruption or ❌ on failure.
The status shows the target branch or indicates a separate worktree, followed
by the agent name. Press `W` to open its exact run in Agents. When several
runs exist for the same request, the newest active run takes precedence.

Background launches keep the current tab, selection and preview. Press `W` to
open the selected item's run or `L` then Shift-Tab to open **Agents**. It lists runs
across projects and refreshes as their status changes. The first column shows
each run's local start date (`YYYY-MM-DD`).
Use `/` to find a task and `>`/`<` to cycle through states.
Press `L` from a list or split preview to jump to Failed. It shares the actions below with
Agents and keeps its own filters. Press `r` to resume a saved task without
AI or inspect a failed squash. Use `v` for the log if the recovery files
are no longer available. Press Shift-Tab to return to Agents.

In Failed or Agents, `T` opens retry options for a stopped task. For a merge
this opens the launch panel with the saved context. Other tasks reuse the
saved checkout and isolation. Press `e` to edit a copy of the full prompt in
`$EDITOR`, `a` to choose another agent and `r` to retry in the background.
Pmai boxes keep their agent. Native sandbox runs can switch between Claude
and Codex. Retried PR/MR reviews default to saving a draft. Use `o` to
authorize automatic posting for this attempt.

| Key | Action |
| --- | --- |
| Enter | preview the live progress below the list |
| `v` | open the full-screen live log with task, PID, checkout and recovery details |
| `o` in the log | switch between progress and raw stdout |
| `G` in the log | follow new output at the bottom |
| `x` | confirm interruption of the selected agent |
| `d` | confirm deletion of the stopped run and its saved logs |
| `r` | open a stopped run's available recovery session |
| `O` / `u` | open the source or a pending draft linked to the run |
| `z` | inspect local checkout changes |
| `T` / `C` | retry a saved task or continue a saved conversation when available |
| `P` | toggle the current-project filter |

You can quit and reopen gsadv while background jobs continue. Worktree changes
remain on their own branch after the job finishes or its log is deleted.
See [agent runs](ai-agent.md#agent-runs).

## List and preview navigation

In a PR/MR split preview, Tab and Shift-Tab cycle Description, Comments, Diff and Agent.
Agent shows the newest saved agent document for the selected request, such as a
review draft or squash result. The preview updates when a newer document is saved.
The Issues and PRs/MRs lists show message counts and status badges in `MSGS`.
In other split previews they switch the top tabs and preview the selected item there.
Down/Up or `j`/`k` select the next or previous item in the filtered
list. Enter and `n` scroll the preview down one line. `p` scrolls up in source
previews and opens the submission confirmation in Unstaged. Use `h`/`l` to
scroll by page.
Press `q` or Escape to return to the full list.

Startup and `.` load advisories/disclosures, commits, issues, PRs/MRs and Git
status in background threads. New issue and PR/MR queries show pages as they arrive.
When a complete result is cached for the current query, it stays visible until a
refresh succeeds. A failed refresh reports the error and keeps the cached rows.
Repeated `.` presses share the in-progress request for each list.
Remote previews wait briefly for the selection to settle. Full-screen views reuse
recent preview data when available, and `.` clears it. Completed actions
refresh the affected lists and checkout status.

The Issues action menu offers `D`, `f`, `R` and `B` even for issues without a
linked advisory. `f` runs in a checkout with a remote for the issue's repository.
The agent follows `AGENTS.md`, makes changes in the working tree and shows a summary.
`R` uses the issue discussion, code and `AGENTS.md` to recommend an approach.
`B` searches the same project's tracker, including closed issues, and proposes
cross-references when they add context. Edit proposed comments and confirm each
one separately before posting.

Status requests show a loading screen that can be closed with Escape, Ctrl+C or `q`.
Confirmed CVE and lifecycle updates also run in the background, allowing navigation
while they finish. Further changes and quitting wait for the update to complete; its
result appears in the status line and triggers a fresh advisory reload.

In the commit and issues/PRs views, advisory actions act on the advisory that references
the selected item. If there is none, press `n` to prepare a draft, review it in `$EDITOR`,
then `c` to request a CVE. Issue/PR links require their full URL in the advisory description.
Creating a draft does not request a CVE, publish, or remove the label. Source reviews (`r`)
and comments (`D` in Issues and PRs/MRs) work independently of linked advisories. Source reviews open as Markdown
in `$EDITOR`; posting to an issue/PR/MR requires confirming the preview. Commit reviews
stay local. Use `--label ''` to include unlabelled items and `--grep ''` for all commits,
or save those defaults with `git config --local gsadv.label ''` and `gsadv.grep ''`.

Local invalid tags apply only to the selected item. Press `i`, enter a reason such as
"No tagged release shipped vulnerable code", and press Enter to save; Escape or Ctrl+C
cancels. An empty reason is rejected. Tagged rows show `[invalid]`, the status line shows
the reason, and the actions menu wraps long reasons. Press `I` to remove the tag. The
`/` filter also searches `invalid` and the reason. Tags survive restarts. `.` reloads tags
changed by another gsadv process. They leave GitHub/GitLab state and linked items unchanged. On GitLab, a disclosure ID
and its issue URL identify the same tag, including when selected in different tabs.

`b` also works on commits and issues/PRs without a linked advisory. It prompts for optional
search instructions, such as "Look for the same missing bounds check in related parsers
and callers." Enter starts; Escape or Ctrl+C cancels. The selected source and any linked
advisory are sent to the configured AI, which searches the current checkout for related
mistakes. The findings report opens in the Markdown viewer; it does not update an advisory.
The source, prompt and reply remain in the printed recovery directory. Use
`gsadv resume <directory>` to reopen the report. See [the search prompt](ai-agent.md#finding-similar-bugs).

The `r` prompt accepts optional review instructions, for example: "Check the affected
versions and whether the fix addresses the root cause." Press Enter to start, or Ctrl+C
or Escape to cancel without running the AI. The `n` input prompt accepts the same cancel
keys. Ctrl+C while the AI is running or at a recovery prompt cancels that operation and
returns to the list, keeping the recovery files printed before it started. An interrupted
editor also returns to the list with terminal settings restored; unsaved editor buffers
cannot be recovered by `gsadv`.

After a review or edit, enter `v` to view the current advisory, `r` to review it again
with new context, `b` to find similar bugs, or `e` to edit it. The same prompt appears after
closing the advisory viewer. Enter alone, Escape or Ctrl+C returns to the list. Views and reviews fetch the
advisory from GitHub each time. A save is reported only after reloading and checking the
editable fields; verification failures retain the recovery files.

The list footer has one shortcut row for Actions, navigation, filters and help.
The status line above it shows selection details or the result of the last action.
The Actions panel and `?` show the same groups. Linked actions include the
advisory or disclosure ID. In split previews, `?` prefixes menu shortcuts
with `a then` when their usual keys scroll the preview.
Press `a` to find item actions, settings and reload, or `?` for navigation and
other shortcuts. The Actions menu includes lifecycle and CVE commands appropriate
to the selected advisory, including a linked advisory in Commits, Issues or PRs.
Lifecycle changes and GitHub CVE requests ask for confirmation.

Published advisories without a CVE offer `c request CVE`. On success, the list shows
`requested*`, meaning gsadv recorded GitHub accepting the request. The record is saved
locally and restored after closing and reopening the app. Press `.` to refresh the
assigned CVE. `s` displays server details and the locally recorded acceptance time.
The TUI suppresses repeat requests while the record exists, including after a restart.
Assigned IDs replace the marker on refresh. See [local record storage](configuration.md#local-cve-request-records).

Each tab keeps its own state filter. Source links still use all advisories.
Press `/`, type a substring, and press Enter to filter by row data such as a title, CVE,
commit hash, issue/PR number or linked advisory ID. An empty query clears the text filter;
Escape or Ctrl+C cancels without changing it. Each tab retains its own query across tab
switches and reloads. Advisory text and state filters combine. Applying either filter
returns to the first matching row; the active text query appears above the shortcuts.

Tab navigation selects linked entries only when they match the destination text filter.
Jumping to a linked advisory outside the state filter switches its state filter back to all.

## Credits screen

Press `C` in the list or actions menu, or run `gsadv credits <ghsa>` directly. In the
commit and issue/PR views, this opens credits for the linked advisory. The screen lists
each GitHub username and role, with an explanation of the selected role below the list.

| Key | Action |
| --- | --- |
| `a` | add a username and choose a role |
| `e` / `enter` | edit the selected username and role |
| `d` / `x` | remove the selected entry locally |
| `j` / `k`, arrows, mouse wheel | move through entries or the role picker |
| `J` / `K` | move ten entries |
| `?` | browse every supported role without changing entries |
| `s` | save the current credits to GitHub |
| `u` | undo all changes since opening the screen or the last successful save |
| `q` / `Esc` / `Ctrl+C` | return; if changed, choose save, discard or cancel |

Usernames accept an optional leading `@`. In the username form, Backspace deletes,
Ctrl+U clears the current name, and Enter continues to the role picker. Escape or Ctrl+C
cancels either form without changing the list. Pick a role with arrows or `j`/`k` and
Enter, or choose its numbered shortcut (`1`–`9`, `0` for the tenth role).

The [GitHub credit roles](https://docs.github.com/en/rest/security-advisories/repository-advisories#update-a-repository-security-advisory)
are:

| Role | Contribution |
| --- | --- |
| `finder` | discovered the vulnerability |
| `reporter` | reported the vulnerability |
| `analyst` | analyzed or documented the vulnerability |
| `coordinator` | coordinated disclosure and response |
| `remediation_developer` | developed the fix |
| `remediation_reviewer` | reviewed the fix |
| `remediation_verifier` | verified the fix |
| `tool` | tool used in discovery or investigation |
| `sponsor` | supported or funded the work |
| `other` | another contribution |

Add separate entries if one person has several roles, such as finder and reporter.
Duplicate username/role pairs are rejected, ignoring username case. GitHub validates
that the usernames exist when saving. A failed save displays the error and retains your
staged edits for correction or retry. Deleting every entry and saving clears all credits.
Only the credits field is updated; the advisory text, severity and other fields are
unaffected. This screen does not run the AI, and the plain-text `credits:` format remains
available in the regular editor.

## Terminal behavior

Action groups and statuses use color when available. Set `NO_COLOR=1` for plain
colors or `GSADV_ICONS=text` for text badges. Markdown views align tables and color
fenced diffs. Use `[` and `]` to move between headings, diff files and hunks.

The lists and forms use the actual terminal dimensions, including very narrow or short
windows. Rows are clipped at Unicode character boundaries using terminal cell widths,
so wide characters and severity circles do not wrap into neighboring rows. Narrow lists
use compact columns, prioritizing titles on the smallest widths; open an entry for its
full text. Short windows hide headers and shortcuts as needed to keep at least one entry
visible. Selection and scrolling stay within the list after resizing or filtering.

Menus, help, status details and confirmations wrap to the available width and scroll
with `j`/`k`, arrows or the mouse wheel; `J`/`K` and Page Down/Page Up move a page. Their
action keys still work, and Enter or Escape closes the screen without taking an action.

The TUI uses the alternate terminal screen and redraws only changed lines, avoiding
full-screen flashes and leaving the previous terminal contents intact on exit. An
unchanged reload does not repaint the screen. Filters and advisory links are computed
when data or filters change, and formatted rows are cached until data or width changes.
Moving within a page normally paints only the old and new selections and any changed
status or action hints. Idle polling does not rebuild frames. Viewers, editors and AI workflows run
outside this screen with normal terminal settings, then return to the list.

After leaving the `r2` or pager view, use the advisory action prompt to view, review or
edit again, or press Enter to return to the list.

Mouse reporting is enabled while the TUI is active, so the wheel moves the selection
instead of the terminal scrollback. It is disabled when opening a viewer, editor or
text input prompt, and when quitting.

The first row shows the repository and local Git status: the latest commit hash,
clean, unstaged, staged, untracked or conflicted indicators, then the commit subject.
The status refers to the current checkout, even when `-r` selects another GitHub repository;
it shows `unavailable` outside a working tree and `HEAD unavailable` when no commit can be read.
It refreshes with `.` and after returning from a viewer, editor or AI workflow.
Tabs occupy the second row, with the active view in brackets and the advisory state filter
and issue label shown when space permits. Narrow windows omit counts and filters before
falling back to the active tab; short windows prioritize the tab row over repository details.
Choose the agent in Settings (`,`). The saved project choice and any active
environment override appear on the `ai` row. The launch panel and `?` help
show the effective agent.
