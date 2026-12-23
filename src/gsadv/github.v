module gsadv

import os
import json2
import net.urllib
import time

struct GitHub {
	Repository
}

fn (api GitHub) pr_head_ref(number string) string {
	return 'refs/pull/${number}/head'
}

fn (api GitHub) create_fix_pr(base string, head string, title string, body string) !string {
	return api.send('POST', 'repos/${api.repo}/pulls',
		json2.encode({'base': base, 'head': head, 'title': title, 'body': body}), '.html_url')!.trim_space()
}

const jq_text = '"# \\(.ghsa_id) \\(.state) \\(.cve_id // "no-cve") \\(.html_url)
summary: \\(.summary)
severity: \\(.severity // "")
cvss: \\(.cvss.vector_string // "")
cwe: \\([.cwes[]?.cwe_id] | join(", "))
credits: \\([.credits[]? | "\\(.login):\\(.type)"] | join(", "))
" + ([.vulnerabilities[]? | "package: \\(.package.name // "")
ecosystem: \\(.package.ecosystem)
affected: \\(.vulnerable_version_range // "")
patched: \\(.patched_versions // "")
"] | join("")) + "---\\n" + (.description // "")'

const jq_status = '"advisory: \\(.ghsa_id)
state: \\(.state)
cve: \\(.cve_id // "unassigned")
private report: \\(if .submission == null then "no" elif .submission.accepted then "accepted" else "not accepted" end)
created: \\(.created_at // "-")
updated: \\(.updated_at // "-")
published: \\(.published_at // "-")
closed: \\(.closed_at // "-")
withdrawn: \\(.withdrawn_at // "-")
private fork: \\(.private_fork.html_url // "-")
url: \\(.html_url)"'

const jq_source = '"# \\(.title)\n\nURL: \\(.html_url)\nAuthor: @\\(.user.login)\nState: \\(.state)\n" +
(if has("merged") then "Merged: \\(.merged)\nMerged at: \\(.merged_at // "-")\nMerge commit: \\(.merge_commit_sha // "-")\nBase: \\(.base.ref)\nHead: \\(.head.ref)\n" else "" end) +
"\n" + (.body // "")'

const jq_advisory_row = '[
  .ghsa_id, .state, .cve_id // "-", .severity // "-", .summary,
  (([.description // "" | scan("[0-9a-f]{10,40}")] +
    [.description // "" | scan("OSS-SCAN - ([A-Za-z0-9][A-Za-z0-9._-]*)") | .[0] | sub("[._-]+$"; "") |
      select(test("-") and test("[0-9]"))]) | join(",")),
  ([.description // "" | scan("https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(?:issues|pull)/[0-9]+")] | join(",")),
  "",
  ([.vulnerabilities[]? | (.patched_versions // "" | gsub("^\\\\s+|\\\\s+$"; "")) |
    if . == "" then "unknown" else . end] | unique | join("; ")),
  ([.vulnerabilities[]? | (.package.name // "package") + ": " +
    (if (.vulnerable_version_range // "") == "" then "unknown" else .vulnerable_version_range end)] | join("; ")),
  .updated_at // ""
] | @tsv'

fn (api GitHub) source_text(s Source, with_patch bool) !string {
	if s.kind == 'commit' {
		patch := api.request_diff('repos/${api.repo}/commits/${s.ref}', 'patch')!
		return patch#[..200000]
	}
	mut text := api.source_description(s)! + '\n## Discussion\n' + api.discussion_comments(s.ref)!
	if s.kind == 'pull' && with_patch {
		patch := api.request_diff('repos/${api.repo}/pulls/${s.ref}', 'patch')!
		text += '\nPR patch:\n${patch#[..200000]}'
	}
	return text
}

fn (api GitHub) source_description(s Source) !string {
	return api.request(api.source_path(s), '--jq', jq_source)
}

fn (api GitHub) source_comments(s Source) !string {
	if s.kind != 'pull' { return api.discussion_comments(s.ref) }
	return api.pr_conversation(s.ref, false)
}

fn (api GitHub) pr_conversation(ref string, include_reviews bool) !string {
	mut comments := api.comments_at('issues/${ref}')!
	comments << api.comments_at('pulls/${ref}')!
	if include_reviews {
		comments << api.comment_pages('pulls/${ref}/reviews',
			r'.[] | select(.submitted_at != null) | {author: (.user.login // "unknown"), html_url, body: (.state + "\n" + (.body // "")), created_at: .submitted_at} | @json')!
	}
	comments.sort(a.created_at < b.created_at)
	return comments.map(it.markdown()).join('\n')
}

fn (api GitHub) discussion_comments(ref string) !string {
	comments := api.comments_at('issues/${ref}')!
	return comments.map(it.markdown()).join('\n')
}

struct GitHubComment {
	author string
	html_url string
	body string
	created_at string
	path ?string
	line ?int
	original_line ?int
}

fn (comment GitHubComment) markdown() string {
	heading := source_comment_heading(comment.author, comment.created_at)
	mut text := '${heading}\n${comment.html_url}\n'
	if path := comment.path {
		location := if line := comment.line { '${path}:${line}' } else if line := comment.original_line {
			'${path}:${line} (original line)'
		} else { path }
		text += '\n${location}\n'
	}
	return text + '\n${comment.body}\n'
}

fn (api GitHub) comments_at(endpoint string) ![]GitHubComment {
	return api.comment_pages('${endpoint}/comments',
		'.[] | {author: (.user.login // "unknown"), html_url, body: (.body // ""), created_at, path, line, original_line} | @json')
}

fn (api GitHub) comment_pages(endpoint string, query string) ![]GitHubComment {
	output := api.request('--paginate', 'repos/${api.repo}/${endpoint}?per_page=100', '--jq', query)!
	mut comments := []GitHubComment{}
	for line in output.split_into_lines().filter(it != '') {
		comments << json2.decode[GitHubComment](line)!
	}
	return comments
}

fn (api GitHub) source_path(s Source) string {
	endpoint := if s.kind == 'pull' { 'pulls' } else { 'issues' }
	return 'repos/${api.repo}/${endpoint}/${s.ref}'
}

struct GitHubSourceText {
	title string
	body ?string
	base GitHubPrBase
}

struct GitHubPrBase {
	sha string
}

fn (api GitHub) pr_chat_details(s Source) !PrChatDetails {
	item := json2.decode[GitHubSourceText](api.request(api.source_path(s))!)!
	return PrChatDetails{title: item.title, description: item.body or { '' }, base: item.base.sha}
}

fn (api GitHub) source_field(s Source, field SourceField) !string {
	item := json2.decode[GitHubSourceText](api.request(api.source_path(s))!)!
	return if field == .title { item.title } else { item.body or { '' } }
}

fn (api GitHub) update_source_field(s Source, field SourceField, value string) ! {
	payload_field := if field == .title { 'title' } else { 'body' }
	api.send('PATCH', api.source_path(s), json2.encode({payload_field: value}), '.number')!
}

// GitHub issues and PRs share numbers and the endpoint for posting comments.
fn (api GitHub) check_close_target(s Source) ! {
	url := api.request('repos/${api.repo}/issues/${s.ref}', '--jq',
		'if .pull_request then .pull_request.html_url else .html_url end')!.trim_space()
	actual := api.discussion_source(url, .mixed) or {
		return error('Could not verify GitHub close target ${s.url}: ${err}')
	}
	if actual.kind != s.kind || actual.ref.trim_left('0') != s.ref.trim_left('0') {
		return error('GitHub returned ${actual.url} for ${s.url}. Close cancelled.')
	}
}

fn (api GitHub) close_tracker(s Source) ! {
	api.send('PATCH', api.source_path(s), json2.encode({'state': 'closed'}), '.number')!
}

struct GitHubMergeRef {
	sha string
	ref string
}

struct GitHubMergeTarget {
	head GitHubMergeRef
	base GitHubMergeRef
}

fn (api GitHub) merge_target(s Source) !PrMergeTarget {
	item := json2.decode[GitHubMergeTarget](api.request(api.source_path(s))!)!
	return PrMergeTarget{head: item.head.sha, base: item.base.ref}
}

fn (api GitHub) merge_pr(s Source, method MergeMethod, head string) ! {
	merged := api.send('PUT', '${api.source_path(s)}/merge',
		json2.encode({'merge_method': method.str(), 'sha': head}), '.merged')!
	if merged.trim_space() != 'true' { return error('GitHub did not confirm the merge. Check ${s.url} before retrying.') }
}

fn (api GitHub) pr_diff(ref string) !string {
	return api.request_diff('repos/${api.repo}/pulls/${ref}', 'diff')
}

struct GitHubReviewActor {
	login string
	kind string
}

struct GitHubReviewCommit {
	oid string
	committed_at string @[json: 'committedDate']
}

struct GitHubReviewCommitNode {
	commit GitHubReviewCommit
}

struct GitHubReviewNodes[T] {
	nodes []T
}

struct GitHubReviewNote {
	author GitHubReviewActor
	association string @[json: 'authorAssociation']
	body string
	state string
	created_at string @[json: 'createdAt']
	submitted_at string @[json: 'submittedAt']
	minimized bool @[json: 'isMinimized']
	commit GitHubReviewCommit
}

struct GitHubReviewThread {
	resolved bool @[json: 'isResolved']
	comments GitHubReviewNodes[GitHubReviewNote]
}

struct GitHubReviewDetails {
	number u64
	state string
	draft bool @[json: 'isDraft']
	head string @[json: 'headRefOid']
	author GitHubReviewActor
	commits GitHubReviewNodes[GitHubReviewCommitNode]
	comments GitHubReviewNodes[GitHubReviewNote]
	reviews GitHubReviewNodes[GitHubReviewNote]
	threads GitHubReviewNodes[GitHubReviewThread] @[json: 'reviewThreads']
}

struct GitHubReviewData {
	repository map[string]GitHubReviewDetails
}

struct GitHubReviewResponse {
	data GitHubReviewData
}

fn (node GitHubReviewNote) note(origin PrReviewOrigin, reply string) ?PrReviewNote {
	if node.minimized || node.author.login == '' || node.author.kind == 'Bot'
		|| node.author.login.ends_with('[bot]') { return none }
	at := if origin == .review { node.submitted_at } else { node.created_at }
	return PrReviewNote{
		author: node.author.login
		at: at
		body: node.body
		origin: origin
		state: node.state
		commit: node.commit.oid
		maintainer: node.association in ['OWNER', 'MEMBER', 'COLLABORATOR']
		replied: reply > at
	}
}

fn (details GitHubReviewDetails) status() PrReviewStatus {
	mut notes := []PrReviewNote{}
	for node in details.comments.nodes {
		if note := node.note(.discussion, '') { notes << note }
	}
	for node in details.reviews.nodes {
		if note := node.note(.review, '') { notes << note }
	}
	for discussion in details.threads.nodes {
		if discussion.resolved { continue }
		mut reply := ''
		for node in discussion.comments.nodes {
			if node.author.login == details.author.login && !node.minimized && node.created_at > reply {
				reply = node.created_at
			}
		}
		for node in discussion.comments.nodes {
			if note := node.note(.inline, reply) { notes << note }
		}
	}
	head_commit := details.commits.nodes[0] or { GitHubReviewCommitNode{} }
	return PrReview{details.state, details.draft, details.author.login, details.head,
		head_commit.commit.committed_at, notes}.status()
}

fn (api GitHub) review_statuses(numbers []u64) !map[u64]PrReviewStatus {
	owner := json2.encode(api.repo.all_before('/'))
	name := json2.encode(api.repo.all_after('/'))
	mut fields := []string{cap: numbers.len}
	for number in numbers {
		fields << 'p${number}: pullRequest(number: ${number}) {
			number state isDraft headRefOid author { login }
			commits(last: 1) { nodes { commit { committedDate } } }
			reviews(last: 16) { nodes {
				body state submittedAt authorAssociation author { login kind: __typename } commit { oid }
			} }
			comments(last: 24) { nodes {
				body createdAt authorAssociation isMinimized author { login kind: __typename }
			} }
			reviewThreads(last: 12) { nodes { isResolved comments(last: 4) { nodes {
				body createdAt isMinimized author { login kind: __typename }
			} } } }
		}'
	}
	query := '{ repository(owner: ${owner}, name: ${name}) { ${fields.join(' ')} } }'
	response := json2.decode[GitHubReviewResponse](api.request('graphql', '-f', 'query=${query}')!)!
	mut statuses := map[u64]PrReviewStatus{}
	for _, details in response.data.repository {
		if details.number > 0 { statuses[details.number] = details.status() }
	}
	return statuses
}

fn (api GitHub) request_diff(path string, format string) !string {
	// Keep raw diff content for the viewer and source evidence.
	header := 'Accept: application/vnd.github.${format}'
	return api.request('--allow-escape-sequences', '-H', header, path) or {
		// Older gh versions predate the flag and already return patches verbatim.
		if !err.msg().starts_with('unknown flag: --allow-escape-sequences') { return err }
		api.request('-H', header, path)!
	}
}

fn (api GitHub) advisory(id string) !string {
	return api.request('repos/${api.repo}/security-advisories/${id}', '--jq', jq_text)!.replace('\r', '')
}

fn (api GitHub) list_advisories(state string, keyword string) ![]AdvisorySummary {
	query := '?per_page=100' + if state in ['', 'all'] { '' } else { '&state=${state}' }
	filter := if keyword == '' { '' } else {
		needle := json2.encode(keyword)
		'select([.ghsa_id, .cve_id, .summary, .description] | any((. // "" | ascii_downcase) | contains(${needle}))) | '
	}
	out := api.request('--paginate', 'repos/${api.repo}/security-advisories${query}', '--jq',
		'.[] | ' + filter + jq_advisory_row.replace('https://github[.]com/', 'https://' + api.host.replace('.', '[.]') + '/'))!
	mut items := []AdvisorySummary{}
	for line in out.split_into_lines() {
		if line == '' { continue }
		row := line.split('\t')
		if row.len < 5 { return error('provider returned an invalid advisory record') }
		requested := if row[2] == '-' { api.cve_requested_at(row[0]) } else { '' }
		items << AdvisorySummary{
			id: row[0]
			state: row[1]
			cve: if requested != '' { 'requested*' } else { row[2] }
			cve_requested_at: requested
			updated_at: row[10] or { '' }
			severity: row[3]
			summary: row[4]
			references: (row[5] or { '' }).split(',').filter(it != '')
			urls: (row[6] or { '' }).split(',').filter(it != '')
			visibility: row[7] or { '' }
			fixed_in: row[8] or { '' }
			affected: row[9] or { '' }
		}
	}
	return items
}

fn (api GitHub) releases() !map[string]string {
	out := api.request('--paginate', 'repos/${api.repo}/releases?per_page=100', '--jq',
		'.[] | [.tag_name, (if .draft then "draft" elif .published_at == null then "unknown" elif .prerelease then "prerelease" else "released" end)] | @tsv')!
	mut releases := map[string]string{}
	for line in out.split_into_lines() {
		if line == '' { continue }
		fields := line.split('\t')
		if fields.len != 2 || fields[1] !in ['draft', 'unknown', 'prerelease', 'released'] {
			return error('invalid release data')
		}
		releases[fields[0]] = fields[1]
	}
	return releases
}

fn (api GitHub) status(id string) !string {
	text := api.request('repos/${api.repo}/security-advisories/${id}', '--jq', jq_status)!
	requested_at := api.cve_requested_at(id)
	cve := if requested_at != '' {
		'requested* (no CVE assigned)\nrequest accepted: ${requested_at} (recorded locally; current GitHub request status unavailable)\n' +
			if cve_follow_up(requested_at, time.now().unix()) {
				'At least 72h since acceptance. Check the advisory on GitHub for updates before retrying.'
			} else { 'GitHub usually reviews requests within 72 hours.' }
	} else {
		'unassigned (request status unknown; GitHub REST does not expose it)'
	}
	return text.replace_once('\ncve: unassigned\n', '\ncve: ${cve}\n')
}

pub fn cve_follow_up(stamp string, now i64) bool {
	requested := time.parse_rfc3339(stamp) or { return false }
	return now - requested.unix() >= 72 * 3600
}

// GitHub exposes assigned IDs, but no pending-request status. Keep a receipt of
// successful requests, shared by the CLI and TUI, without treating it as live status.
fn (api GitHub) cve_request_path(id string) string {
	return api.Repository.state_path('cve-requests', id)
}

fn (api GitHub) cve_requested_at(id string) string {
	text := os.read_file(api.cve_request_path(id)) or { return '' }
	stamp := text.trim_space()
	time.parse_rfc3339(stamp) or { return '' }
	return stamp
}

fn (api GitHub) save_cve_request(id string) ! {
	path := api.cve_request_path(id)
	os.mkdir_all(os.dir(path), mode: 0o700)!
	os.write_file(path, time.utc().format_rfc3339() + '\n')!
}

fn (api GitHub) request_cve(id string) !string {
	cve := api.request('repos/${api.repo}/security-advisories/${id}', '--jq', '.cve_id // ""')!.trim_space()
	if cve != '' {
		return 'CVE already assigned: ${cve}'
	}
	api.request('--method', 'POST', 'repos/${api.repo}/security-advisories/${id}/cve') or {
		hint := match true {
			err.msg().contains('HTTP 403') { 'Check repository advisory write permissions and repository visibility.' }
			err.msg().contains('HTTP 422') { 'Check the advisory on GitHub before retrying. Validation or rate limits can cause this response.' }
			else { 'Check the advisory on GitHub before retrying.' }
		}
		return error('CVE request for ${id} was not confirmed. ${hint} ${err}')
	}
	api.save_cve_request(id) or {
		return 'CVE request accepted, but could not save the local request receipt: ${err}. Check with gsadv status ${id}'
	}
	return 'CVE request accepted; assignment is asynchronous. Check with gsadv status ${id}'
}

// The issues endpoint includes pull requests. Closed items may still need a CVE.
fn (api GitHub) issues_path(label string, state string) string {
	filter := if label == '' { '' } else { '&labels=${urllib.query_escape(label)}' }
	return 'repos/${api.repo}/issues?state=${state}&per_page=100${filter}'
}

const jq_issues = '.[] | [(.pull_request.html_url // .html_url), .number, (if .pull_request then "PR" else "issue" end), .state, .title, .comments, .updated_at, (.user.login // "")] | @tsv'

fn github_tracker_item(row []string) !TrackerItem {
	if row.len < 5 || row[0] == '' || row[1].u64() == 0 || row[2] !in ['issue', 'PR', 'MR'] {
		return error('provider returned an invalid issue or PR/MR record')
	}
	return TrackerItem{
		url: row[0]
		number: row[1].u64()
		kind: row[2].to_lower()
		state: row[3]
		title: row[4]
		comments: (row[5] or { '' }).int()
		updated_at: row[6] or { '' }
		author: row[7] or { '' }
	}
}

fn github_tracker_items(out string) ![]TrackerItem {
	mut items := []TrackerItem{}
	for line in out.split_into_lines() {
		if line != '' { items << github_tracker_item(line.split('\t'))! }
	}
	return items
}

fn (api GitHub) list_issues(query IssueQuery) ![]TrackerItem {
	out := api.request('--paginate', api.issues_path(query.label, query.state), '--jq', jq_issues)!
	return github_tracker_items(out)
}

fn (api GitHub) issue_page(query IssueQuery, page int) !([]TrackerItem, bool) {
	out := api.request('${api.issues_path(query.label, query.state)}&page=${page}', '--jq', jq_issues)!
	rows := github_tracker_items(out)!
	return rows, rows.len == 100
}

struct AdvisoryCredits {
	credits []Credit
}

fn (api GitHub) credits(id string) ![]Credit {
	return json2.decode[[]Credit](api.request('repos/${api.repo}/security-advisories/${id}',
		'--jq', '.credits // []')!)
}

fn (api GitHub) update_credits(id string, credits []Credit) ! {
	api.send('PATCH', 'repos/${api.repo}/security-advisories/${id}',
		json2.encode(AdvisoryCredits{ credits: credits }), '.ghsa_id')!
}

fn (api GitHub) send(method string, path string, payload string, query string) !string {
	dir := create_temp_dir('gsadv-github-')!
	defer { os.rmdir_all(dir) or {} }
	f := os.join_path(dir, 'payload.json')
	os.write_file(f, payload)!
	return api.request('--method', method, path, '--input', f, '--jq', query)
}

fn (api GitHub) comment(s Source, body string) !string {
	return api.send('POST', 'repos/${api.repo}/issues/${s.ref}/comments',
		json2.encode({'body': body}), '.html_url')!.trim_space()
}

pub struct TrackerLabel {
pub:
	name string
	description string
	archived bool
}

fn (api GitHub) label_catalog() ![]TrackerLabel {
	output := api.request('--paginate', 'repos/${api.repo}/labels?per_page=100', '--jq',
		'.[] | {name, description: (.description // ""), archived: (.archived_at != null)} | @json')!
	mut labels := []TrackerLabel{}
	for line in output.split_into_lines() {
		if line != '' { labels << json2.decode[TrackerLabel](line)! }
	}
	return labels
}

// Pull requests share the issue labels endpoint and numbering.
fn (api GitHub) issue_labels(s Source) ![]string {
	return api.request('--paginate', 'repos/${api.repo}/issues/${s.ref}/labels?per_page=100', '--jq', '.[] | .name')!
		.split_into_lines().filter(it != '')
}

fn (api GitHub) create_tracker_label(label NewTrackerLabel) ! {
	created := api.send('POST', 'repos/${api.repo}/labels', json2.encode(label), '.name')!.trim_space()
	if created.to_lower() != label.name.to_lower() { return error('GitHub did not confirm creation of ${label.name}') }
}

fn (api GitHub) add_tracker_labels(s Source, labels []string) ! {
	if labels.len == 0 { return }
	output := api.send('POST', 'repos/${api.repo}/issues/${s.ref}/labels', json2.encode({'labels': labels}), '.[] | .name')!
	confirmed := output.split_into_lines().map(it.to_lower())
	missing := labels.filter(it.to_lower() !in confirmed)
	if missing.len > 0 { return error('GitHub did not confirm these labels on ${s.url}: ${missing.join(', ')}') }
}

fn (api GitHub) set_state(id string, state string) ! {
	api.request('--method', 'PATCH', 'repos/${api.repo}/security-advisories/${id}', '-f', 'state=${state}')!
}

fn (api GitHub) create_advisory(a Advisory) !string {
	return api.send('POST', 'repos/${api.repo}/security-advisories', json2.encode(a), '.ghsa_id')!.trim_space()
}

fn (api GitHub) write_advisory(id string, a Advisory) ! {
	api.send('PATCH', 'repos/${api.repo}/security-advisories/${id}', json2.encode(a), '.ghsa_id')!
}

fn (api GitHub) request(args ...string) !string {
	r := os.exec(['gh', 'api', '--hostname', api.host, ...args])
	if r.exit_code != 0 { return error(r.output.trim_space()) }
	return r.output
}
