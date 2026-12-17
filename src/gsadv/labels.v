module gsadv

pub struct NewTrackerLabel {
pub:
	name string
	description string
	color string = 'ededed'
}

pub struct TrackerClassification {
pub:
	summary string
	labels []string
	new_labels []NewTrackerLabel
}

fn tracker_labels_by_name(catalog []TrackerLabel) map[string]TrackerLabel {
	mut labels := map[string]TrackerLabel{}
	for label in catalog { labels[label.name.to_lower()] = label }
	return labels
}

pub fn validate_tracker_classification(plan TrackerClassification, catalog []TrackerLabel) !TrackerClassification {
	if plan.summary.trim_space() == '' { return error('Classification needs a summary') }
	known := tracker_labels_by_name(catalog)
	mut names := []string{}
	mut seen := map[string]bool{}
	for name in plan.labels {
		id := name.trim_space().to_lower()
		label := known[id] or { return error('Unknown repository label: ${name}') }
		if label.archived { return error('Repository label is archived: ${label.name}') }
		if id in seen { continue }
		seen[id] = true
		names << label.name
	}
	for label in plan.new_labels {
		name := label.name
		if name == '' || name != name.trim_space() || name.runes().len > 50 || name.bytes().any(it < 32 || it == 127) {
			return error('Invalid new label name: ${name}')
		}
		if label.description.trim_space() == '' || label.description.runes().len > 100
			|| label.description.bytes().any(it < 32 || it == 127) {
			return error('Provide a short single-line description for ${name}')
		}
		if label.color.len != 6 || !label.color.bytes().all(it.is_hex_digit()) { return error('Invalid color for ${name}') }
		id := name.to_lower()
		if id in known || id in seen { return error('Proposed new label duplicates a label: ${name}') }
		seen[id] = true
	}
	return TrackerClassification{...plan, labels: names}
}

pub fn (api Repository) tracker_labels(target Source) !([]TrackerLabel, []string) {
	if api.provider != 'github' { return error('Label classification requires a GitHub repository') }
	api.check_source(target, true)!
	github := GitHub{api}
	return github.label_catalog()!, github.issue_labels(target)!
}

pub fn (api Repository) label_changes(target Source, plan TrackerClassification) !([]string, []NewTrackerLabel) {
	labels, current := api.tracker_labels(target)!
	catalog := tracker_labels_by_name(labels)
	assigned := current.map(it.to_lower())
	mut existing := []string{}
	mut create := []NewTrackerLabel{}
	for name in plan.labels {
		label := catalog[name.to_lower()] or { return error('Repository label ${name} is no longer available; classify again') }
		if label.archived { return error('Repository label ${name} is now archived; classify again') }
		if label.name.to_lower() !in assigned { existing << label.name }
	}
	for proposal in plan.new_labels {
		if label := catalog[proposal.name.to_lower()] {
			if label.archived || label.description != proposal.description {
				return error('A different label named ${proposal.name} now exists; classify again')
			}
			if label.name.to_lower() !in assigned { existing << label.name }
		} else {
			create << proposal
		}
	}
	return existing, create
}

// Creation and assignment are separate requests. Recompute label_changes
// before retrying so a previously created label can be reused.
pub fn (api Repository) apply_labels(target Source, existing []string, create []NewTrackerLabel) ![]string {
	if api.provider != 'github' { return error('Label classification requires a GitHub repository') }
	api.check_source(target, true)!
	github := GitHub{api}
	for label in create { github.create_tracker_label(label)! }
	wanted := [...existing, ...create.map(it.name)]
	github.add_tracker_labels(target, wanted)!
	return wanted
}
