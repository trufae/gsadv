module main

import json2
import os
import crypto.sha256

struct TrackerVersion {
	updated_at string
	state string
	title string
	comments int
}

struct TrackerCheckpoint {
	version int
	items map[string]TrackerVersion
}

struct TrackerEvent {
	event string
	item TrackerItem
}

fn (api Repository) tracker_checkpoint(query IssueQuery, name string) string {
	scope := sha256.hexhash(json2.encode([query.label, query.kind.str(), name]))
	return api.state_path('tracker-v1', scope) + '.json'
}

fn (api Repository) watch_tracker(query IssueQuery, name string, include_existing bool, new_only bool, as_json bool) ! {
	path := api.tracker_checkpoint(query, name)
	mut guard := acquire_local_guard(path + '.lock')!
	defer { guard.release() }

	initialized := os.exists(path)
	checkpoint := if initialized {
		json2.decode[TrackerCheckpoint](os.read_file(path)!)!
	} else {
		TrackerCheckpoint{}
	}
	if initialized && checkpoint.version != 1 {
		return error('unsupported tracker checkpoint: ${path}')
	}
	items := tracker_items(api.tracker_rows(query)!, api.marks()!)!
	mut current := checkpoint.items.clone()
	mut events := []TrackerEvent{}
	mut seen := map[string]bool{}
	for item in items {
		url_key := item.url.to_lower()
		if url_key in seen { continue }
		seen[url_key] = true
		snapshot := TrackerVersion{item.updated_at, item.state, item.title, item.comments}
		if previous := current[url_key] {
			if initialized && !new_only && snapshot != previous {
				events << TrackerEvent{'updated', item}
			}
		} else if initialized || include_existing {
			events << TrackerEvent{'new', item}
		}
		current[url_key] = snapshot
	}
	if as_json {
		write_cli_output(json2.encode(events) + '\n')!
	} else if events.len > 0 {
		write_cli_output(events.map('${it.event}\t${it.item.kind}\t${it.item.url}\t${it.item.title.replace_each(["\t", " ", "\r", " ", "\n", " "])}').join('\n') + '\n')!
	}
	if !initialized || current != checkpoint.items {
		write_private_file(path, json2.encode(TrackerCheckpoint{1, current}))!
	}
}
