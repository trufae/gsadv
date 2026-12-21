module gsadv

import os
import json2
import net.urllib
import regex
import time

struct GitLab {
	Repository
}

fn (api GitLab) pr_head_ref(number string) string {
	return 'refs/merge-requests/${number}/head'
}

fn (api GitLab) create_fix_pr(base string, head string, title string, body string) !string {
	payload := json2.encode({'target_branch': base, 'source_branch': head, 'title': title, 'description': body})
	mr := json2.decode[GitLabIssue](api.send('POST', '${api.project()}/merge_requests', payload)!)!
	return mr.web_url
}

fn (api GitLab) credits(_ string) ![]Credit {
	return error('GitLab has no structured advisory credits; use edit to maintain attribution in the report')
}

fn (api GitLab) update_credits(_ string, _ []Credit) ! {
	return error('GitLab has no structured advisory credits; use edit')
}

// Keep the serialized marker compatible with existing disclosure issues.
const gitlab_advisory_marker = '<!-- ghadv:advisory -->\n```text\n'

struct GitLabUser {
	username string
}

struct GitLabIssue {
	iid int
	title string
	description string
	state string
	confidential bool
	web_url string
	labels []string
	author GitLabUser
	created_at string
	updated_at string
	closed_at string
	merged_at string
	merge_commit_sha string
	source_branch string
	target_branch string
	user_notes_count int
	diff_refs GitLabDiffRefs
}

struct GitLabDiffRefs {
	base_sha string
}

fn (api GitLab) pr_chat_details(s Source) !PrChatDetails {
	item := json2.decode[GitLabIssue](api.request(api.source_path(s))!)!
	return PrChatDetails{title: item.title, description: item.description, base: item.diff_refs.base_sha}
}

struct GitLabNote {
	id int
	body string
	author GitLabUser
	created_at string
}

struct GitLabDiff {
	old_path string
	new_path string
	diff string
	too_large bool
	collapsed bool
}

struct GitLabCommit {
	id string
	message string
	author_name string
	web_url string
}

struct GitLabRelease {
	tag_name string
	released_at string
	upcoming_release bool
}

fn (api GitLab) releases() !map[string]string {
	mut releases := map[string]string{}
	for release in api.list[GitLabRelease]('${api.project()}/releases?per_page=100')! {
		releases[release.tag_name] = gitlab_release_state(release, time.utc())
	}
	return releases
}

fn gitlab_release_state(release GitLabRelease, now time.Time) string {
	if release.upcoming_release { return 'upcoming' }
	date := time.parse_rfc3339(release.released_at) or { return 'unknown' }
	return if date > now { 'upcoming' } else { 'released' }
}

struct GitLabEdit {
	title string
	description string
}

struct GitLabCreate {
	title string
	description string
	confidential bool = true
	labels string
}

pub fn gitlab_advisory_label() string {
	label := setting('ADVISORY_LABEL') or { '' }
	return if label != '' { label } else { 'security-advisory' }
}

fn (api GitLab) project() string {
	return 'projects/' + urllib.path_escape(api.repo)
}

fn (api GitLab) request(args ...string) !string {
	r := os.exec(['glab', 'api', '--hostname', api.host, ...args])
	if r.exit_code != 0 { return error(r.output.trim_space()) }
	return r.output
}

fn (api GitLab) send(method string, path string, payload string) !string {
	dir := create_temp_dir('gsadv-gitlab-')!
	defer { os.rmdir_all(dir) or {} }
	file := os.join_path(dir, 'payload.json')
	os.write_file(file, payload)!
	return api.request('--method', method, path, '--input', file)
}

fn (api GitLab) comment(s Source, body string) !string {
	note := json2.decode[GitLabNote](api.send('POST', '${api.project()}/${s.kind}/${s.ref}/notes',
		json2.encode({'body': body}))!)!
	if note.id == 0 { return error('Comment accepted but no note ID returned; check ${s.url} before retrying') }
	return '${s.url}#note_${note.id}'
}

fn (api GitLab) list[T](path string) ![]T {
	out := api.request(path, '--paginate', '--output', 'ndjson')!
	mut items := []T{}
	for line in out.split_into_lines().filter(it.trim_space() != '') {
		items << json2.decode[T](line)!
	}
	return items
}

