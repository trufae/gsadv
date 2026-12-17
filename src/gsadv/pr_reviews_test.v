module gsadv

fn review_fixture(notes []PrReviewNote) PrReview {
	return PrReview{
		state: 'OPEN'
		author: 'contributor'
		head: 'head'
		committed_at: '2026-01-02T00:00:00Z'
		notes: notes
	}
}

fn test_review_keywords_distinguish_approval_and_follow_up() {
	note := PrReviewNote{author: 'maintainer', maintainer: true, at: '2026-01-03T00:00:00Z'}
	assert review_fixture([PrReviewNote{...note, body: 'LGTM 👍'}]).status() == .approved
	assert review_fixture([PrReviewNote{...note, body: 'LGTM, good change — not splitting it.'}]).status() == .approved
	assert review_fixture([PrReviewNote{...note, body: 'Looks good. Can you add one test?'}]).status() == .feedback
	assert review_fixture([PrReviewNote{...note, body: 'Please fix the CI tests, the PR LGTM'}]).status() == .feedback
	assert review_fixture([PrReviewNote{...note, body: '> LGTM\n```\nLooks good\n```\nThanks'}]).status() == .waiting
	assert review_fixture([PrReviewNote{...note, body: 'It does not look good and is not LGTM.'}]).status() == .waiting
	assert review_fixture([PrReviewNote{...note, author: 'contributor', body: 'LGTM'}]).status() == .waiting
}

fn test_review_requests_track_contributor_activity() {
	request := PrReviewNote{
		author: 'maintainer'
		at: '2026-01-03T00:00:00Z'
		origin: .review
		state: 'CHANGES_REQUESTED'
		commit: 'head'
	}
	assert review_fixture([request]).status() == .changes
	old := PrReviewNote{...request, commit: 'old', at: '2026-01-01T00:00:00Z'}
	assert review_fixture([old]).status() == .rereview
	reply := PrReviewNote{author: 'contributor', at: '2026-01-04T00:00:00Z', body: 'Pushed a fix'}
	assert review_fixture([request, reply]).status() == .rereview
	approval := PrReviewNote{...request, at: '2026-01-04T00:00:00Z', state: 'APPROVED'}
	assert review_fixture([request, approval]).status() == .approved
	assert review_fixture([request, PrReviewNote{...approval, author: 'another'}]).status() == .changes
	assert review_fixture([PrReviewNote{...approval, commit: 'old'}]).status() == .rereview
}

fn test_github_review_ignores_bots_and_resolved_threads() {
	comment := GitHubReviewNote{
		author: GitHubReviewActor{login: 'maintainer', kind: 'User'}
		association: 'MEMBER'
		body: 'Please rebase'
		created_at: '2026-01-03T00:00:00Z'
	}
	bot := GitHubReviewNote{...comment, author: GitHubReviewActor{login: 'dependabot', kind: 'Bot'}}
	details := GitHubReviewDetails{
		state: 'OPEN'
		comments: GitHubReviewNodes[GitHubReviewNote]{nodes: [bot, GitHubReviewNote{...comment, minimized: true}]}
		threads: GitHubReviewNodes[GitHubReviewThread]{nodes: [
			GitHubReviewThread{resolved: true, comments: GitHubReviewNodes[GitHubReviewNote]{nodes: [comment]}},
		]}
	}
	assert details.status() == .waiting
	assert GitHubReviewDetails{...details, draft: true}.status() == .draft
	assert GitHubReviewDetails{...details, state: 'MERGED'}.status() == .merged
}
