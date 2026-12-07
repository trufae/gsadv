module main

enum PrReviewStatus {
	unknown
	waiting
	rereview
	approved
	feedback
	changes
	draft
	merged
	closed
}

fn (status PrReviewStatus) symbol() string {
	return match status {
		.waiting { status_icon('👀', '[review]') }
		.approved { status_icon('✅', '[ok]') }
		.feedback { status_icon('💬', '[reply]') }
		.changes { status_icon('🛠', '[changes]') }
		.rereview { status_icon('🔁', '[recheck]') }
		.draft { status_icon('📝', '[draft]') }
		.merged { status_icon('🔀', '[merged]') }
		.closed { status_icon('🔒', '[closed]') }
		.unknown { '' }
	}
}

fn (status PrReviewStatus) hint() string {
	return match status {
		.waiting { 'Awaiting review' }
		.approved { 'Positive review on current revision' }
		.feedback { 'Contributor feedback requested' }
		.changes { 'Reviewer requested changes' }
		.rereview { 'Ready for another look after contributor activity' }
		.draft { 'Draft pull request' }
		.merged { 'Merged pull request' }
		.closed { 'Closed pull request' }
		.unknown { '' }
	}
}

enum PrReviewOrigin {
	discussion
	review
	inline
}

struct PrReviewNote {
	author string
	at string
	body string
	origin PrReviewOrigin
	state string
	commit string
	maintainer bool
	replied bool
}

struct PrReview {
	state string
	draft bool
	author string
	head string
	committed_at string
	notes []PrReviewNote
}

// Match full words in prose. Quoted replies and fenced code are often copies of
// an earlier review or of example output.
fn pr_review_prose(body string) string {
	mut fence := ''
	mut words := []u8{}
	for line in body.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed.starts_with('>') { continue }
		if trimmed.starts_with('```') || trimmed.starts_with('~~~') {
			marker := trimmed[..3]
			if fence == marker { fence = '' } else if fence == '' { fence = marker }
			continue
		}
		if fence != '' { continue }
		for ch in trimmed.to_lower().bytes() {
			if ch.is_alnum() {
				words << ch
			} else if words.len > 0 && words.last() != ` ` {
				words << ` `
			}
		}
		if words.len > 0 && words.last() != ` ` { words << ` ` }
	}
	return ' ' + words.bytestr().trim_space() + ' '
}

fn pr_review_note_status(note PrReviewNote, trusted bool) PrReviewStatus {
	if note.state in ['DISMISSED', 'PENDING'] { return .unknown }
	if note.state == 'CHANGES_REQUESTED' { return .changes }
	body := pr_review_prose(note.body)
	asks := ['please add', 'please fix', 'please rebase', 'please update', 'please remove',
		'please address', 'please test', 'please check', 'please use', 'can you', 'could you',
		'would you', 'can we', 'could we', 'fix conflicts', 'one blocker', 'still a blocker',
		'needs to', 'needs tests', 'try again', 'do not merge', 'don t merge'].any(body.contains(' ' + it + ' '))
	positive := ['lgtm', 'looks good', 'looks great', 'good to go'].any(body.contains(' ' + it + ' '))
	caveat := ['but', 'though', 'otherwise', 'once', 'pending', 'if you'].any(body.contains(' ' + it + ' '))
	if trusted && (asks || (positive && caveat)) { return .feedback }
	if note.state == 'APPROVED' { return .approved }
	negated := ['not lgtm', 'not quite lgtm', 'not yet lgtm', 'no lgtm', 'never lgtm',
		'not look good', 'doesn t look good', 'no longer looks good', 'not good to go',
		'not sure this looks good'].any(body.contains(' ' + it + ' '))
	if trusted && note.origin != .inline && positive && !negated && !note.body.contains('?') { return .approved }
	ack := ['  ', ' thanks ', ' thank you ', ' done ', ' ping ']
	if note.origin != .discussion && body !in ack && !positive { return .feedback }
	return .unknown
}

fn (review PrReview) status() PrReviewStatus {
	if review.state == 'MERGED' { return .merged }
	if review.state == 'CLOSED' { return .closed }
	if review.draft { return .draft }
	mut reviewers := map[string]bool{}
	mut reply := ''
	for note in review.notes {
		if note.author == review.author && note.origin == .discussion && note.at > reply {
			reply = note.at
		}
		if note.origin != .discussion && note.state !in ['DISMISSED', 'PENDING'] {
			reviewers[note.author] = true
		}
	}
	mut latest := map[string]PrReviewNote{}
	mut inline := []PrReviewNote{}
	for note in review.notes {
		if note.author == '' || note.author == review.author || note.at == '' { continue }
		if note.origin == .inline {
			inline << note
		} else if pr_review_note_status(note, note.maintainer || reviewers[note.author]) != .unknown
			&& note.at >= latest[note.author].at {
			latest[note.author] = note
		}
	}
	mut result := PrReviewStatus.waiting
	for note in [...latest.values(), ...inline] {
		signal := pr_review_note_status(note, note.maintainer || reviewers[note.author])
		if signal == .unknown { continue }
		on_head := note.commit != '' && note.commit == review.head
		old := !on_head && (note.at <= review.committed_at
			|| (signal == .approved && note.commit != '' && review.head != ''))
		answered := signal in [.feedback, .changes] && (note.replied || (note.origin != .inline && reply > note.at))
		effective := if old || answered { PrReviewStatus.rereview } else { signal }
		if int(effective) > int(result) { result = effective }
	}
	return result
}
