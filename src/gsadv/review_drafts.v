module gsadv

import crypto.sha256
import json2
import os
import time

pub struct ReviewDraft {
pub:
	url string
	body string
	updated i64
	kind string
	original string
	advisory_label string
	edited bool
	id string
}

fn (api Repository) review_draft_dir() string {
	return cache_path('review-drafts-v1', [api.provider, api.host, api.repo.to_lower()]).all_before_last('.json')
}

pub fn review_draft_path(dir string, session EditSession) !string {
	if session.kind !in ['pr-review', 'issue-review', 'source-review', 'comment', 'new', 'review'] || session.repo == '' { return '' }
	api := repository_location(session.repo, session.provider, session.host)!
	if session.kind !in ['new', 'review'] && api.source(session.id)!.kind == 'commit' { return '' }
	draft_id := if session.draft_id == '' { os.real_path(dir) } else { session.draft_id }
	return os.join_path(api.review_draft_dir(), sha256.hexhash(draft_id) + '.json')
}

pub fn save_review_draft(path string, url string, body string) ! {
	store_review_draft(path, ReviewDraft{url: url, body: body})!
}

// A session with no queued draft can still be recovered from its files.
pub fn session_review_draft(path string) !ReviewDraft {
	if path == '' || !os.exists(path) { return ReviewDraft{} }
	return json2.decode[ReviewDraft](os.read_file(path)!)
}

// Remember the exact file and queue version last shown together. Either can
// be edited separately, so a timestamp comparison cannot identify the writer.
struct CommentSnapshot {
	updated i64
	digest string
}

pub fn (draft ReviewDraft) record_comment_file(file string, body string) ! {
	if draft.updated == 0 { return }
	write_private_file(file + '.sync', json2.encode(CommentSnapshot{draft.updated, sha256.hexhash(body)}))!
}

pub fn (draft ReviewDraft) comment_body(file string, body string) !string {
	if !draft.edited || draft.body == body { return body }
	if os.exists(file + '.sync') {
		last := json2.decode[CommentSnapshot](os.read_file(file + '.sync')!)!
		if last.updated == draft.updated { return body }
		if last.digest == sha256.hexhash(body) { return draft.body }
	} else {
		// Older sessions have no common version. Preserve their file before
		// restoring the edit from Unstaged.
		backup := file + '.previous'
		if !os.exists(backup) { write_private_file(backup, body)! }
		if os.read_file(backup)! == body { return draft.body }
	}
	return error('Both ${file} and Unstaged changed. Move the file aside and resume to compare the two edits.')
}

// A resume or editor may replace or cancel only the version it opened.
pub fn save_comment_draft(path string, url string, body string, previous ReviewDraft) !ReviewDraft {
	if path == '' { return ReviewDraft{} }
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	if os.is_file(path + '.receipt') { return error('This draft has already been submitted or discarded') }
	current := session_review_draft(path)!
	if previous.updated != current.updated { return error('Draft changed. Open the latest version before editing or submitting.') }
	if current.body == body && current.url == url { return current }
	return write_review_draft(path, ReviewDraft{url: url, body: body, updated: current.updated})
}

pub fn store_review_draft(path string, draft ReviewDraft) ! {
	if path == '' { return }
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	if os.is_file(path + '.receipt') { return error('This draft has already been submitted or discarded') }
	write_review_draft(path, draft)!
}

fn write_review_draft(path string, draft ReviewDraft) !ReviewDraft {
	if draft.body.trim_space() == '' {
		remove_review_draft(path)!
		return ReviewDraft{}
	}
	now := time.now().unix_milli()
	saved := ReviewDraft{...draft, updated: if now > draft.updated { now } else { draft.updated + 1 }}
	write_private_file(path, json2.encode(saved))!
	return saved
}

pub fn remove_review_draft(path string) ! {
	if path != '' && os.exists(path) { os.rm(path)! }
}

pub fn (api Repository) review_drafts() ![]ReviewDraft {
	dir := api.review_draft_dir()
	if !os.is_dir(dir) { return []ReviewDraft{} }
	mut drafts := []ReviewDraft{}
	for name in os.ls(dir)! {
		if !name.ends_with('.json') { continue }
		path := os.join_path(dir, name)
		content := os.read_file(path) or {
			if !os.exists(path) { continue }
			return err
		}
		draft := json2.decode[ReviewDraft](content)!
		drafts << ReviewDraft{...draft, id: name.trim_string_right('.json')}
	}
	drafts.sort(a.updated > b.updated)
	return drafts
}

