module main

struct TrackerItem {
	url string
	number u64
	kind string
	state string
	title string
	comments int
	updated_at string
	author string
	mark ?Mark
}

// GitHub serves both types from /issues. GitLab has separate endpoints.
fn (api Repository) tracker_rows(query IssueQuery) ![][]string {
	if api.provider == 'github' {
		rows := api.list_issues(query)!
		return rows.filter(query.kind == .mixed || ((it[2] or { '' }) == 'issue') == (query.kind == .issues))
	}
	if query.kind != .mixed { return api.list_issues(query) }
	mut rows := api.list_issues(IssueQuery{query.label, query.state, .issues})!
	rows << api.list_issues(IssueQuery{query.label, query.state, .pulls})!
	return rows
}

fn tracker_item(row []string, marks map[string]Mark) !TrackerItem {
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
		mark: mark_for(marks, row[0])
	}
}

fn tracker_items(rows [][]string, marks map[string]Mark) ![]TrackerItem {
	mut items := []TrackerItem{cap: rows.len}
	for row in rows {
		items << tracker_item(row, marks)!
	}
	return items
}

fn (api Repository) tracker_states(kind IssueKind) []string {
	if api.provider == 'github' { return ['open', 'closed', 'all'] }
	return if kind == .pulls { ['opened', 'closed', 'merged', 'all'] } else { ['opened', 'closed', 'all'] }
}

fn (api Repository) tracker_state(input string, kind IssueKind) !string {
	state := match input {
		'' { 'all' }
		'open', 'opened' { if api.provider == 'gitlab' { 'opened' } else { 'open' } }
		else { input }
	}
	allowed := api.tracker_states(kind)
	if state !in allowed { return error('invalid tracker state: ${input}; choose ${allowed.join(", ")}') }
	return state
}

fn (api Repository) discussion_source(input string, kind IssueKind) !Source {
	mut target := input
	if kind != .mixed && input != '' && input.bytes().all(it.is_digit()) {
		path := match kind {
			.issues { if api.provider == 'gitlab' { '/-/issues/' } else { '/issues/' } }
			.pulls { if api.provider == 'gitlab' { '/-/merge_requests/' } else { '/pull/' } }
			else { '' }
		}
		target = api.url() + path + input
	}
	s := api.source(target)!
	if s.kind == 'commit' || (kind != .mixed && (s.kind == 'issues') != (kind == .issues)) {
		return error(match kind {
			.issues { 'expected an issue URL or number' }
			.pulls { 'expected a PR/MR URL or number' }
			else { 'expected an issue or PR/MR URL' }
		})
	}
	return s
}