fn gitlab_iid(id string) !string {
	number := id.trim_string_left('GL-').trim_string_left('#')
	if number == '' || !number.bytes().all(it.is_digit()) || number.u64() == 0 {
		return error('expected a GitLab disclosure ID such as GL-123')
	}
	return number
}

fn (api GitLab) issue(id string) !GitLabIssue {
	iid := gitlab_iid(id)!
	issue := json2.decode[GitLabIssue](api.request('${api.project()}/issues/${iid}')!)!
	if issue.iid == 0 { return error('GitLab returned an issue without an IID') }
	return issue
}

fn text_matches(text string, pattern string) []string {
	mut re := regex.regex_opt(pattern) or { return []string{} }
	mut matches := []string{}
	for value in re.find_all_str(text) {
		if value !in matches { matches << value }
	}
	return matches
}

fn gitlab_cves(issue GitLabIssue) string {
	ids := text_matches('${issue.title}\n${issue.description}', 'CVE-[0-9]{4}-[0-9]{4,}')
	return if ids.len == 0 { '-' } else { ids.join(',') }
}

// The issue title is authoritative. Metadata is ordinary issue text, not native
// GitLab security fields. Unstructured labeled reports can be edited losslessly.
fn gitlab_issue_advisory(issue GitLabIssue) !Advisory {
	if !issue.description.starts_with(gitlab_advisory_marker) {
		return Advisory{summary: issue.title, description: issue.description}
	}
	text := issue.description[gitlab_advisory_marker.len..]
	end := text.index('\n```\n\n') or { return error('damaged gsadv metadata in GL-${issue.iid}; repair the issue description') }
	mut a := parse_advisory(text[..end] + '\n---\n' + text[end + 6..])!
	a.summary = issue.title
	return a
}

fn gitlab_description(a Advisory) string {
	text := advisory_text(a)
	return gitlab_advisory_marker + text.all_before('\n---\n') + '\n```\n\n' + a.description
}

fn (api GitLab) advisory(id string) !string {
	issue := api.issue(id)!
	visibility := if issue.confidential { 'confidential' } else { 'public' }
	return '# GL-${issue.iid} ${issue.state} ${visibility} ${gitlab_cves(issue)} ${issue.web_url}\n' + advisory_text(gitlab_issue_advisory(issue)!)
}

fn (api GitLab) list_advisories(state string, keyword string) ![]AdvisorySummary {
	filter := if state in ['', 'all'] { 'all' } else { state }
	items := api.list[GitLabIssue]('${api.project()}/issues?scope=all&state=${filter}&per_page=100&labels=${urllib.query_escape(gitlab_advisory_label())}')!
	mut rows := []AdvisorySummary{}
	for item in items {
		advisory_id := 'GL-${item.iid}'
		if keyword != '' && ![advisory_id, item.title, item.description].any(it.to_lower().contains(keyword)) { continue }
		a := gitlab_issue_advisory(item)!
		mut urls := [item.web_url]
		mut references := text_matches(item.description, '[0-9a-f]{10,40}')
		for part in item.description.split('OSS-SCAN - ')[1..] {
			id := ant_id_prefix(part)
			if id != '' && id !in references { references << id }
		}
		for token in item.description.fields() {
			if at := token.index('https://') {
				url := token[at..].trim_right(').,;]>"')
				if s := api.Repository.source(url) { urls << s.url }
			}
		}
		rows << AdvisorySummary{
			id: advisory_id
			state: item.state
			cve: gitlab_cves(item)
			updated_at: item.updated_at
			severity: a.severity
			summary: item.title
			references: references
			urls: urls
			visibility: if item.confidential { 'confidential' } else { 'public' }
			fixed_in: a.vulnerabilities.map(if it.patched_versions.trim_space() == '' { 'unknown' } else { it.patched_versions.trim_space() }).join('; ')
			affected: a.vulnerabilities.map(it.package.name + ': ' + if it.vulnerable_version_range == '' { 'unknown' } else { it.vulnerable_version_range }).join('; ')
		}
	}
	return rows
}

// Keeps row URLs in the /-/issues/ form that local marks and source() keys use.
fn gitlab_web_url(url string) string {
	return url.replace_once('/-/work_items/', '/-/issues/')
}

