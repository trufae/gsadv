module main

import json2
import os

const prompt_classify = $embed_file('prompts/classify.txt').to_string().trim_right('\n')
const classification_plan_file = 'label-plan.json'

struct NewTrackerLabel {
	name string
	description string
	color string = 'ededed'
}

struct TrackerClassification {
	summary string
	labels []string
	new_labels []NewTrackerLabel
}

fn start_tracker_classification(api Repository, input string, ctx string) !string {
	if api.provider != 'github' { return error('AI label classification is available for GitHub issues and pull requests') }
	target := api.discussion_source(input, .mixed)!
	github := GitHub{repo: api.repo, host: api.host}
	catalog := github.label_catalog()!
	assigned := github.issue_labels(target)!
	evidence := api.source_text(target, target.kind == 'pull')!
	prompt := render(prompt_classify, {
		'url': target.url
		'ctx': ctx
		'assigned': json2.encode(assigned)
		'catalog': json2.encode(catalog.filter(!it.archived).map({'name': it.name, 'description': it.description}))
		'evidence': evidence
	})
	return start_edit(api, target.url, 'classify', json2.encode(catalog), prompt)
}

fn tracker_labels_by_name(catalog []GitHubLabel) map[string]GitHubLabel {
	mut labels := map[string]GitHubLabel{}
	for label in catalog { labels[label.name.to_lower()] = label }
	return labels
}

fn validate_tracker_classification(plan TrackerClassification, catalog []GitHubLabel) !TrackerClassification {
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

fn prepare_tracker_classification(dir string, run_ai bool, resume string) !TrackerClassification {
	path := os.join_path(dir, classification_plan_file)
	catalog := json2.decode[[]GitHubLabel](os.read_file(os.join_path(dir, 'original.md'))!)!
	if os.is_file(path) {
		return validate_tracker_classification(json2.decode[TrackerClassification](os.read_file(path)!)!, catalog)
	}
	if run_ai { ask_ai(dir, false, false, '', '', resume) or { return ai_error(dir, err.msg()) } }
	mut reply := os.read_file(os.join_path(dir, 'reply.txt'))!.trim_space()
	if reply.starts_with('```') && reply.ends_with('```') {
		reply = reply.all_after_first('\n').trim_string_right('```').trim_space()
	}
	decoded := json2.decode[TrackerClassification](reply) or { return ai_error(dir, 'Invalid label proposal: ${err}') }
	plan := validate_tracker_classification(decoded, catalog) or { return ai_error(dir, err.msg()) }
	write_private_file(path, json2.encode(plan))!
	return plan
}

fn resume_tracker_classification(dir string, session EditSession, run_ai bool, resume string) ! {
	api := repository_location(session.repo, session.provider, session.host)!
	if api.provider != 'github' { return error('Label classification requires a GitHub repository') }
	target := api.discussion_source(session.id, .mixed)!
	plan := prepare_tracker_classification(dir, run_ai, resume)!
	println('Label proposal for ${target.url}\n${clip_line(plan.summary, plan.summary.len)}')
	if plan.labels.len == 0 && plan.new_labels.len == 0 {
		println('No label changes suggested.')
		return
	}
	github := GitHub{repo: api.repo, host: api.host}
	catalog := tracker_labels_by_name(github.label_catalog()!)
	assigned := github.issue_labels(target)!.map(it.to_lower())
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
	if existing.len == 0 && create.len == 0 {
		println('The item already has the proposed labels.')
		return
	}
	for name in existing { println('  Add: ${clip_line(name, name.len)}') }
	for label in create { println('  Create and add: ${label.name} (#${label.color}) · ${label.description}') }
	if os.input('Apply these label changes to ${target.url}? [y/N] ').to_lower().trim_space() != 'y' {
		println('Label proposal saved in ${dir}.')
		return
	}
	// GitHub creates repository labels and attaches them in separate requests.
	// On retry, a matching label already present in the catalog is reused.
	for label in create {
		github.create_tracker_label(label)!
		println('Created repository label ${label.name}')
	}
	wanted := [...existing, ...create.map(it.name)]
	github.add_tracker_labels(target, wanted)!
	record_tui_change('source')
	println('Applied labels: ${wanted.join(', ')}')
}