fn (api Repository) draft_file(id string) !string {
	if !is_full_commit_sha(id) || id.len != 64 { return error('Invalid draft ID') }
	return os.join_path(api.review_draft_dir(), id + '.json')
}

// review_draft rejects stale selections before opening a preview or editor.
pub fn (api Repository) review_draft(id string, updated i64) !ReviewDraft {
	draft := read_draft_version(api.draft_file(id)!, updated)!
	return ReviewDraft{...draft, id: id}
}

fn read_draft_version(path string, updated i64) !ReviewDraft {
	draft := json2.decode[ReviewDraft](os.read_file(path)!)!
	if updated != draft.updated { return error('Draft changed. Open the latest version before editing or submitting.') }
	return draft
}

pub fn edited_review_draft(path string) ?ReviewDraft {
	draft := session_review_draft(path) or { return none }
	if draft.edited { return draft }
	return none
}

pub fn (api Repository) edit_draft(id string, updated i64, body string) ! {
	path := api.draft_file(id)!
	if body.trim_space() == '' { return error('Draft is empty. Use Discard to remove it.') }
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	draft := read_draft_version(path, updated)!
	write_review_draft(path, ReviewDraft{...draft, body: body, edited: true})!
}

pub fn (api Repository) discard_draft(id string, updated i64) ! {
	path := api.draft_file(id)!
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	read_draft_version(path, updated)!
	write_private_file(path + '.receipt', 'discarded')!
	remove_review_draft(path)!
}

pub struct DraftSubmission {
pub:
	result string
	warnings []string
}

// submit_draft uses the saved body and checks the version again under the
// submission lock. The caller is responsible for obtaining confirmation.
pub fn (api Repository) submit_draft(id string, updated i64) !DraftSubmission {
	path := api.draft_file(id)!
	draft := read_draft_version(path, updated)!
	return api.submit_review_draft(path, draft, true)
}

// A remote write may have succeeded even if local cleanup fails. Return
// warnings with the result so callers can avoid resubmitting the draft.
pub fn (api Repository) submit_review_draft(path string, draft ReviewDraft, check_version bool) !DraftSubmission {
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	if receipt := os.read_file(path + '.receipt') {
		if receipt == 'discarded' { return error('Draft was discarded') }
		return DraftSubmission{result: if draft.kind == 'review' { 'unchanged' } else { receipt }}
	}
	if check_version { read_draft_version(path, draft.updated)! }
	if draft.body.trim_space() == '' { return error('Draft is empty') }
	result := match draft.kind {
		'review' { api.apply_review_proposal(draft.url, draft.original, draft.body)! }
		'new' { api.create_saved_advisory(parse_advisory(draft.body)!, draft.advisory_label)! }
		else {
			comment_target := api.discussion_source(draft.url, .mixed)!
			api.comment(comment_target, draft.body)!
		}
	}
	mut warnings := []string{}
	write_private_file(path + '.receipt', result) or { warnings << 'Could not save submission receipt for ${result}: ${err}' }
	remove_review_draft(path) or { warnings << 'Could not clear the submitted draft: ${err}' }
	return DraftSubmission{result, warnings}
}

pub fn (api Repository) apply_review_proposal(id string, original_text string, proposal_text string) !string {
	api.check_advisory_id(id)!
	lock_id := if api.provider == 'gitlab' { gitlab_iid(id)!.u64().str() } else { id }
	mut advisory_guard := acquire_local_guard(api.state_path('advisory-write-v1', lock_id) + '.lock')!
	defer { advisory_guard.release() }
	original := parse_advisory(original_text)!
	proposal := parse_advisory(proposal_text)!
	current := api.advisory(id)!
	if advisory_changes(current, proposal).len == 0 { return 'unchanged' }
	if advisory_changes(original, current).len > 0 { return error('advisory changed since review; rerun the review for ${id}') }
	api.update_advisory(id, proposal)!
	return 'saved'
}
