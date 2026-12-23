module gsadv

// Forge is the private transport contract. Repository owns validation and
// cross-provider behavior, including the distinction between state and visibility.
interface Forge {
	list_advisories(state string, keyword string) ![]AdvisorySummary
	releases() !map[string]string
	advisory(id string) !string
	status(id string) !string
	list_issues(query IssueQuery) ![]TrackerItem
	issue_page(query IssueQuery, page int) !([]TrackerItem, bool)
	source_text(s Source, with_patch bool) !string
	source_description(s Source) !string
	source_comments(s Source) !string
	source_field(s Source, field SourceField) !string
	update_source_field(s Source, field SourceField, value string) !
	pr_diff(ref string) !string
	pr_head_ref(number string) string
	pr_chat_details(s Source) !PrChatDetails
	create_fix_pr(base string, head string, title string, body string) !string
	comment(s Source, body string) !string
	close_tracker(s Source) !
	merge_target(s Source) !PrMergeTarget
	merge_pr(s Source, method MergeMethod, head string) !
	create_advisory(a Advisory) !string
	write_advisory(id string, a Advisory) !
	set_state(id string, state string) !
	request_cve(id string) !string
	credits(id string) ![]Credit
	update_credits(id string, credits []Credit) !
}

fn (api Repository) forge() Forge {
	if api.provider == 'gitlab' { return GitLab{api} }
	return GitHub{api}
}

pub fn (api Repository) states() []string {
	return if api.provider == 'gitlab' { ['all', 'opened', 'closed'] } else { states }
}

pub fn (api Repository) cli() string {
	return if api.provider == 'gitlab' { 'glab' } else { 'gh' }
}

// Commands an agent can run to read pull/merge request n; -R pins them to this repository.
pub fn (api Repository) pr_commands(n string) string {
	repo := if api.host in ['github.com', 'gitlab.com'] { api.repo } else { '${api.host}/${api.repo}' }
	cmd := if api.provider == 'gitlab' { 'glab mr' } else { 'gh pr' }
	return '${cmd} view ${n} -R ${repo} --comments\n${cmd} diff ${n} -R ${repo}'
}

pub fn (api Repository) pr_review_statuses(numbers []u64) !map[u64]PrReviewStatus {
	if api.provider != 'github' || numbers.len == 0 { return map[u64]PrReviewStatus{} }
	return GitHub{api}.review_statuses(numbers)
}

pub fn (api Repository) is_advisory(input string) bool {
	return if api.provider == 'gitlab' { input.starts_with('GL-') } else { input.to_upper().starts_with('GHSA-') }
}

pub fn (api Repository) check_advisory_id(id string) ! {
	if api.provider == 'gitlab' {
		gitlab_iid(id)!
	} else if !api.is_advisory(id) || id.len == 5 || !id.bytes().all(it.is_alnum() || it == `-`) {
		return error('expected a GitHub advisory ID such as GHSA-xxxx-yyyy-zzzz')
	}
}

pub enum AdvisoryAction {
	draft
	publish
	close
	reopen
}

pub fn (action AdvisoryAction) state(api Repository) !string {
	if api.provider == 'gitlab' && action in [.draft, .publish] {
		return error('GitLab disclosure issues support close and reopen. Manage confidentiality on GitLab.')
	}
	return match action {
		.draft { 'draft' }
		.publish { 'published' }
		.close { 'closed' }
		.reopen { if api.provider == 'gitlab' { 'opened' } else { 'draft' } }
	}
}

pub fn (api Repository) advisory_action(action AdvisoryAction, id string) !string {
	api.check_advisory_id(id)!
	state := action.state(api)!
	api.forge().set_state(id, state)!
	return state
}

// suggested_actions returns lifecycle transitions for the current state.
// Requesting a CVE is independent of the lifecycle.
pub fn (api Repository) suggested_actions(state string) []AdvisoryAction {
	if api.provider == 'gitlab' {
		return match state {
			'opened' { [AdvisoryAction.close] }
			'closed' { [AdvisoryAction.reopen] }
			else { []AdvisoryAction{} }
		}
	}
	return match state {
		'triage' { [AdvisoryAction.draft, .close] }
		'draft' { [AdvisoryAction.publish, .close] }
		'closed' { [AdvisoryAction.reopen] }
		else { []AdvisoryAction{} }
	}
}

pub fn (api Repository) suggests_cve(state string, cve string) bool {
	return api.provider == 'gitlab' || (state in ['draft', 'published'] && cve == '-')
}

// advisory returns the fields a frontend can edit.
pub fn (api Repository) advisory(id string) !Advisory {
	return parse_advisory(api.advisory_document(id)!)
}

// advisory_document preserves provider metadata comments for editing and review.
pub fn (api Repository) advisory_document(id string) !string {
	api.check_advisory_id(id)!
	return api.forge().advisory(id)
}

