module main

import gsadv { DraftSubmission, Repository }
fn review_rows(api Repository) ![][]string {
	return api.review_drafts()!.map([it.url, it.body, it.updated.str(), it.id, it.kind, it.original])
}

fn review_draft_text(entry []string) string {
	return '**Source:** ' + entry[0] + '\n\n' + entry[1]
}

fn review_draft_view(entry []string) !(string, ViewFormat) {
	if (entry[4] or { '' }) == 'review' {
		diff := gsadv.review_diff('', entry[5], entry[1])!
		return if diff == '' { 'No changes in this proposal.' } else { diff }, .diff
	}
	return review_draft_text(entry), .markdown
}

fn submission_result(submission DraftSubmission) string {
	for warning in submission.warnings { eprintln(warning) }
	return submission.result
}
