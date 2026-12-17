module gsadv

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

pub struct TrackerEvent {
pub:
	event string
	item TrackerItem
}

fn (api Repository) tracker_checkpoint(query IssueQuery, name string) string {
	scope := sha256.hexhash(json2.encode([query.label, query.kind.str(), name]))
	return api.state_path('tracker-v1', scope) + '.json'
}

// watch_tracker holds the checkpoint lock through delivery. A failed
// callback leaves events available to the next poll.
pub fn (api Repository) watch_tracker(query IssueQuery, name string, include_existing bool, new_only bool,
	deliver fn ([]TrackerEvent) !) ! {
	if name.trim_space() == '' { return error('checkpoint name must be nonempty') }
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
	items := api.tracker(query)!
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
	deliver(events)!
	if !initialized || current != checkpoint.items {
		write_private_file(path, json2.encode(TrackerCheckpoint{1, current}))!
	}
}