pub fn (api Repository) status(id string) !string {
	api.check_advisory_id(id)!
	return api.forge().status(id)
}

pub fn (api Repository) request_cve(id string) !string {
	api.check_advisory_id(id)!
	return api.forge().request_cve(id)
}

pub fn (api Repository) credits(id string) ![]Credit {
	api.check_advisory_id(id)!
	return api.forge().credits(id)
}

pub fn (api Repository) update_credits(id string, credits []Credit) ! {
	api.check_advisory_id(id)!
	api.forge().update_credits(id, credits)!
}

pub fn (api Repository) create_advisory(a Advisory) !string {
	return api.forge().create_advisory(a)
}

pub fn (api Repository) update_advisory(id string, a Advisory) ! {
	api.check_advisory_id(id)!
	api.forge().write_advisory(id, a)!
	text := api.advisory_document(id) or { return error('Update accepted, but reloading ${id} failed: ${err}') }
	saved := parse_advisory(text) or { return error('Update accepted, but the reloaded advisory is invalid: ${err}') }
	fields := advisory_changes(a, saved)
	if fields.len > 0 { return error('Update accepted, but the reloaded advisory differs in: ${fields.join(', ')}') }
}

fn (api Repository) create_saved_advisory(a Advisory, label string) !string {
	if api.provider == 'gitlab' && label != '' {
		return GitLab{api}.create_disclosure(a, label)
	}
	return api.create_advisory(a)
}

pub fn (api Repository) source_text(s Source, with_patch bool) !string {
	api.check_source(s, false)!
	return api.forge().source_text(s, with_patch)
}

pub fn (api Repository) source_comments(s Source) !string {
	api.check_source(s, true)!
	return api.forge().source_comments(s)
}

pub fn (api Repository) source_field(s Source, field SourceField) !string {
	api.check_source(s, true)!
	return api.forge().source_field(s, field)
}

pub fn (api Repository) update_source_field(s Source, field SourceField, value string) ! {
	api.check_source(s, true)!
	api.forge().update_source_field(s, field, value)!
}

pub fn (api Repository) comment(s Source, body string) !string {
	api.check_source(s, true)!
	if body.trim_space() == '' { return error('comment text is empty') }
	url := api.forge().comment(s, body)!
	invalidate_pr_comments(s)
	return url
}

// Post first so a failed comment never silently closes the discussion.
pub fn (api Repository) close_tracker(s Source, body string) ! {
	api.check_source(s, true)!
	if api.provider == 'github' { GitHub{api}.check_close_target(s)! }
	text := body.trim_space()
	if text != '' { api.comment(s, text)! }
	api.forge().close_tracker(s) or {
		if text != '' { return error('Comment posted, but closing failed. Retry without the comment. ${err}') }
		return err
	}
}

pub enum MergeMethod {
	squash
	rebase
}

pub struct PrMergeTarget {
pub:
	head string // commit to merge
	base string // destination branch
}

// GitLab chooses rebase or merge commits per project, so only squash can be requested.
pub fn (api Repository) merge_methods() []MergeMethod {
	return if api.provider == 'gitlab' { [MergeMethod.squash] } else { [MergeMethod.squash, .rebase] }
}

fn (api Repository) check_merge_source(s Source) ! {
	api.check_source(s, true)!
	if s.kind !in ['pull', 'merge_requests'] { return error('expected a PR/MR to merge: ${s.url}') }
}

pub fn (api Repository) merge_target(s Source) !PrMergeTarget {
	api.check_merge_source(s)!
	target := api.forge().merge_target(s)!
	if target.head == '' || target.base == '' { return error('Could not read the head commit and base branch of ${s.url}') }
	return target
}

// Merge on the provider only while the request still points at the confirmed head.
pub fn (api Repository) merge_pr(s Source, method MergeMethod, head string) ! {
	api.check_merge_source(s)!
	if method !in api.merge_methods() { return error('GitLab sets the rebase merge method in the project settings') }
	if head == '' { return error('the head commit to merge is empty') }
	api.forge().merge_pr(s, method, head)!
}

pub fn (api Repository) pr_diff(ref string) !string {
	return api.forge().pr_diff(ref)
}

pub fn (api Repository) pr_head_ref(number string) string {
	return api.forge().pr_head_ref(number)
}

pub fn (api Repository) pr_chat_conversation(s Source) !string {
	api.check_source(s, true)!
	if api.provider == 'github' { return GitHub{api}.pr_conversation(s.ref, true) }
	return api.source_comments(s)
}

pub fn (api Repository) pr_chat_details(s Source) !PrChatDetails {
	api.check_source(s, true)!
	return api.forge().pr_chat_details(s)
}

pub fn (api Repository) create_fix_pr(base string, head string, title string, body string) !string {
	return api.forge().create_fix_pr(base, head, title, body)
}
