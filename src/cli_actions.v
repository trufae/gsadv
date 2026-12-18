module main

import gsadv { AdvisoryAction, AdvisorySummary, IssueKind, IssueQuery, Mark, Repository, TrackerEvent }
import json2
import os

fn write_cli_output(text string) ! {
	if text == '' { return }
	mut out := os.stdout()
	out.write_string(text)!
	if C.fflush(C.stdout) != 0 { return error('could not write to stdout') }
}

fn cli_json[T](value T) ! {
	write_cli_output(json2.encode(value) + '\n')!
}

fn dispatch_cli(cli Cli, api Repository) ! {
	id := cli.target()
	ctx := cli.context()
	as_json := cli.has('json')
	batch := cli.has('batch', 'json')
	match cli.command {
		'ls', 'search-advisories' { return cli_advisories(api, id, cli.options['keyword'].trim_space(), as_json) }
		'log' {
			marks := api.marks()!
			advs := api.advisories()!
			links := gsadv.advisory_links(advs)
			for commit in gsadv.commits()! {
				index := links.find(commit.sha, commit.finding_id)
				adv := if index >= 0 { advisory_record(advs[index]) } else { []string{} }
				line := commit_row(commit_record(commit), adv, 999, show_author: false)
				println(marked_row(line, mark_symbol(marks[gsadv.invalid_key(commit.sha)].kind), 999))
			}
		}
		'issues', 'prs', 'watch' { return cli_tracker_list(cli, api) }
		'issue', 'pr' {
			s := api.discussion_source(id, if cli.command == 'issue' { .issues } else { .pulls })!
			body := if cli.has('diff') { api.pr_diff(s.ref)! } else { api.source_text(s, false)! }
			if as_json { return cli_json({'url': s.url, 'text': body}) }
			if os.is_atty(1) > 0 && !cli.has('batch', 'diff') {
				return write_cli_output(document_lines(body, .markdown).join('\n') + '\n')
			}
			return write_cli_output(body)
		}
		'invalid', 'mark', 'marks', 'unmark' { return cli_mark(cli, api) }
		'new', 'edit' {
			if file := cli.options['file'] {
				a := gsadv.parse_advisory(cli_read(file)!)!
				if cli.command == 'new' {
					result := api.create_advisory(a)!
					if as_json { return cli_json({'id': result}) }
					println(result)
				} else {
					api.check_advisory_id(id)!
					api.update_advisory(id, a)!
					if as_json { return cli_json({'id': id, 'result': 'saved'}) }
					println('Saved changes to ${id} on ${api.provider}.')
				}
			} else if cli.command == 'new' {
				cmd_new(api, id, ctx, cli)!
			} else {
				cmd_edit(api, id)!
			}
		}
		'import' { return cmd_import(api, id) }
		'show' {
			original := api.advisory_document(id)!
			if as_json { return cli_json({'id': id, 'text': original}) }
			return write_cli_output(original)
		}
		'status' { println(api.status(id)!) }
		'credits' { return credits_tui(api, id) }
		'review' {
			if api.is_advisory(id) || (batch && !cli.has('detach')) {
				api.check_advisory_id(id)!
				return start_ai_workflow(start_advisory_review(api, id, ctx, batch || cli.has('detach'))!, cli)
			}
			return cmd_source_review(api, id, ctx, cli)
		}
		'review-drafts' { return cli_json(api.review_drafts()!) }
		'pr-review' { return start_ai_workflow(start_pr_review(api, cli)!, cli) }
		'pr-chat' { return cmd_pr_chat(api, id, ctx) }
		'pr-merge' { return start_ai_workflow(start_pr_merge(api, id, ctx, cli.has('follow-up-commit'))!, cli) }
		'classify' { return start_ai_workflow(start_tracker_classification(api, id, ctx)!, cli) }
		'comment' {
			if file := cli.options['file'] {
				target := api.discussion_source(id, .mixed)!
				body := cli_read(file)!.trim_space()
				if body == '' { return error('comment text is empty') }
				url := api.comment(target, body)!
				if as_json { return cli_json({'url': url}) }
				println('Comment posted: ${url}')
			} else {
				cmd_comment(api, id, ctx)!
			}
		}
		'issue-review', 'issue-fix', 'issue-related' {
			return start_ai_workflow(start_issue_workflow(api, cli.command, id, ctx, cli.command == 'issue-review' && (batch || cli.has('detach')))!, cli)
		}
		'similar' { return cmd_similar(api, id, ctx, cli) }
		'fix', 'quickfix' { return cmd_fix(api, id, ctx, cli.command == 'quickfix', cli) }
		'cve', 'approve' { println(api.request_cve(id)!) }
		'draft', 'publish', 'close', 'reopen' {
			if cli.closes_tracker() { return cli_close_tracker(cli, api) }
			action := match cli.command {
				'draft' { AdvisoryAction.draft }
				'publish' { AdvisoryAction.publish }
				'close' { AdvisoryAction.close }
				else { AdvisoryAction.reopen }
			}
			action.state(api)!
			api.check_advisory_id(id)!
			if cli.has('yes') || os.input('${cli.command} ${id}? [y/N] ') == 'y' {
				state := api.advisory_action(action, id)!
				if as_json { return cli_json({'id': id, 'state': state}) }
			}
		}
		else { return error('unknown repository command ${cli.command}') }
	}
}

