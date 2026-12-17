module gsadv

import json2
import os

pub fn (api Repository) issue_cache_path(query IssueQuery) string {
	return cache_path('issues-v1', [api.provider, api.host, api.repo, query.label, query.state, query.kind.str()])
}

// Last viewed issue/PR/MR conversation, used to badge rows updated since.
pub struct Seen {
pub:
	url string
	updated string
	comments int
}

fn (api Repository) seen_path() string {
	return cache_path('seen-v1', [api.provider, api.host, api.repo])
}

pub fn (api Repository) seen() map[string]Seen {
	mut seen := map[string]Seen{}
	content := os.read_file(api.seen_path()) or { return seen }
	for item in json2.decode[[]Seen](content) or { []Seen{} } {
		seen[item.url] = item
	}
	return seen
}

pub fn (api Repository) mark_seen(item TrackerItem) ! {
	if item.updated_at == '' { return }
	mut seen := api.seen()
	seen[item.url] = Seen{item.url, item.updated_at, item.comments}
	write_private_file(api.seen_path(), json2.encode(seen.values()))!
}

// 0: nothing new or never viewed; -1: updated without new comments; n: new comments.
pub fn unread(item TrackerItem, seen map[string]Seen) int {
	if item.updated_at == '' { return 0 }
	last := seen[item.url] or { return 0 }
	if item.updated_at <= last.updated { return 0 }
	added := item.comments - last.comments
	return if added > 0 { added } else { -1 }
}
