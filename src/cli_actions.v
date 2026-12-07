module main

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
			advs := api.advisories('')!
			links := advisory_links(advs)
			for c in commits()! {
				adv := advs[links.find(c[0], c[4] or { '' })] or { []string{} }
				println(marked_row(commit_row(c, adv, 999), mark_symbol(marks[invalid_key(c[0])].kind), 999))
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
				a := parse(cli_read(file)!)!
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
			original := api.advisory(id)!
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
		'pr-review' { return start_ai_workflow(start_pr_review(api, id, ctx, batch || cli.has('detach'), cli.has('quick'))!, cli) }
		'pr-merge' { return start_ai_workflow(start_pr_merge(api, id, ctx)!, cli) }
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

fn cli_tracker_list(cli Cli, api Repository) ! {
	default_kind := if cli.command == 'prs' { 'pr' } else { 'all' }
	kind_name := cli.options['kind'] or { default_kind }
	kind := match kind_name {
		'all' { IssueKind.mixed }
		'issue' { IssueKind.issues }
		'pr', 'mr' { IssueKind.pulls }
		else { return error('invalid tracker kind: ${kind_name}; use all, issue, or pr') }
	}
	label := if cli.args.len > 0 { cli.args[0] } else { project_setting('label') }
	state := api.tracker_state(cli.options['state'], kind)!
	query := IssueQuery{label, state, kind}
	if cli.command == 'watch' {
		name := cli.options['name'] or { 'default' }
		if name.trim_space() == '' { return error('--name requires a nonempty checkpoint name') }
		return api.watch_tracker(query, name, cli.has('include-existing'), cli.has('new-only'), cli.has('json'))
	}
	mark := canonical_mark_kind(cli.options['mark'])
	if mark != '' && mark !in mark_kinds { return error('unknown mark: ${mark}') }
	as_json := cli.has('json')
	marks := api.marks()!
	advs := if as_json { [][]string{} } else { api.advisories('')! }
	mut rows := api.tracker_rows(query)!
	if mark != '' {
		rows = rows.filter((mark_for(marks, it[0]) or { Mark{} }).kind == mark)
	}
	if as_json { return cli_json(tracker_items(rows, marks)!) }
	links := advisory_links(advs)
	for row in rows {
		name := (mark_for(marks, row[0]) or { Mark{} }).kind
		index := links.find(row[0])
		adv := advs[index] or { []string{} }
		println(marked_row(issue_row(row, adv, 999, 0, true), mark_symbol(name), 999))
	}
}

fn cli_mark(cli Cli, api Repository) ! {
	if cli.command == 'marks' {
		mut marks := api.marks()!.values()
		marks.sort(a.target < b.target)
		mut distinct := []Mark{}
		for mark in marks {
			if distinct.len == 0 || distinct.last().target != mark.target { distinct << mark }
		}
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
	kind := if legacy { 'invalid' } else { canonical_mark_kind(cli.args[1] or { '' }) }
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

struct CliReport {
	id string
	title string
	path string
	severity string
	kind string
	location string
	cwe string
	group string
	state string
}

fn cli_search_reports(keyword string, include_attic bool, as_json bool) ! {
	needle := keyword.trim_space().to_lower()
	attic := if include_attic { '' } else { project_setting('attic') }
	rows := find_reports(reports_base(), attic, read_offloaded: true).filter(it.join(' ').to_lower().contains(needle))
	if as_json {
		return cli_json(rows.map(CliReport{it[3], it[4], it[0], it[1], it[2], it[5], it[6], it[7], it[9]}))
	}
	println(report_columns(999))
	for row in rows {
		println(report_row(row, 999, false))
	}
}

struct CliAdvisory {
	id string
	state string
	cve string
	severity string
	summary string
	visibility string
	fixed_in string
	affected string
	release string
	release_detail string
	mark ?Mark
}

fn cli_advisories(api Repository, state string, keyword string, as_json bool) ! {
	marks := api.marks()!
	rows := api.advisories_with_releases(state, keyword)!
	if as_json {
		mut items := []CliAdvisory{cap: rows.len}
		for row in rows {
			if row.len < 12 { return error('provider returned an invalid advisory record') }
			items << CliAdvisory{row[0], row[1], row[2], row[3], row[4], row[7], row[8], row[9],
				row[10], row[11], mark_for(marks, row[0])}
		}
		return cli_json(items)
	}
	println(marked_row(advisory_columns(999), '', 999))
	for r in rows {
		println(marked_row(row(r, 999), mark_symbol((mark_for(marks, r[0]) or { Mark{} }).kind), 999))
	}
}