fn cli_read(path string) !string {
	if path != '-' { return os.read_file(path) }
	mut body := []u8{}
	mut buf := []u8{len: 8192}
	stdin := os.stdin()
	for {
		n := stdin.read(mut buf) or {
			if err is os.Eof { break }
			return err
		}
		if n == 0 { break }
		body << buf[..n]
	}
	return body.bytestr()
}

fn cli_tracker_kind(kind_name string) !IssueKind {
	return match kind_name {
		'all' { IssueKind.mixed }
		'issue' { IssueKind.issues }
		'pr', 'mr' { IssueKind.pulls }
		else { return error('invalid tracker kind: ${kind_name}; use all, issue, or pr') }
	}
}

fn cli_close_tracker(cli Cli, api Repository) ! {
	kind := cli_tracker_kind(cli.options['kind'] or { 'all' })!
	target := api.discussion_source(cli.target(), kind)!
	text := cli.context().trim_space()
	if !cli.has('yes') {
		if text != '' { println('Comment to post before closing:\n\n${text}\n') }
		if os.input('Close ${target.url}? [y/N] ') != 'y' { return }
	}
	api.close_tracker(target, text)!
	if cli.has('json') { return cli_json({'url': target.url, 'state': 'closed'}) }
	println('Closed ${target.url}')
}

fn cli_tracker_list(cli Cli, api Repository) ! {
	default_kind := if cli.command == 'prs' { 'pr' } else { 'all' }
	kind := cli_tracker_kind(cli.options['kind'] or { default_kind })!
	label := if cli.args.len > 0 { cli.args[0] } else { gsadv.project_setting('label') }
	state := api.tracker_state(cli.options['state'], kind)!
	query := IssueQuery{label, state, kind}
	if cli.command == 'watch' {
		name := cli.options['name'] or { 'default' }
		if name.trim_space() == '' { return error('--name requires a nonempty checkpoint name') }
		as_json := cli.has('json')
		return api.watch_tracker(query, name, cli.has('include-existing'), cli.has('new-only'),
			fn [as_json] (events []TrackerEvent) ! {
				write_tracker_events(events, as_json)!
			})
	}
	mark := gsadv.canonical_mark_kind(cli.options['mark'])
	if mark != '' && mark !in gsadv.mark_kinds { return error('unknown mark: ${mark}') }
	as_json := cli.has('json')
	advs := if as_json { []AdvisorySummary{} } else { api.advisories()! }
	mut items := api.tracker(query)!
	if mark != '' { items = items.filter((it.mark or { Mark{} }).kind == mark) }
	if as_json { return cli_json(items) }
	links := gsadv.advisory_links(advs)
	for item in items {
		name := (item.mark or { Mark{} }).kind
		index := links.find(item.url)
		adv := if index >= 0 { advisory_record(advs[index]) } else { []string{} }
		println(marked_row(issue_row(tracker_record(item), adv, 999, 0, true), mark_symbol(name), 999))
	}
}

fn cli_mark(cli Cli, api Repository) ! {
	if cli.command == 'marks' {
		distinct := api.list_marks()!
		if cli.has('json') { return cli_json(distinct) }
		for mark in distinct { println('${mark.target}\t${mark.describe()}') }
		return
	}
	id := cli.target()
	if cli.command == 'unmark' {
		api.clear_mark(id)!
		if cli.has('json') { return write_cli_output('null\n') }
		println('Removed local mark from ${id}')
		return
	}
	ctx := cli.context().trim_space()
	legacy := cli.command == 'invalid'
	kind := if legacy { 'invalid' } else { gsadv.canonical_mark_kind(cli.args[1] or { '' }) }
	note := if legacy { ctx } else { cli.args#[2..].join(' ') }
	set := if legacy { ctx != '' } else { cli.args.len > 1 }
	mark := if set {
		api.set_mark(id, kind, note)!
	} else {
		target := api.invalid_target(id)!
		marks := api.marks()!
		marks[target] or {
			if cli.has('json') { return write_cli_output('null\n') }
			println(if legacy { 'No local invalid tag for ${id}' } else { 'No local mark for ${id}' })
			return
		}
	}
	if cli.has('json') { return cli_json(mark) }
	if legacy {
		println(if set {
			'Marked ${id} invalid locally: ${mark.reason}'
		} else if mark.kind == 'invalid' {
			'invalid (local): ${mark.reason}'
		} else {
			'No local invalid tag for ${id}'
		})
	} else {
		println(mark.describe())
	}
}

fn cli_search_reports(keyword string, include_attic bool, as_json bool) ! {
	attic := if include_attic { '' } else { gsadv.project_setting('attic') }
	items := gsadv.find_reports(gsadv.reports_base(), attic, keyword: keyword, read_offloaded: true)
	if as_json { return cli_json(items) }
	println(report_columns(999))
	for item in items { println(report_row(report_record(item), 999, false)) }
}

fn cli_advisories(api Repository, state string, keyword string, as_json bool) ! {
	items := api.advisories(state: state, keyword: keyword, with_releases: true, with_marks: true)!
	if as_json { return cli_json(items) }
	println(marked_row(advisory_columns(999), '', 999))
	for item in items {
		println(marked_row(row(advisory_record(item), 999), mark_symbol((item.mark or { Mark{} }).kind), 999))
	}
}

fn write_tracker_events(events []TrackerEvent, as_json bool) ! {
	if as_json {
		write_cli_output(json2.encode(events) + '\n')!
	} else if events.len > 0 {
		write_cli_output(events.map('${it.event}\t${it.item.kind}\t${it.item.url}\t${it.item.title.replace_each(["\t", " ", "\r", " ", "\n", " "])}').join('\n') + '\n')!
	}
}
