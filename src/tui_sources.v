module main

import gsadv { IssueKind, IssueQuery, Repository }
import json2
import os
import time

fn issue_query(api Repository, label string, view int, filter int) IssueQuery {
	kind := if api.provider == 'github' { IssueKind.mixed } else if view == 2 { IssueKind.issues } else { IssueKind.pulls }
	return IssueQuery{label, tui_states(api, view)[filter], kind}
}

struct TuiIssuePage {
	query IssueQuery
	page int
	rows [][]string
	more bool
	error string
}

fn load_issue_page(api Repository, query IssueQuery, page int, results chan TuiIssuePage) {
	items, more := api.tracker_page(query, page) or {
		results <- TuiIssuePage{query: query, page: page, error: err.msg()}
		return
	}
	results <- TuiIssuePage{query: query, page: page, rows: items.map(tracker_record(it)), more: more}
}

struct TuiIssueList {
	query IssueQuery
mut:
	page int = 1
	started time.Time = time.now()
	finished time.Time
	done bool
	retain bool
	reload bool
	rows [][]string
	incoming [][]string
	revision int
}

fn (mut list TuiIssueList) restart() {
	list.page = 1
	list.done, list.reload = false, false
	list.started = time.now()
	list.retain = list.retain || list.rows.len > 0
	list.incoming = [][]string{}
}

struct TuiSourceLoader {
	results chan TuiIssuePage = chan TuiIssuePage{cap: 2}
mut:
	lists []TuiIssueList
	pending []IssueQuery
	revision int
}

fn (loader TuiSourceLoader) list(query IssueQuery) ?TuiIssueList {
	for list in loader.lists {
		if list.query == query { return list }
	}
	return none
}

fn (mut loader TuiSourceLoader) request(api Repository, label string, filters []int, reload bool) {
	queries := [issue_query(api, label, 2, filters[2]), issue_query(api, label, 3, filters[3])]
	mut lists := []TuiIssueList{}
	for i, query in queries {
		if i == 1 && query == queries[0] { continue }
		mut list := loader.list(query) or {
			loader.revision++
			mut cached := TuiIssueList{query: query, revision: loader.revision}
			if content := os.read_file(api.issue_cache_path(query)) {
				if rows := json2.decode[[][]string](content) {
					cached.rows, cached.retain = rows, true
				}
			}
			cached
		}
		if reload {
			if query in loader.pending { list.reload = true } else { list.restart() }
		}
		lists << list
	}
	loader.lists = lists
	loader.schedule(api)
}

fn (mut loader TuiSourceLoader) schedule(api Repository) {
	for list in loader.lists {
		if list.done || list.query in loader.pending { continue }
		// GitHub shares pages across tabs with the same filter. GitLab issues and
		// MRs paginate independently, including when an old query is finishing.
		if list.query.kind == .mixed {
			if loader.pending.len >= loader.lists.len { break }
		} else if loader.pending.any(it.kind == list.query.kind) {
			continue
		}
		loader.pending << list.query
		spawn load_issue_page(api, list.query, list.page, loader.results)
	}
}

fn (mut loader TuiSourceLoader) refresh_prs(api Repository, query IssueQuery) {
	for mut list in loader.lists {
		if list.query == query && list.done && time.since(list.finished) >= time.minute {
			list.restart()
		}
	}
	loader.schedule(api)
}

fn (mut loader TuiSourceLoader) poll(api Repository) string {
	mut failure := ''
	mut result := TuiIssuePage{}
	for loader.results.try_pop(mut result) == .success {
		index := loader.pending.index(result.query)
		if index >= 0 { loader.pending.delete(index) }
		for mut list in loader.lists {
			// A superseded query stops after its current page. A query selected
			// again while its old page is pending starts over at page one.
			if list.query != result.query || list.page != result.page { continue }
			if list.reload { list.restart(); continue }
			if result.error == '' {
				if list.retain {
					list.incoming << result.rows
					if !result.more && list.rows != list.incoming {
						list.rows = list.incoming
						loader.revision++
						list.revision = loader.revision
					}
				} else if result.rows.len > 0 {
					list.rows << result.rows
					loader.revision++
					list.revision = loader.revision
				}
				if result.more {
					list.page++
					list.started = time.now()
					continue
				}
				list.retain = true
				save_issue_cache(api.issue_cache_path(list.query), list.rows) or {}
			} else if failure == '' {
				failure = 'issues: ' + result.error.replace('\n', ' ')
			}
			list.incoming = [][]string{}
			list.done = true
			list.finished = time.now()
		}
	}
	loader.schedule(api)
	return failure
}

fn save_issue_cache(path string, rows [][]string) ! {
	gsadv.write_private_file(path, json2.encode(rows))!
}
