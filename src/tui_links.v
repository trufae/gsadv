module main

import gsadv

// The TUI caches the positions of linked rows in the currently loaded history.
struct TuiLinks {
	gsadv.AdvisoryLinks
mut:
	commits map[int][]int
	advisories map[int][]int
	crash map[int]bool
}

// Index the loaded history once. A finding or commit can be referenced by
// several advisories even though the compact commit row shows just one.
fn (mut links TuiLinks) index_commits(rows [][]string) {
	links.advisories.clear()
	links.commits.clear()
	links.crash.clear()
	for i, commit in rows {
		if commit.len < 3 { continue }
		for a in links.matches(commit[0], commit[4] or { '' }) {
			links.commits[a] << i
			links.advisories[i] << a
			if crash_commit(commit) { links.crash[a] = true }
		}
	}
}

struct WorkTarget {
	view int
	index int
}

// Use exact finding IDs and the same SHA prefixes as the commit list. Avoid
// transitive matches through unrelated commits mentioned by a shared advisory.
fn (links TuiLinks) targets(view int, index int, entries [][][]string) []WorkTarget {
	mut results := []WorkTarget{}
	mut findings := []string{}
	mut advs, mut commit_ids := []int{}, []int{}
	match view {
		0 {
			commit_ids << links.commits[index]
			for ref in (entries[0][index][5] or { '' }).split(',') {
				if gsadv.is_finding_id(ref) { findings << ref }
			}
		}
		1 {
			commit_ids << index
			advs << links.advisories[index]
		}
		4 {
			finding := entries[4][index][3]
			if finding == '' || report_offloaded(entries[4][index]) { return [] }
			advs << links.matches('', finding)
			for i, commit in entries[1] {
				if (commit[4] or { '' }) == finding {
					commit_ids << i
					for a in links.advisories[i] {
						if a !in advs { advs << a }
					}
				}
			}
		}
		else { return [] }
	}
	if view != 0 {
		for a in advs { results << WorkTarget{0, a} }
	}
	for i in commit_ids {
		if view != 1 { results << WorkTarget{1, i} }
		if finding := entries[1][i][4] {
			if finding != '' && finding !in findings { findings << finding }
		}
	}
	if view != 4 {
		for i, report in entries[4] {
			if !report_offloaded(report) && report[3] in findings { results << WorkTarget{4, i} }
		}
	}
	return results
}

fn choose_work_link(targets []WorkTarget, entries [][][]string, source string) ?WorkTarget {
	mut choices := []TuiAction{}
	for i, target in targets {
		r := entries[target.view][target.index]
		group, label := match target.view {
			0 { 'Advisories', '${r[0]}  ${r[1]}  ${r[2]}  ${r[4]}' }
			1 { 'Commits', '${r[0]#[..10]}  ${r[1]}  ${r[2]}' }
			else { 'Reports', '${r[3]}  ${r[2]}  ${r[9]} ${r[10]}  ${r[4]}' }
		}
		choices << TuiAction{key: choice_key(i), group: group, label: label}
	}
	choice := action_panel('Links for ${source}', 'Enter opens the linked item. Hidden destinations have their filters cleared.', choices)
	if choice == '' { return none }
	return targets[choices.map(it.key).index(choice)]
}
