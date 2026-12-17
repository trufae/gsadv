module main

import gsadv { EditSession, Repository, TrackerClassification, TrackerLabel }
import json2
import os

const prompt_classify = $embed_file('prompts/classify.txt').to_string().trim_right('\n')
const classification_plan_file = 'label-plan.json'

fn start_tracker_classification(api Repository, input string, ctx string) !string {
	if api.provider != 'github' { return error('AI label classification is available for GitHub issues and pull requests') }
	target := api.discussion_source(input, .mixed)!
	catalog, assigned := api.tracker_labels(target)!
	evidence := api.source_text(target, target.kind == 'pull')!
	prompt := render(prompt_classify, {
		'url': target.url
		'ctx': ctx
		'assigned': json2.encode(assigned)
		'catalog': json2.encode(catalog.filter(!it.archived).map({'name': it.name, 'description': it.description}))
		'evidence': evidence
	})
	return gsadv.start_edit(api, target.url, 'classify', json2.encode(catalog), prompt)
}

fn prepare_tracker_classification(dir string, run_ai bool, resume string) !TrackerClassification {
	path := os.join_path(dir, classification_plan_file)
	catalog := json2.decode[[]TrackerLabel](os.read_file(os.join_path(dir, 'original.md'))!)!
	if os.is_file(path) {
		return gsadv.validate_tracker_classification(json2.decode[TrackerClassification](os.read_file(path)!)!, catalog)
	}
	if run_ai { ask_ai(dir, false, false, '', '', resume) or { return ai_error(dir, err.msg()) } }
	mut reply := os.read_file(os.join_path(dir, 'reply.txt'))!.trim_space()
	if reply.starts_with('```') && reply.ends_with('```') {
		reply = reply.all_after_first('\n').trim_string_right('```').trim_space()
	}
	decoded := json2.decode[TrackerClassification](reply) or { return ai_error(dir, 'Invalid label proposal: ${err}') }
	plan := gsadv.validate_tracker_classification(decoded, catalog) or { return ai_error(dir, err.msg()) }
	gsadv.write_private_file(path, json2.encode(plan))!
	return plan
}

fn resume_tracker_classification(dir string, session EditSession, run_ai bool, resume string) ! {
	api := gsadv.repository_location(session.repo, session.provider, session.host)!
	if api.provider != 'github' { return error('Label classification requires a GitHub repository') }
	target := api.discussion_source(session.id, .mixed)!
	plan := prepare_tracker_classification(dir, run_ai, resume)!
	println('Label proposal for ${target.url}\n${clip_line(plan.summary, plan.summary.len)}')
	if plan.labels.len == 0 && plan.new_labels.len == 0 {
		println('No label changes suggested.')
		return
	}
	existing, create := api.label_changes(target, plan)!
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
	wanted := api.apply_labels(target, existing, create)!
	for label in create { println('Created repository label ${label.name}') }
	record_tui_change('source')
	println('Applied labels: ${wanted.join(', ')}')
}
