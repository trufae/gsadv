module gsadv

pub struct AdvisorySummary {
pub:
	id string
	state string
	cve string
	cve_requested_at string
	updated_at string
	severity string
	summary string
	visibility string
	fixed_in string
	affected string
	release string
	release_detail string
	mark ?Mark
	references []string @[skip]
	urls []string @[skip]
}

@[params]
pub struct AdvisoryQuery {
pub:
	state string
	keyword string
	with_releases bool
	with_marks bool
}

// advisories fetches summaries and source links. Release and local mark
// lookups are opt-in so background consumers can refresh them independently.
pub fn (api Repository) advisories(query AdvisoryQuery) ![]AdvisorySummary {
	if query.state != '' && query.state !in api.states() {
		return error('invalid state: ${query.state}; choose ${api.states().join(', ')}')
	}
	marks := if query.with_marks { api.marks()! } else { map[string]Mark{} }
	mut items := api.forge().list_advisories(query.state, query.keyword.trim_space().to_lower())!
	// One release request for the entire snapshot. A failed request means
	// unknown evidence, even when a patched version is present.
	mut failure := ''
	mut releases := map[string]string{}
	if query.with_releases && items.any(it.fixed_in !in ['', 'unknown']) {
		releases = api.forge().releases() or {
			failure = if err.msg() == '' { 'release request failed' } else { err.msg() }
			map[string]string{}
		}
	}
	for i, item in items {
		if query.with_marks {
			items[i] = AdvisorySummary{...item, mark: mark_for(marks, item.id)}
		}
		if !query.with_releases { continue }
		fixed := if item.fixed_in == '' { 'unknown' } else { item.fixed_in }
		released, detail := fixed_release_summary(fixed, releases, failure)
		items[i] = AdvisorySummary{
			...items[i]
			fixed_in: fixed
			affected: if item.affected == '' { 'unknown' } else { item.affected }
			release: released
			release_detail: detail
		}
	}
	return items
}
