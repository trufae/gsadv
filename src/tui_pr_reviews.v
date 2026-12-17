module main

import gsadv { PrReviewStatus, Repository }
import json2
import os
import time

struct PrReviewStamp {
	revision string
	status PrReviewStatus
	checked i64
}

fn pr_review_path(url string) string {
	return gsadv.cache_path('pr-reviews-v1', [url])
}

fn cached_pr_review(url string) PrReviewStamp {
	content := os.read_file(pr_review_path(url)) or { return PrReviewStamp{} }
	return json2.decode[PrReviewStamp](content) or { PrReviewStamp{} }
}

struct PrReviewTarget {
	url string
	number u64
	revision string
}

struct PrReviewBatch {
	targets []PrReviewTarget
	stamps map[string]PrReviewStamp
	failed bool
}

struct TuiPrReviews {
	results chan PrReviewBatch = chan PrReviewBatch{cap: 1}
mut:
	stamps map[string]PrReviewStamp
	retries map[string]i64
	pending bool
	retry_after i64
}

fn load_pr_reviews(api Repository, targets []PrReviewTarget, results chan PrReviewBatch) {
	statuses := api.pr_review_statuses(targets.map(it.number)) or {
		results <- PrReviewBatch{targets: targets, failed: true}
		return
	}
	mut stamps := map[string]PrReviewStamp{}
	for target in targets {
		status := statuses[target.number] or { continue }
		stamp := PrReviewStamp{target.revision, status, time.now().unix()}
		gsadv.write_private_file(pr_review_path(target.url), json2.encode(stamp)) or {}
		stamps[target.url] = stamp
	}
	results <- PrReviewBatch{targets: targets, stamps: stamps}
}

fn (mut reviews TuiPrReviews) poll() bool {
	mut result := PrReviewBatch{}
	if reviews.results.try_pop(mut result) != .success { return false }
	reviews.pending = false
	retry := time.now().unix() + 60
	if result.failed {
		reviews.retry_after = retry
		return false
	}
	mut changed := false
	for target in result.targets {
		stamp := result.stamps[target.url] or { reviews.retries[target.url] = retry; continue }
		changed = changed || reviews.stamps[target.url].status != stamp.status
		reviews.stamps[target.url] = stamp
		reviews.retries.delete(target.url)
	}
	return changed
}

fn (mut reviews TuiPrReviews) request(api Repository, rows [][]string, visible []TuiListEntry, selected int) {
	if api.provider != 'github' || api.repo == '' { return }
	now := time.now().unix()
	mut targets := []PrReviewTarget{}
	for index in [selected, ...visible.map(it.index)] {
		if index < 0 { continue }
		entry := rows[index]
		if entry[2] != 'PR' { continue }
		url := entry[0]
		if url !in reviews.stamps { reviews.stamps[url] = cached_pr_review(url) }
		if reviews.pending || reviews.retry_after > now || reviews.retries[url] > now || targets.len >= 8 { continue }
		number := entry[1].u64()
		if number == 0 || targets.any(it.number == number) { continue }
		revision := tracker_entry(entry).revision()
		stamp := reviews.stamps[url]
		// Recheck open threads occasionally even if the tracker timestamp
		// stayed the same, for example when a thread was resolved.
		if stamp.revision == revision && (entry[3] != 'open' || now - stamp.checked < 300) { continue }
		targets << PrReviewTarget{url, number, revision}
	}
	if targets.len > 0 {
		reviews.pending = true
		spawn load_pr_reviews(api, targets, reviews.results)
	}
}

fn review_symbol(status PrReviewStatus) string {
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

fn review_hint(status PrReviewStatus) string {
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
