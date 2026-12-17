module main

import gsadv { AdvisorySummary, Commit, FollowUp, Report, TrackerItem }

// Positional records belong to the terminal lists. Other frontends consume
// the typed values from gsadv directly.
fn advisory_record(item AdvisorySummary) []string {
	return [item.id, item.state, item.cve, item.severity, item.summary,
		item.references.join(','), item.urls.join(','), item.visibility, item.fixed_in, item.affected,
		item.release, item.release_detail, item.updated_at, item.cve_requested_at]
}

fn advisory_links(rows [][]string) TuiLinks {
	mut links := TuiLinks{}
	for i, entry in rows {
		if entry.len > 5 {
			links.add(i, entry[5].split(','), (entry[6] or { '' }).split(','))
		}
	}
	return links
}

fn tracker_record(item TrackerItem) []string {
	kind := if item.kind == 'issue' { item.kind } else { item.kind.to_upper() }
	return [item.url, item.number.str(), kind, item.state, item.title, item.comments.str(), item.updated_at, item.author]
}

fn tracker_entry(entry []string) TrackerItem {
	return TrackerItem{
		url: entry[0]
		number: entry[1].u64()
		kind: entry[2].to_lower()
		state: entry[3] or { '' }
		title: entry[4] or { '' }
		comments: (entry[5] or { '' }).int()
		updated_at: entry[6] or { '' }
		author: entry[7] or { '' }
	}
}

fn commit_record(commit Commit) []string {
	return [commit.sha, commit.date, commit.subject, commit.advisory_path, commit.finding_id, commit.author]
}

fn follow_up_record(item FollowUp) []string {
	return [item.target, item.path, item.finding, item.text, item.number.str()]
}

fn report_offloaded(entry []string) bool {
	return entry.len > 11 && entry[11] == 'offloaded'
}

// Most severe first, then by path.
fn sort_reports(mut rows [][]string) {
	rows.sort_with_compare(fn (a &[]string, b &[]string) int {
		ra, rb := gsadv.report_rank((*a)[1]), gsadv.report_rank((*b)[1])
		if ra != rb { return ra - rb }
		return compare_strings((*a)[0], (*b)[0])
	})
}

fn report_record(item Report) []string {
	mut fields := [item.path, item.severity, item.kind, item.id, item.title, item.location,
		item.cwe, item.group, item.date, item.state, if item.similar { 'similar' } else { '' }]
	if item.offloaded { fields << 'offloaded' }
	return fields
}

fn report_with_contents(entry []string, text string) []string {
	item := Report{path: entry[0], id: entry[3], group: entry[7], date: entry[8], state: entry[9], similar: entry[10] != ''}
	return report_record(item.with_contents(text))
}