fn (api GitLab) tracker_path(query IssueQuery) string {
	filter := if query.label == '' { '' } else { '&labels=${urllib.query_escape(query.label)}' }
	kind := if query.kind == .pulls { 'merge_requests' } else { 'issues' }
	return '${api.project()}/${kind}?scope=all&state=${query.state}&per_page=100${filter}'
}

fn gitlab_tracker_item(item GitLabIssue, kind IssueKind) !TrackerItem {
	if item.iid == 0 || item.web_url == '' { return error('provider returned an invalid issue or PR/MR record') }
	return TrackerItem{
		url: gitlab_web_url(item.web_url)
		number: u64(item.iid)
		kind: if kind == .pulls { 'mr' } else { 'issue' }
		state: item.state
		title: item.title
		comments: item.user_notes_count
		updated_at: item.updated_at
		author: item.author.username
	}
}

fn (api GitLab) list_issues(query IssueQuery) ![]TrackerItem {
	items := api.list[GitLabIssue](api.tracker_path(query))!
	mut rows := []TrackerItem{cap: items.len}
	for item in items { rows << gitlab_tracker_item(item, query.kind)! }
	return rows
}

fn (api GitLab) issue_page(query IssueQuery, page int) !([]TrackerItem, bool) {
	out := api.request('${api.tracker_path(query)}&page=${page}',
		'--output', 'ndjson')!
	lines := out.split_into_lines().filter(it.trim_space() != '')
	mut rows := []TrackerItem{cap: lines.len}
	for line in lines {
		item := json2.decode[GitLabIssue](line)!
		rows << gitlab_tracker_item(item, query.kind)!
	}
	return rows, rows.len == 100
}

fn (api GitLab) status(id string) !string {
	issue := api.issue(id)!
	return 'disclosure: GL-${issue.iid}\nstate: ${issue.state}\nvisibility: ' +
		if issue.confidential { 'confidential' } else { 'public' } +
		'\ncve references: ${gitlab_cves(issue)}\ncreated: ${issue.created_at}\nupdated: ${issue.updated_at}\nclosed: ${issue.closed_at}\nurl: ${issue.web_url}\n\nThis is a GitLab issue, not a published CVE record.'
}

fn (api GitLab) source_text(s Source, with_patch bool) !string {
	if s.kind == 'commit' {
		path := '${api.project()}/repository/commits/${urllib.path_escape(s.ref)}'
		commit := json2.decode[GitLabCommit](api.request(path)!)!
		return '# ${commit.id}\nAuthor: ${commit.author_name}\nURL: ${commit.web_url}\n\n${commit.message}\n\n' + diff_evidence(api.diff('${path}/diff?per_page=100')!)
	}
	item := json2.decode[GitLabIssue](api.request(api.source_path(s))!)!
	mut text := gitlab_source_description(item, s.kind) + '\n\n## Discussion\n' +
		api.source_notes(s, item.web_url)!
	if s.kind == 'merge_requests' && with_patch { text += '\nMR patch:\n' + diff_evidence(api.pr_diff(s.ref)!) }
	return text
}

fn gitlab_source_description(item GitLabIssue, kind string) string {
	mut text := '# ${item.title}\n\nURL: ${item.web_url}\nAuthor: @${item.author.username}\nState: ${item.state}\nConfidential: ${item.confidential}\n'
	if kind == 'merge_requests' {
		text += 'Merged: ${item.state == 'merged'}\nMerged at: ${item.merged_at}\nMerge commit: ${item.merge_commit_sha}\nBase: ${item.target_branch}\nHead: ${item.source_branch}\n'
	}
	return text + '\n${item.description}'
}

fn (api GitLab) source_description(s Source) !string {
	item := json2.decode[GitLabIssue](api.request(api.source_path(s))!)!
	return gitlab_source_description(item, s.kind)
}

fn (api GitLab) source_comments(s Source) !string {
	return api.source_notes(s, s.url)
}

fn (api GitLab) source_notes(s Source, url string) !string {
	mut text := ''
	for note in api.list[GitLabNote]('${api.source_path(s)}/notes?per_page=100&sort=asc')! {
		heading := source_comment_heading(note.author.username, note.created_at)
		text += '\n${heading}\n${url}#note_${note.id}\n\n${note.body}\n'
	}
	return text
}

