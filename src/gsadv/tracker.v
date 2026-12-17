module gsadv

pub struct TrackerItem {
pub:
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

// GitHub returns both kinds from one endpoint. GitLab paginates them separately.
fn (api Repository) tracker_queries(query IssueQuery) ![]IssueQuery {
	state := api.tracker_state(query.state, query.kind)!
	if api.provider == 'gitlab' && query.kind == .mixed {
		return [IssueQuery{query.label, state, .issues}, IssueQuery{query.label, state, .pulls}]
	}
	return [IssueQuery{...query, state: state}]
}

fn (item TrackerItem) matches(kind IssueKind) bool {
	return kind == .mixed || (item.kind == 'issue') == (kind == .issues)
}

// tracker returns a complete snapshot including repository-local marks.
pub fn (api Repository) tracker(query IssueQuery) ![]TrackerItem {
	queries := api.tracker_queries(query)!
	marks := api.marks()!
	mut items := []TrackerItem{}
	for part in queries {
		for item in api.forge().list_issues(part)! {
			if item.matches(part.kind) {
				items << TrackerItem{...item, mark: mark_for(marks, item.url)}
			}
		}
	}
	return items
}

// tracker_page is for incremental loading. Marks can be refreshed separately
// with marks(). Continue while more is true, even if a filtered page is empty.
pub fn (api Repository) tracker_page(query IssueQuery, page int) !([]TrackerItem, bool) {
	if page < 1 { return error('tracker page numbers start at 1') }
	mut items := []TrackerItem{}
	mut more := false
	for part in api.tracker_queries(query)! {
		batch, next := api.forge().issue_page(part, page)!
		items << batch.filter(it.matches(part.kind))
		more = more || next
	}
	return items, more
}

pub fn (api Repository) tracker_states(kind IssueKind) []string {
	if api.provider == 'github' { return ['open', 'closed', 'all'] }
	return if kind == .pulls { ['opened', 'closed', 'merged', 'all'] } else { ['opened', 'closed', 'all'] }
}

pub fn (api Repository) tracker_state(input string, kind IssueKind) !string {
	state := match input {
		'' { 'all' }
		'open', 'opened' { if api.provider == 'gitlab' { 'opened' } else { 'open' } }
		else { input }
	}
	allowed := api.tracker_states(kind)
	if state !in allowed { return error('invalid tracker state: ${input}; choose ${allowed.join(", ")}') }
	return state
}

pub fn (api Repository) discussion_source(input string, kind IssueKind) !Source {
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
