# How it works

`gsadv` combines authenticated provider APIs with local AI/editor workflows.
GitHub requests use `gh api`; GitLab requests use `glab api`. API arguments are arrays,
and each request receives the resolved host explicitly.

## V module

The dependency runs from the terminal application in `src/*.v` to the importable
`gsadv` module in `src/gsadv/`. A caller needs only that module and the V standard
library to compile. See the [build example](../README.md#using-gsadv-from-v).

`gsadv.repository_location(input, provider, host)` validates a URL or project path
without reading the current checkout. Supply `github` or `gitlab` for custom hosts.
`gsadv.configured_repository(source_url)` also uses project settings and remote
detection. Pass an empty string when there is no source URL. Both return a
`gsadv.Repository` with the provider, host and project path.

| Task | API |
| --- | --- |
| List advisories | `repo.advisories(keyword: 'parser', with_releases: true, with_marks: true)` returns `[]AdvisorySummary`. Both extra lookups are optional. |
| Link sources | Build `gsadv.advisory_links(items)` once per snapshot. Its `find(url)` or `find(sha, finding_id)` returns the item index or `-1`. |
| Read or edit | `repo.advisory(id)` returns editable fields. `repo.advisory_document(id)` keeps the original text and provider comments. Use `gsadv.parse_advisory(text)` and `gsadv.advisory_text(value)` to convert. |
| Review and save | `repo.apply_review_proposal(id, original, proposal)` checks for concurrent changes. `repo.update_advisory(id, value)` writes directly and verifies the reloaded fields. |
| Change state | `repo.suggested_actions(state)` returns lifecycle actions. After confirmation call `repo.advisory_action(action, id)`. GitLab visibility is independent of state. |
| Browse discussions | `repo.tracker(query)` returns all matching items with marks. `repo.tracker_page(query, page)` loads one page without marks. Start at 1 and continue while the returned boolean is true. |
| Close an issue or PR/MR | Resolve the target with `repo.discussion_source(url, .mixed)`, then call `repo.close_tracker(target, text)`. Empty text skips the comment. |
| Merge a PR/MR | Read the head and base with `repo.merge_target(source)`, confirm, then call `repo.merge_pr(source, method, target.head)`. `repo.merge_methods()` lists the supported methods. |
| Manage saved drafts | Use the `id` and `updated` values from `repo.review_drafts()` with `review_draft`, `edit_draft`, `discard_draft` and `submit_draft`. Reload the list after an edit. |
| Read local data | `gsadv.commits()`, `gsadv.find_reports(base, attic)`, `gsadv.find_follow_ups(base, attic)` and `gsadv.agent_runs()` return typed records. |

Calls are synchronous. The frontend handles scheduling, cancellation, confirmation
and display. For polling, `repo.watch_tracker` delivers a batch of `TrackerEvent`
values to a callback under the checkpoint lock. Return an error if delivery fails
so the next poll can retry. A successful draft submission can carry local cleanup
warnings. Show these to the user without repeating the remote write.

The current working directory determines the checkout for Git history and project
settings. Selecting a remote repository does not switch checkouts. Provider
credentials, cache and state directories belong to the running process.

## Where to make changes

- `src/gsadv/repository.v` and `provider.v` resolve identity and dispatch operations.
  Private adapters in `github.v` and `gitlab.v` handle requests and responses.
- `src/gsadv/advisory.v`, `advisories.v`, `tracker.v` and `sources.v` define the
  shared records and queries. Keep presentation and user input outside this module.
- `src/gsadv.v`, `src/cli.v` and `src/cli_actions.v` handle command dispatch.
  `src/tui.v` and `src/tui_data.v` manage terminal interaction and background
  loading. `src/records.v` converts typed data for the terminal lists.
- `src/workflow.v` drives editors and AI processes. The reusable module owns
  session metadata, draft version checks, review diffs and submission receipts.

## GitHub endpoints

| Operation | Endpoint |
| --- | --- |
| List / filter | `GET /repos/{owner}/{repo}/security-advisories` with optional `state` query |
| Read | `GET /repos/{owner}/{repo}/security-advisories/{ghsa_id}` |
| Create draft | `POST /repos/{owner}/{repo}/security-advisories` |
| Update draft | `PATCH /repos/{owner}/{repo}/security-advisories/{ghsa_id}` |
| Request CVE | `POST /repos/{owner}/{repo}/security-advisories/{ghsa_id}/cve` |
| Accept / reopen / publish / close | `PATCH .../{ghsa_id}` with `state=draft` / `published` / `closed` |
| Commit patch | `GET /repos/{owner}/{repo}/commits/{sha}` with the `vnd.github.patch` media type |
| Labeled issues/PRs | `GET /repos/{owner}/{repo}/issues?state=...&labels=...` (paginated) |
| Issue / PR details | `GET /repos/{owner}/{repo}/issues/{number}` or `.../pulls/{number}` |
| Close an issue / PR | `GET .../issues/{number}` to verify the target before any comment, then `PATCH` the issue or PR endpoint with `state=closed` |
| Discussion | `GET /repos/{owner}/{repo}/issues/{number}/comments` (paginated, also for PRs) |
| PR patch | `GET /repos/{owner}/{repo}/pulls/{number}` with the `vnd.github.patch` media type |

Advisories are read and written through the text format in
[advisory-format.md](advisory-format.md), which is converted to and from JSON before each
request.

CVE requests use a separate endpoint and do not change the advisory's state. `status`
reads the same advisory endpoint without converting lifecycle metadata to editable fields.

## GitLab endpoints

Project paths, including subgroup separators, are URL-encoded as one API path segment.
List requests use `glab api --paginate --output ndjson`; JSON decoding stays inside V.
The provider does not depend on `jq` or GitLab Ultimate.

| Operation | Endpoint |
| --- | --- |
| List disclosure issues | `GET /projects/{path}/issues?scope=all&state=...&labels=...` |
| Read disclosure | `GET /projects/{path}/issues/{iid}` |
| Create disclosure | `POST /projects/{path}/issues` with title, description, label and `confidential=true` |
| Edit disclosure | `PUT /projects/{path}/issues/{iid}` with title and description only |
| Close/reopen | same `PUT` with `state_event=close` or `reopen` only |
| Labeled sources | separate paginated issue and merge-request lists with `state=all` |
| Source details | `GET /projects/{path}/issues/{iid}` or `.../merge_requests/{iid}` |
| Close an issue / MR | `PUT` the same endpoint with `state_event=close` |
| Notes | `GET .../{iid}/notes?sort=asc` (paginated) |
| MR diffs | `GET .../merge_requests/{iid}/diffs` (paginated) |
| Commit details/diffs | `GET .../repository/commits/{sha}` and `.../{sha}/diff` |
| CVE request | read the disclosure and show instructions; no mutation |

`GL-123` refers to issue IID 123. Editable fields are serialized into marked Markdown
in its description; native title, state and confidentiality remain authoritative.
Content updates are reloaded and compared before success is reported. Provider, host,
project and disclosure label are saved in recovery sessions. See [GitLab support](gitlab.md)
for permissions and the distinction from Ultimate vulnerabilities and the advisory database.

## Commit linking

Linking is local: the description of each advisory is scanned for 10–40 character hex ids,
and a commit is matched when its sha starts with one of them. That is what lets the commit
view show which fix already has an advisory.

Issue/PR linking scans advisory descriptions for full `https://<host>/owner/repo/issues/number`
or `/pull/number` references on the selected GitHub host. Matching uses the entire URL,
so issue 12 does not match 123.
No GitHub labels or issue/PR states are changed.

GitLab linking also recognizes full issue, MR and commit URLs for the selected host and
project. A disclosure includes its own issue URL as a link, so selecting that issue can
jump to its disclosure entry. Local tags use the same identity for a `GL-` ID and its
canonical issue URL. Other linked sources retain independent tags.
