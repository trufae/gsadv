module main

import time

fn crash_commit(commit []string) bool {
	return '##crash' in (commit[2] or { '' }).to_lower().fields()
}

struct WorkItem {
mut:
	filters []string
	recent string
	priority int
}

fn (mut item WorkItem) add_cve(a []string, now i64) {
	match a[2] {
		'requested*' {
			item.filters << 'cve:requested'
			if stamp := a[13] {
				if stamp > item.recent { item.recent = stamp }
				if cve_follow_up(stamp, now) { item.filters << 'cve:followup' }
			}
		}
		'-', '' {
			item.filters << 'cve:unknown'
			if a[1] in ['draft', 'published'] { item.filters << 'cve:requestable' }
		}
		else { item.filters << 'cve:assigned' }
	}
}

fn (mut item WorkItem) add_link(linked bool) {
	item.filters << if linked { 'link:yes' } else { 'link:missing' }
}

fn (list TuiList) work_item(i int, entry []string, advs [][]string, links AdvisoryLinks, now i64) WorkItem {
	view, mark, linked := list.view, list.marks[i], list.links[i]
	mut item := WorkItem{}
	if entry.len < 3 { return item }
	if view == 4 && entry.len >= 11 {
		item.recent = entry[8]
		item.priority = report_rank(entry[1])
		if report_solved(entry[9], mark.kind) {
			item.filters << 'is:solved'
			item.priority += 10
		} else {
			item.filters << 'is:open'
		}
		if entry[10] == 'similar' { item.filters << 'has:similar' }
	} else if view == 1 {
		if crash_commit(entry) { item.filters << '##crash' }
		item.add_link(linked >= 0)
		if (entry[3] or { '' }) != '' && linked < 0 { item.filters << 'link:draft' }
		if linked >= 0 && advs[linked].len >= 5 { item.add_cve(advs[linked], now) }
	} else if view == 0 && entry.len >= 5 {
		item.recent = entry[12] or { '' }
		if links.crash[i] { item.filters << '##crash' }
		item.add_link(links.commits[i].len > 0)
		item.add_cve(entry, now)
		item.priority = report_rank(if entry[3] == 'moderate' { 'medium' } else { entry[3] })
		if 'cve:followup' in item.filters {
			item.priority -= 10
		} else if 'cve:requestable' !in item.filters {
			item.priority += 10
		}
	}
	item.recent = item.recent.replace('T', ' ')#[..19]
	if mark.time > 0 {
		date := time.unix(mark.time).format_ss()
		if date > item.recent { item.recent = date }
	}
	if mark.kind == 'important' { item.priority -= 30 }
	return item
}

struct WorkOrder {
	index int
	priority int
	recent string
}

// Sort indices, leaving provider order and the indices held by background
// workers intact. The usual pin and ignore rules still apply after sorting.
fn (mut list TuiList) prepare_work(entries [][]string, advs [][]string, links AdvisoryLinks) {
	now := time.now().unix()
	list.work = []WorkItem{cap: entries.len}
	mut order := []WorkOrder{}
	for i, entry in entries {
		item := list.work_item(i, entry, advs, links, now)
		list.work << item
		if list.sort_mode != '' {
			order << WorkOrder{i, if list.sort_mode == 'priority' { item.priority } else { 0 }, item.recent}
		}
	}
	order.sort_with_compare(fn (a &WorkOrder, b &WorkOrder) int {
		if a.priority != b.priority { return a.priority - b.priority }
		if a.recent != b.recent { return compare_strings(b.recent, a.recent) }
		return a.index - b.index
	})
	list.order = order.map(it.index)
	list.filtered = false
	list.formatted.clear()
}

const coverage_filters = ['link:yes', 'link:missing', 'link:draft', 'cve:assigned', 'cve:requested',
	'cve:followup', 'cve:unknown', 'cve:requestable']

// Reserve only complete filter expressions. Other searches remain literal.
fn work_filter(query string, view int) []string {
	if view == 4 && query in ['is:open', 'is:solved', 'has:similar'] { return [query] }
	if view !in [0, 1] { return [] }
	if query == '##crash' { return [query] }
	filter := query.trim_string_left('##crash ')
	if filter !in coverage_filters { return [] }
	return if query == filter { [filter] } else { ['##crash', filter] }
}

fn work_sort(view int, current string) ?string {
	default_order := if view == 4 { 'severity' } else { 'provider order' }
	choice := action_panel('Sort by', 'Pinned items stay first and ignored items stay last.',
		action_rows('', 'd ${default_order}', 'r last worked on', 'p priority'),
		['', 'recent', 'priority'].index(current))
	return match choice {
		'd' { '' }
		'r' { 'recent' }
		'p' { 'priority' }
		else { none }
	}
}
