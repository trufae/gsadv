module main

import crypto.sha256
import json2
import os
import time

struct ReviewDraft {
	url string
	body string
	updated i64
	kind string
	original string
	advisory_label string
	edited bool
mut:
	id string
}

fn (api Repository) review_draft_dir() string {
	return cache_path('review-drafts-v1', [api.provider, api.host, api.repo.to_lower()]).all_before_last('.json')
}

fn review_draft_path(dir string, session EditSession) !string {
	if session.kind !in ['pr-review', 'issue-review', 'source-review', 'comment', 'new', 'review'] || session.repo == '' { return '' }
	api := repository_location(session.repo, session.provider, session.host)!
	if session.kind !in ['new', 'review'] && api.source(session.id)!.kind == 'commit' { return '' }
	draft_id := if session.draft_id == '' { os.real_path(dir) } else { session.draft_id }
	return os.join_path(api.review_draft_dir(), sha256.hexhash(draft_id) + '.json')
}

fn save_review_draft(path string, url string, body string) ! {
	store_review_draft(path, ReviewDraft{url: url, body: body})!
}

fn store_review_draft(path string, draft ReviewDraft) ! {
	if path == '' { return }
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	if os.is_file(path + '.receipt') { return error('This draft has already been submitted or discarded') }
	if draft.body.trim_space() == '' {
		remove_review_draft(path)!
		return
	}
	write_private_file(path, json2.encode(ReviewDraft{...draft, updated: time.now().unix_milli()}))!
}

fn remove_review_draft(path string) ! {
	if path != '' && os.exists(path) { os.rm(path)! }
}

fn (api Repository) review_drafts() ![]ReviewDraft {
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
		mut draft := json2.decode[ReviewDraft](content)!
		draft.id = name.trim_string_right('.json')
		drafts << draft
	}
	drafts.sort(a.updated > b.updated)
	return drafts
}

fn (api Repository) review_rows() ![][]string {
	return api.review_drafts()!.map([it.url, it.body, it.updated.str(), it.id, it.kind, it.original])
}

fn review_draft_text(entry []string) string {
	return '**Source:** ' + entry[0] + '\n\n' + entry[1]
}

fn (api Repository) draft_file(id string) !string {
	if !is_full_commit_sha(id) || id.len != 64 { return error('Invalid draft ID') }
	return os.join_path(api.review_draft_dir(), id + '.json')
}

fn read_draft_version(path string, updated i64) !ReviewDraft {
	draft := json2.decode[ReviewDraft](os.read_file(path)!)!
	if updated != draft.updated { return error('Draft changed. Open the latest version before editing or submitting.') }
	return draft
}

fn edit_review_draft(path string, draft ReviewDraft, body string) ! {
	if body.trim_space() == '' { return error('Draft is empty. Use Discard to remove it.') }
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	read_draft_version(path, draft.updated)!
	updated := time.now().unix_milli()
	write_private_file(path, json2.encode(ReviewDraft{...draft, body: body, edited: true, updated: if updated > draft.updated { updated } else { draft.updated + 1 }}))!
}

fn review_draft_view(entry []string) !(string, ViewFormat) {
	if (entry[4] or { '' }) == 'review' {
		diff := udiff('', entry[5], entry[1])!
		return if diff == '' { 'No changes in this proposal.' } else { diff }, .diff
	}
	return review_draft_text(entry), .markdown
}

fn discard_review_draft(path string, updated i64) ! {
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	read_draft_version(path, updated)!
	write_private_file(path + '.receipt', 'discarded')!
	remove_review_draft(path)!
}

fn (api Repository) submit_review_draft(path string, draft ReviewDraft, check_version bool) !string {
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }
	if receipt := os.read_file(path + '.receipt') {
		if receipt == 'discarded' { return error('Draft was discarded') }
		return if draft.kind == 'review' { 'unchanged' } else { receipt }
	}
	if check_version { read_draft_version(path, draft.updated)! }
	if draft.body.trim_space() == '' { return error('Draft is empty') }
	previous := os.getenv_opt('GSADV_ADVISORY_LABEL')
	if draft.advisory_label != '' { os.setenv('GSADV_ADVISORY_LABEL', draft.advisory_label, true) }
	defer {
		if draft.advisory_label != '' {
			if value := previous { os.setenv('GSADV_ADVISORY_LABEL', value, true) } else { os.unsetenv('GSADV_ADVISORY_LABEL') }
		}
	}
	result := match draft.kind {
		'review' { apply_review_proposal(api, draft.url, draft.original, draft.body)! }
		'new' { api.create_advisory(parse(draft.body)!)! }
		else { api.comment(api.discussion_source(draft.url, .mixed)!, draft.body)! }
	}
	write_private_file(path + '.receipt', result) or { eprintln('Could not save submission receipt for ${result}: ${err}') }
	remove_review_draft(path) or { eprintln('Could not clear the submitted draft: ${err}') }
	return result
}
