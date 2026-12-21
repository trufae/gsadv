module main

import gsadv { EditSession, ReviewDraft }
import json2
import os
import os.filelock

const batch_review_scope = $embed_file('prompts/batch_review.txt').to_string().trim_right('\n')

fn review_prompt(prompt string, batch bool) string {
	return if batch { batch_review_scope + '\n\n' + prompt } else { prompt }
}

struct BatchReview {
	id string
	kind string
	session string
	file string
	diff string
	notes string
	changed_fields []string
}

fn cli_review(dir string, run_ai bool, as_json bool) ! {
	path := os.real_path(dir)
	result := prepare_batch_review(path, run_ai) or {
		return error('${err}\nResume without AI: gsadv resume --batch ${os.quoted_path(path)}')
	}
	if as_json { return cli_json(result) }
	if result.kind == 'review' {
		println('Proposed advisory: ${result.file}')
		println('Review diff: ${result.diff}')
		println(if result.changed_fields.len == 0 { 'No advisory fields changed.' } else {
			'Changed fields: ${result.changed_fields.join(", ")}'
		})
	} else {
		println('Review draft: ${result.file}')
	}
}

fn prepare_batch_review(dir string, run_ai bool) !BatchReview {
	metadata := os.join_path(dir, 'session.json')
	session := json2.decode[EditSession](os.read_file(metadata)!)!
	if session.kind !in ['review', 'pr-review', 'issue-review'] || session.id == '' || session.repo == '' {
		return error('batch resume requires an advisory, PR/MR, or issue review session')
	}
	mut guard := filelock.new_file(metadata)
	guard.acquire()!
	defer { guard.release() }
	eprintln('Recovery files: ${dir}')
	if run_ai { enter_agent_checkout(session)! }
	previous := os.signal_opt(.int, interrupt_edit)!
	defer { os.signal_opt(.int, previous) or {} }
	return finish_batch_review(dir, session, run_ai)
}

fn finish_batch_review(dir string, session EditSession, run_ai bool) !BatchReview {
	if session.kind == 'review' {
		original := os.read_file(os.join_path(dir, 'original.md'))!
		prepare_advisory_edit(dir, session, original, run_ai, '')!
		proposed := os.join_path(dir, 'proposed.md')
		body := os.read_file(proposed)!
		changes := gsadv.advisory_changes(gsadv.parse_advisory(original)!, gsadv.parse_advisory(body)!)
		path := gsadv.review_draft_path(dir, session)!
		if changes.len > 0 && !os.is_file(path + '.receipt') && gsadv.edited_review_draft(path) == none {
			gsadv.store_review_draft(path, ReviewDraft{
				url: session.id, body: body, kind: 'review', original: original, advisory_label: session.advisory_label
			})!
		}
		return BatchReview{
			id: session.id
			kind: session.kind
			session: dir
			file: proposed
			diff: os.join_path(dir, 'review.diff')
			notes: os.read_file(os.join_path(dir, 'notes.txt'))!
			changed_fields: changes
		}
	}
	if os.exists(os.join_path(dir, 'posted.txt')) { return error('this review comment was already posted') }
	file := prepare_comment(dir, session, run_ai, '')!
	if os.read_file(file)!.trim_space() == '' { return ai_error(dir, 'empty review draft') }
	return BatchReview{id: session.id, kind: session.kind, session: dir, file: file}
}

fn cli_apply_review(dir string, as_json bool) ! {
	metadata := os.join_path(dir, 'session.json')
	mut guard := filelock.new_file(metadata)
	guard.acquire()!
	defer { guard.release() }
	session := json2.decode[EditSession](os.read_file(metadata)!)!
	if session.kind != 'review' || session.id == '' || session.repo == '' {
		return error('apply-review requires an advisory review session')
	}
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	path := gsadv.review_draft_path(dir, session)!
	original := os.read_file(os.join_path(dir, 'original.md'))!
	proposal := os.read_file(os.join_path(dir, 'proposed.md'))!
	pending := gsadv.edited_review_draft(path)
	draft := pending or { ReviewDraft{
		url: session.id, body: proposal, original: original, kind: 'review', advisory_label: session.advisory_label
	} }
	result := submission_result(api.submit_review_draft(path, draft, pending != none)!)
	if as_json { return cli_json({'id': session.id, 'result': result}) }
	println(if result == 'saved' { 'Saved changes to ${session.id}.' } else { '${session.id} already matches the proposal.' })
}

fn cli_post_review(dir string, as_json bool) ! {
	mut guard := filelock.new_file(os.join_path(dir, 'session.json'))
	guard.acquire()!
	defer { guard.release() }
	url := post_review_comment(dir, gsadv.read_edit_session(dir)!)!
	if as_json { return cli_json({'url': url}) }
	println('Comment posted: ${url}')
}

fn post_review_comment(dir string, session EditSession) !string {
	if session.kind !in ['pr-review', 'issue-review', 'source-review'] {
		return error('post-review requires a saved issue or PR/MR review')
	}
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	target := api.discussion_source(session.id, .mixed)!
	draft := gsadv.review_draft_path(dir, session)!
	receipt := os.join_path(dir, 'posted.txt')
	if os.exists(receipt) {
		gsadv.remove_review_draft(draft)!
		return os.read_file(receipt)
	}
	pending := gsadv.session_review_draft(draft)!
	file := os.join_path(dir, 'edit.md')
	text := if pending.updated != 0 && !os.exists(file) { pending.body } else { os.read_file(file)! }
	body := pending.comment_body(file, text)!.trim_space()
	if body == '' { return error('review draft is empty') }
	return post_saved_comment(api, target, dir, draft, body, pending)
}
