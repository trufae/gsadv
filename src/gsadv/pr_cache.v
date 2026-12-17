module gsadv

import json2
import os

pub enum PrDocumentKind {
	description
	comments
	diff
	agent
}

pub struct PrDocument {
pub:
	version string
	text string
	updated_at string
}

pub fn (item TrackerItem) revision() string {
	return [item.updated_at, item.comments.str(), item.state].join(':')
}

fn pr_document_path(url string, kind PrDocumentKind) string {
	if kind == .comments {
		// Older comment documents have no timestamps.
		return cache_path('pr-documents-v3', [url, kind.str()])
	}
	return cache_path('pr-documents-v1', [url, kind.str()])
}

pub fn cached_pr_document(url string, kind PrDocumentKind) ?PrDocument {
	return read_pr_document(pr_document_path(url, kind))
}

fn read_pr_document(path string) ?PrDocument {
	return json2.decode[PrDocument](os.read_file(path) or { return none }) or { return none }
}

fn invalidate_pr_comments(target Source) {
	if target.kind !in ['pull', 'merge_requests'] { return }
	path := pr_document_path(target.url, .comments)
	mut guard := acquire_local_guard(path + '.lock') or { return }
	defer { guard.release() }
	os.rm(path) or {}
}

fn (api Repository) fetch_pr_document(target Source, kind PrDocumentKind) !string {
	match kind {
		.description { return api.forge().source_description(target) }
		.comments {
			comments := api.forge().source_comments(target)!
			return if comments.trim_space() == '' { 'No discussion comments yet.' } else { comments.trim_left('\n') }
		}
		.diff {
			patch := api.pr_diff(target.ref)!
			return if patch.trim_space() == '' { 'No changes in this diff.' } else { patch }
		}
		.agent { return error('Agent documents are loaded from local runs') }
	}
}

pub fn (api Repository) pr_document(item TrackerItem, kind PrDocumentKind) !string {
	target := api.discussion_source(item.url, .pulls)!
	if target.ref.u64() != item.number { return error('PR/MR number does not match URL') }
	path := pr_document_path(item.url, kind)
	revision := item.revision()
	updated_at := item.updated_at
	// Serialize fetches for the same document, including across TUI processes.
	mut guard := acquire_local_guard(path + '.lock') or { return api.fetch_pr_document(target, kind) }
	defer { guard.release() }
	if cached := read_pr_document(path) {
		if cached.version == revision { return cached.text }
		// If another process already has a newer row, never replace its snapshot.
		if cached.updated_at > updated_at {
			return cached.text
		}
	}
	text := api.fetch_pr_document(target, kind)!
	write_private_file(path, json2.encode(PrDocument{revision, text, updated_at})) or {}
	return text
}