fn (api GitLab) source_path(s Source) string {
	return '${api.project()}/${s.kind}/${s.ref}'
}

fn (api GitLab) source_field(s Source, field SourceField) !string {
	item := json2.decode[GitLabIssue](api.request(api.source_path(s))!)!
	return if field == .title { item.title } else { item.description }
}

fn (api GitLab) update_source_field(s Source, field SourceField, value string) ! {
	api.send('PUT', api.source_path(s), json2.encode({field.str(): value}))!
}

fn (api GitLab) close_tracker(s Source) ! {
	api.send('PUT', api.source_path(s), json2.encode({'state_event': 'close'}))!
}

struct GitLabMergeTarget {
	sha string
	target_branch string
}

struct GitLabMergePayload {
	squash bool
	sha string
}

fn (api GitLab) merge_target(s Source) !PrMergeTarget {
	item := json2.decode[GitLabMergeTarget](api.request(api.source_path(s))!)!
	return PrMergeTarget{head: item.sha, base: item.target_branch}
}

fn (api GitLab) merge_pr(s Source, method MergeMethod, head string) ! {
	item := json2.decode[GitLabIssue](api.send('PUT', '${api.source_path(s)}/merge',
		json2.encode(GitLabMergePayload{squash: method == .squash, sha: head}))!)!
	if item.state != 'merged' { return error('GitLab did not confirm the merge. Check ${s.url} before retrying.') }
}

fn (api GitLab) pr_diff(ref string) !string {
	return api.diff('${api.project()}/merge_requests/${ref}/diffs?per_page=100')
}

fn (api GitLab) diff(path string) !string {
	mut text := ''
	for diff in api.list[GitLabDiff](path)! {
		text += 'diff --git a/${diff.old_path} b/${diff.new_path}\n--- a/${diff.old_path}\n+++ b/${diff.new_path}\n${diff.diff}\n'
		if diff.too_large || diff.collapsed || diff.diff == '' { text += '[GitLab omitted this diff; inspect the commit locally.]\n' }
	}
	return text
}

fn (api GitLab) create_advisory(a Advisory) !string {
	return api.create_disclosure(a, gitlab_advisory_label())
}

fn (api GitLab) create_disclosure(a Advisory, label string) !string {
	payload := GitLabCreate{title: a.summary, description: gitlab_description(a), labels: label}
	issue := json2.decode[GitLabIssue](api.send('POST', '${api.project()}/issues', json2.encode(payload))!)!
	if issue.iid == 0 { return error('GitLab accepted creation but returned no issue IID; check the project before retrying') }
	if !issue.confidential { return error('GL-${issue.iid} was created but GitLab did not confirm confidentiality; inspect ${issue.web_url}') }
	return 'GL-${issue.iid}'
}

fn (api GitLab) write_advisory(id string, a Advisory) ! {
	iid := gitlab_iid(id)!
	// Editing content never changes labels, state or confidentiality.
	api.send('PUT', '${api.project()}/issues/${iid}', json2.encode(GitLabEdit{a.summary, gitlab_description(a)}))!
}

fn (api GitLab) set_state(id string, state string) ! {
	if state !in ['opened', 'closed'] { return error('GitLab disclosures use opened/closed; use reopen or close. Publishing is not supported; manage visibility on GitLab.') }
	iid := gitlab_iid(id)!
	event := if state == 'opened' { 'reopen' } else { 'close' }
	api.send('PUT', '${api.project()}/issues/${iid}', json2.encode({'state_event': event}))!
}

fn (api GitLab) request_cve(id string) !string {
	issue := api.issue(id)!
	if api.host != 'gitlab.com' {
		return 'GitLab CNA requests are available for public projects on GitLab.com, not this host.\nUse your CNA to request a CVE, then record its ID in ${issue.web_url}'
	}
	return 'No CVE request was submitted. GitLab uses a separate CVE request issue.\nFor a public GitLab.com project, a Maintainer/Owner can open the confidential disclosure\nand select Create CVE ID Request: ${issue.web_url}\n' +
		if issue.confidential { '' } else { 'This issue is currently public; GitLab requires a confidential source issue.\n' } +
		'https://docs.gitlab.com/user/application_security/cve_id_request/'
}
