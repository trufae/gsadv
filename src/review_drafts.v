module main

import crypto.sha256
import json2
import os
import time

struct ReviewDraft {
	url string
	body string
	updated i64
}

fn (api Repository) review_draft_dir() string {
	return cache_path('review-drafts-v1', [api.provider, api.host, api.repo.to_lower()]).all_before_last('.json')
}

fn review_draft_path(dir string, session EditSession) !string {
	if session.kind !in ['pr-review', 'issue-review', 'source-review'] { return '' }
	api := repository_location(session.repo, session.provider, session.host)!
	item := api.source(session.id)!
	if item.kind == 'commit' { return '' }
	draft_id := if session.draft_id == '' { os.real_path(dir) } else { session.draft_id }
	return os.join_path(api.review_draft_dir(), sha256.hexhash(draft_id) + '.json')
}

fn save_review_draft(path string, url string, body string) ! {
	if path == '' { return }
	if body.trim_space() == '' {
		remove_review_draft(path)!
		return
	}
	write_private_file(path, json2.encode(ReviewDraft{url, body, time.now().unix_milli()}))!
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
		draft := json2.decode[ReviewDraft](content)!
		drafts << draft
	}
	drafts.sort(a.updated > b.updated)
	return drafts
}

fn (api Repository) review_rows() ![][]string {
	return api.review_drafts()!.map([it.url, it.body, it.updated.str()])
}

fn review_draft_text(entry []string) string {
	return '**Source:** ' + entry[0] + '\n\n' + entry[1]
}
