module main

import gsadv { AdvisoryAction, AdvisorySummary, Commit, CommitTag, Mark, PrDocument, PrDocumentKind, Report, Repository, Seen }
import os
import term
import time

enum TuiLoadKind {
	repository
	advisories
	commits
	git_status
	reports
	follow_ups
	issue_label
	report_states
}

struct TuiLoad {
	kind TuiLoadKind
	text string
	error string
	repository Repository = Repository{}
	rows [][]string
	tags []CommitTag
	partial bool
	dirs int
	report_updates map[int][]string
	report_revision int
}

// Workers own their results; only the input loop changes the displayed snapshot.
fn tui_load(api Repository, kind TuiLoadKind, results chan TuiLoad) {
	mut rows := [][]string{}
	mut tags := []CommitTag{}
	mut text := ''
	mut failure := ''
	mut repository := api
	match kind {
		.repository {
			repository = gsadv.configured_repository('') or { failure = err.msg(); Repository{} }
			if repository.repo == '' && failure == '' { failure = 'cannot find repository' }
		}
		.advisories {
			items := api.advisories(with_releases: true) or { failure = err.msg(); []AdvisorySummary{} }
			rows = items.map(advisory_record(it))
		}
		.commits {
			text = gsadv.commit_grep()
			history := gsadv.matching_commits(text) or { failure = err.msg(); []Commit{} }
			tags = gsadv.commit_tags(history, text != '')
			rows = history.map(commit_record(it))
		}
		.git_status { text = gsadv.local_git_status() }
		.reports {
			text = gsadv.reports_base()
			attic := gsadv.project_setting('attic')
			dir := text
			progress := fn [dir, results] (dirs int, batch []Report) bool {
				return results.try_push(TuiLoad{kind: .reports, text: dir, rows: batch.map(report_record(it)), partial: true, dirs: dirs}) == .success
			}
			progress(0, [])
			rows = gsadv.find_reports(dir, attic, progress: progress).map(report_record(it))
		}
		.follow_ups { rows = gsadv.find_follow_ups(gsadv.reports_base(), gsadv.project_setting('attic')).map(follow_up_record(it)) }
		.issue_label { text = gsadv.project_setting('label') }
		.report_states { return }
	}
	results <- TuiLoad{kind: kind, rows: rows, tags: tags, text: text, error: failure, repository: repository}
}

fn tui_load_report_states(rows [][]string, revision int, results chan TuiLoad) {
	mut updates := map[int][]string{}
	for i, entry in rows {
		activity, state, has_similar := gsadv.report_activity(entry[0], os.file_last_mod_unix(entry[0]))
		similar := if has_similar { 'similar' } else { '' }
		downloaded := report_offloaded(entry) && !gsadv.report_file_offloaded(entry[0])
		if !downloaded && state == entry[9] && similar == entry[10] && activity == entry[8] { continue }
		mut updated := entry.clone()
		if downloaded {
			if text := os.read_file(entry[0]) {
				updated = report_with_contents(entry, text)
			}
		}
		updated[8], updated[9], updated[10] = activity, state, similar
		if updated != entry { updates[i] = updated }
	}
	results <- TuiLoad{kind: .report_states, report_updates: updates, report_revision: revision}
}

const tui_load_count = int(TuiLoadKind.report_states) + 1

struct TuiLoader {
	results chan TuiLoad = chan TuiLoad{cap: tui_load_count}
mut:
	pending []bool = []bool{len: tui_load_count}
	again []bool = []bool{len: tui_load_count}
	started []time.Time = []time.Time{len: tui_load_count}
}

// Coalesce repeated reloads. A workflow may require a fresh snapshot after an
// already running request; discard that old result before starting its successor.
fn (mut loader TuiLoader) request(api Repository, kind TuiLoadKind, fresh bool) {
	i := int(kind)
	if loader.pending[i] {
		loader.again[i] = loader.again[i] || fresh
		return
	}
	loader.pending[i] = true
	loader.started[i] = time.now()
	spawn tui_load(api, kind, loader.results)
}

fn (loader TuiLoader) running(kind TuiLoadKind) bool {
	return loader.pending[int(kind)]
}

fn (loader TuiLoader) seconds(kind TuiLoadKind) i64 {
	return time.since(loader.started[int(kind)]).milliseconds() / 1000
}

fn (mut loader TuiLoader) request_report_states(rows [][]string, revision int) {
	i := int(TuiLoadKind.report_states)
	if loader.pending[i] || rows.len == 0 { return }
	loader.pending[i] = true
	spawn tui_load_report_states(rows.clone(), revision, loader.results)
}

fn (mut loader TuiLoader) poll(api Repository) ?TuiLoad {
	for {
		mut result := TuiLoad{}
		if loader.results.try_pop(mut result) != .success { return none }
		i := int(result.kind)
		if result.partial {
			if loader.again[i] { continue }
			return result
		}
		loader.pending[i] = false
		if loader.again[i] {
			loader.again[i] = false
			loader.request(api, result.kind, false)
			continue
		}
		return result
	}
	return none
}

struct TuiActionResult {
	id string
	key string
	message string
	state string
	source ?gsadv.Source
}

fn tui_close_tracker(api Repository, target gsadv.Source, text string, results chan TuiActionResult) {
	api.close_tracker(target, text) or {
		results <- TuiActionResult{source: target, message: 'error: ' + err.msg().replace('\n', ' ')}
		return
	}
	results <- TuiActionResult{source: target, message: 'Closed ${target.url}', state: 'closed'}
}

fn tui_merge_pr(api Repository, target gsadv.Source, method gsadv.MergeMethod, head string, results chan TuiActionResult) {
	api.merge_pr(target, method, head) or {
		results <- TuiActionResult{source: target, message: 'error: ' + err.msg().replace('\n', ' ')}
		return
	}
	// GitHub lists merged PRs as closed.
	results <- TuiActionResult{source: target, message: 'Merged ${target.url} (${method})',
		state: if api.provider == 'gitlab' { 'merged' } else { 'closed' }}
}

fn mark_tracker_state(mut rows [][]string, url string, state string) bool {
	for mut row in rows {
		if row[0] == url {
			row[3] = state
			return true
		}
	}
	return false
}

fn tui_action(api Repository, k string, id string, results chan TuiActionResult) {
	result := perform_tui_action(api, k, id) or {
		TuiActionResult{id: id, key: k, message: 'error: ' + err.msg().replace('\n', ' ')}
	}
	results <- result
}

fn perform_tui_action(api Repository, k string, id string) !TuiActionResult {
	if k in ['a', 'c'] { return TuiActionResult{id: id, key: k, message: api.request_cve(id)!} }
	action := match k {
		'd' { if api.provider == 'gitlab' { AdvisoryAction.reopen } else { AdvisoryAction.draft } }
		'p' { AdvisoryAction.publish }
		'x' { AdvisoryAction.close }
		else { return error('unknown action: ${k}') }
	}
	state := api.advisory_action(action, id)!
	return TuiActionResult{id: id, key: k, message: 'advisory updated; press s for status', state: state}
}

fn tui_status_load(api Repository, id string, cve bool, results chan string) {
	results <- if cve { api.request_cve(id) or { 'error: ${err}' } } else { api.status(id) or { 'error: ${err}' } }
}

fn tui_details(api Repository, id string, cve bool, detail string) {
	results := chan string{cap: 1}
	spawn tui_status_load(api, id, cve, results)
	mut screen := TuiScreen{}
	for {
		mut text := ''
		if results.try_pop(mut text) == .success {
			tui_dialog(text + if detail == '' { '' } else { '\n\n' + detail })
			return
		}
		w, h := terminal_size()
		screen.draw(['Loading status for ${id}...', 'Esc/Ctrl+C/q: back'], w, h)
		if poll_key(false) in ['\x1b', '\x03', 'q', '\n', '\r'] { return }
	}
}

struct TuiPreviewResult {
	text string
	vf ViewFormat
	err string
}

fn preview_cache_key(view int, entry []string, pr_kind ...PrDocumentKind) string {
	if view !in [0, 1, 2, 3] || entry.len == 0 { return '' }
	if view == 3 {
		kind := pr_kind[0] or { PrDocumentKind.description }
		return '${view}:${entry[0]}:${tracker_entry(entry).revision()}:${kind}'
	}
	updated := if view == 2 { entry[6] or { '' } } else { '' }
	return '${view}:${entry[0]}:${updated}'
}

fn cache_preview(mut cache map[string]TuiPreviewResult, id string, result TuiPreviewResult) {
	if id == '' || result.err != '' { return }
	if cache.len >= 32 { cache.clear() }
	cache[id] = result
}

struct TuiPreview {
	ref string
	title string
	result chan TuiPreviewResult
	seen_row []string
	pr_kind PrDocumentKind
mut:
	doc DocumentView
	cache_key string
	request_after time.Time
	requested bool
	refreshing bool
}

fn tui_entry_id(view int, entry []string) string {
	index := if view == tui_unstaged { 3 } else { 0 }
	return entry[index] or { '' }
}

fn start_preview(view int, entry []string, cache map[string]TuiPreviewResult, pr_kind ...PrDocumentKind) ?TuiPreview {
	min_fields := match view {
		0 { 5 }
		4 { 9 }
		tui_follow_ups { 5 }
		tui_unstaged { 6 }
		tui_agents, tui_failed { 6 }
		else { 3 }
	}
	if entry.len < min_fields || entry[0] == '' { return none }
	ref := tui_entry_id(view, entry)
	title := match view {
		4 { entry[3] }
		tui_unstaged { entry[0] }
		tui_follow_ups { follow_up_title(entry) }
		else { ref }
	}
	result := chan TuiPreviewResult{cap: 1}
	kind := pr_kind[0] or { PrDocumentKind.description }
	mut preview := TuiPreview{ref: ref, title: title, result: result,
		seen_row: if view == 3 { entry.clone() } else { []string{} },
		pr_kind: kind, cache_key: preview_cache_key(view, entry, kind), requested: true}
	if view == 3 && kind == .agent { return preview }
	if view == tui_follow_ups {
		preview.doc.set_text(follow_up_text(entry), .markdown, true)
		return preview
	}
	if view == tui_unstaged {
		text, vf := review_draft_view(entry) or { err.msg(), ViewFormat.plain }
		preview.doc.set_text(text, vf, true)
		return preview
	}
	if view in tui_run_tabs {
		preview.doc.set_text(agent_preview_text(ref), .plain, false)
		return preview
	}
	preview.doc.set_text(if view == 4 && report_offloaded(entry) { 'Downloading report...' } else { 'Loading preview...' }, .plain, false)
	if cached := cache[preview.cache_key] {
		result <- cached
	} else {
		if view == 3 {
			if cached := gsadv.cached_pr_document(ref, kind) {
				vf := pr_document_format(kind)
				if cached.version == tracker_entry(entry).revision() {
					result <- TuiPreviewResult{text: cached.text, vf: vf}
					return preview
				}
				preview.doc.set_text(cached.text, vf, true)
				preview.refreshing = true
			}
		}
		preview.requested = false
		preview.request_after = time.now().add(if view in [0, 2, 3] { 120 * time.millisecond } else { time.Duration(0) })
	}
	return preview
}

fn (preview TuiPreview) due() bool {
	return preview.ref != '' && !preview.requested && time.now() >= preview.request_after
}

fn (mut preview TuiPreview) request(api Repository, view int) {
	if !preview.due() { return }
	preview.requested = true
	if view == 3 {
		spawn load_pr_document(api, preview.seen_row, preview.pr_kind, preview.result)
	} else {
		spawn load_preview(api, view, preview.ref, preview.result)
	}
}

fn pr_document_format(kind PrDocumentKind) ViewFormat {
	return if kind == .diff { .diff } else { .markdown }
}

fn load_pr_document(api Repository, row []string, kind PrDocumentKind, results chan TuiPreviewResult) {
	text := api.pr_document(tracker_entry(row), kind) or {
		results <- TuiPreviewResult{err: err.msg()}
		return
	}
	results <- TuiPreviewResult{text: text, vf: pr_document_format(kind)}
}

fn tui_pr_diff(api Repository, row []string) !TuiPreviewResult {
	cached := gsadv.cached_pr_document(row[0], .diff) or { PrDocument{} }
	if cached.version == tracker_entry(row).revision() {
		return TuiPreviewResult{text: cached.text, vf: .diff}
	}
	results := chan TuiPreviewResult{cap: 1}
	spawn load_pr_document(api, row, .diff, results)
	return wait_for_pr_diff(row[1], results, cached)
}

fn wait_for_pr_diff(number string, results chan TuiPreviewResult, cached PrDocument) !TuiPreviewResult {
	mut screen := TuiScreen{}
	for {
		mut result := TuiPreviewResult{}
		if results.try_pop(mut result) == .success {
			if result.err == '' { return result }
			if cached.version != '' { return TuiPreviewResult{text: cached.text, vf: .diff, err: result.err} }
			return error(result.err)
		}
		w, h := terminal_size()
		screen.draw(['Loading diff for #${number}...', 'Esc/Ctrl+C/q: back'], w, h)
		if poll_key(false) in ['\x1b', '\x03', 'q'] { break }
	}
	return error_with_code('Diff view cancelled', 130)
}

fn tui_download_report(api Repository, entry []string) ![]string {
	results := chan TuiPreviewResult{cap: 1}
	spawn load_preview(api, 4, entry[0], results)
	mut screen := TuiScreen{}
	for {
		mut result := TuiPreviewResult{}
		if results.try_pop(mut result) == .success {
			if result.err != '' { return error(result.err.replace('\n', ' ')) }
			return report_with_contents(entry, result.text)
		}
		w, h := terminal_size()
		screen.draw(['Downloading ${entry[3]}...', 'Esc/Ctrl+C/q: cancel'], w, h)
		if poll_key(false) in ['\x1b', '\x03', 'q'] { return error('Report download cancelled') }
	}
	return error('Report download cancelled')
}

fn load_preview(api Repository, view int, ref string, result chan TuiPreviewResult) {
	text, vf := read_preview(api, view, ref) or {
		result <- TuiPreviewResult{err: err.msg()}
		return
	}
	result <- TuiPreviewResult{text: text, vf: vf}
}

fn read_preview(api Repository, view int, ref string) !(string, ViewFormat) {
	match view {
		0 { return api.advisory_document(ref)!, .advisory }
		1 { return gsadv.local_commit_text(ref)!, .diff }
		3 { return api.pr_diff(ref)!, .diff }
		4 { return os.read_file(ref)!, .markdown }
		else { return api.source_text(api.source(ref)!, false)!, .markdown }
	}
}

fn (mut preview TuiPreview) poll(mut cache map[string]TuiPreviewResult) bool {
	mut result := TuiPreviewResult{}
	if preview.result.try_pop(mut result) != .success { return false }
	if result.err != '' {
		if preview.refreshing {
			preview.doc.status = 'Preview refresh failed · showing cached ${preview.pr_kind}'
			preview.requested = false
			preview.request_after = time.now().add(time.minute)
		} else {
			preview.doc.set_text('Could not load preview\n${result.err}', .plain, false)
		}
		return false
	}
	anchor := preview.doc.anchor
	preview.doc.set_text(result.text, result.vf, true)
	if preview.refreshing {
		preview.doc.anchor = anchor
		preview.doc.status = ''
		preview.refreshing = false
	}
	// PR/MR comments use the disk cache so a post can invalidate the saved snapshot.
	if preview.seen_row.len == 0 || preview.pr_kind != .comments { cache_preview(mut cache, preview.cache_key, result) }
	return true
}

struct TuiRow {
	normal string
	selected string
}

fn tui_states(api Repository, view int) []string {
	if view == 0 { return api.states() }
	if view in [1, tui_unstaged] { return ['all'] }
	if view == 4 { return report_states }
	if view == tui_follow_ups { return ['all', 'open', 'fixed'] }
	if view == tui_failed { return ['all', ...tui_failed_states] }
	if view == tui_agents { return ['all', 'starting', 'running', 'interrupting', 'completed', 'failed', 'interrupted', 'lost', 'active'] }
	return api.tracker_states(if view == 3 { .pulls } else { .issues })
}

struct TuiListEntry {
	index int = -1
	tag string
}

// Search/link work is tied to data changes. Row formatting is lazy and cached at
// the current width, including the selected variant, so movement only paints it.
struct TuiList {
mut:
	view int
	work []WorkItem
	sort_mode string
	order []int
	links []int
	search []string
	marks []Mark
	unread []int
	matches []int
	visible []int
	tags []CommitTag
	rows []TuiListEntry
	positions []int
	formatted map[int]TuiRow
	width int
	query string
	filter_url string
	filter_project string
	reveal string
	state string
	state_column int
	filtered bool
}

fn (list TuiList) selected_id(entries [][]string, pos int) string {
	index := list.visible[pos] or { return '' }
	entry := entries[index] or { return '' }
	return tui_entry_id(list.view, entry)
}

fn (mut list TuiList) rebuild(entries [][]string, advs [][]string, links TuiLinks, view int) {
	list.view = view
	list.state_column = match view {
		2, 3 { 3 }
		tui_follow_ups, tui_unstaged { -1 }
		else { 1 }
	}
	list.links = []int{len: entries.len, init: -1}
	list.search = []string{len: entries.len}
	list.marks = []Mark{len: entries.len}
	for i, entry in entries {
		linked := match view {
			0 { i }
			1 { links.find(entry[0] or { '' }, entry[4] or { '' }) }
			4, tui_follow_ups, tui_unstaged, tui_agents, tui_failed { -1 }
			else { links.find(entry[0] or { '' }) }
		}
		list.links[i] = linked
		list.search[i] = (entry.join(' ') + if view != 0 && linked >= 0 { ' ' + advs[linked][0] } else { '' }).to_lower()
	}
	list.formatted.clear()
	list.filtered = false
}

fn mark_key(entry []string, view int) string {
	if entry.len == 0 || (view == 4 && report_offloaded(entry)) { return '' }
	return if view == 4 && entry.len >= 9 { gsadv.invalid_key('report:' + entry[3]) } else { gsadv.invalid_key(entry[0]) }
}

fn (mut list TuiList) mark(entries [][]string, marks map[string]Mark, view int) {
	for i, entry in entries {
		mark := gsadv.mark_for(marks, mark_key(entry, view)) or { Mark{} }
		list.marks[i] = mark
		if mark.kind != '' { list.search[i] += ' ${mark.kind} ${mark.reason.to_lower()}' }
	}
	list.formatted.clear()
	list.filtered = false
}

fn (mut list TuiList) mark_unread(entries [][]string, seen map[string]Seen) {
	list.unread = entries.map(gsadv.unread(tracker_entry(it), seen))
	list.formatted.clear()
}

fn (mut list TuiList) filter(entries [][]string, query string, state string, source_urls ...string) {
	filter_url := source_urls[0] or { '' }
	project := source_urls[1] or { '' }
	reveal := source_urls[2] or { '' }
	if list.filtered && list.query == query && list.state == state && list.filter_url == filter_url
		&& list.filter_project == project && list.reveal == reveal { return }
	list.query, list.state = query, state
	list.filter_url, list.filter_project, list.reveal = filter_url, project, reveal
	list.matches = []int{}
	mut pinned, mut rest, mut ignored := []int{}, []int{}, []int{}
	needle := query.to_lower()
	keys := work_filter(needle, list.view)
	remote := project.all_before('\n').to_lower()
	local := project.all_after_first('\n')
	for pos in 0 .. list.search.len {
		i := list.order[pos] or { pos }
		if list.view == tui_failed && entries[i][1] !in tui_failed_states { continue }
		if project != '' && !agent_project_matches(entries[i][4] or { '' }, remote, local) { continue }
		if reveal != '' && (entries[i][0] or { '' }) == reveal {
			list.matches << i
			rest << i
			continue
		}
		if filter_url != '' && (entries[i][0] or { '' }) != filter_url { continue }
		if keys.len > 0 && list.work.len > 0 {
			if !keys.all(it in list.work[i].filters) { continue }
		} else if needle != '' && !list.search[i].contains(needle) {
			continue
		}
		list.matches << i
		item_state := if list.state_column == -1 {
			if list.marks[i].kind == 'fixed' { 'fixed' } else { 'open' }
		} else {
			entries[i][list.state_column] or { '' }
		}
		if state == 'all' || item_state == state || (state == 'active' && item_state in ['starting', 'running', 'interrupting']) {
			// Pinned items lead the list and ignored items trail it.
			match list.marks[i].kind {
				'pin' { pinned << i }
				'ignore' { ignored << i }
				else { rest << i }
			}
		}
	}
	list.visible = []int{cap: pinned.len + rest.len + ignored.len}
	list.visible << pinned
	list.visible << rest
	list.visible << ignored
	// Selection indexes only items. Place separators in the history section
	// of the display, before the next visible commit in Git order.
	list.rows = []TuiListEntry{cap: list.visible.len + list.tags.len}
	list.positions = []int{cap: list.visible.len}
	mut tag := 0
	for i, index in list.visible {
		if i >= pinned.len && i < pinned.len + rest.len {
			for tag < list.tags.len && list.tags[tag].before <= index {
				list.rows << TuiListEntry{tag: list.tags[tag].names}
				tag++
			}
		}
		list.positions << list.rows.len
		list.rows << TuiListEntry{index: index}
	}
	list.filtered = true
}

fn (mut list TuiList) line(index int, entries [][]string, advs [][]string, view int, width int, selected bool, badges ...TuiRowBadges) string {
	if list.width != width {
		list.formatted.clear()
		list.width = width
	}
	if index !in list.formatted {
		linked := list.links[index]
		a := if linked >= 0 { advs[linked] } else { []string{} }
		kind := list.marks[index].kind
		line := match view {
			0 { row(entries[index], width) }
			1 { commit_row(entries[index], a, width) }
			4 { report_row(entries[index], width, kind == 'invalid') }
			tui_follow_ups { follow_up_row(entries[index], width) }
			tui_unstaged { entries[index][0] + '  ' + entries[index][1].all_before('\n') }
			tui_agents, tui_failed { agent_tui_row(entries[index]) }
			else { issue_row(entries[index], a, width, list.unread[index] or { 0 }, false, ...badges) }
		}
		dated := if list.sort_mode == 'recent' && width >= 60 {
			'${tui_accent(table_cell(list.work[index].recent, 16), '36')} ${line}'
		} else { line }
		normal := marked_row(if kind == 'ignore' { term.dim(term.strip_ansi(dated)) } else { dated }, mark_symbol(kind), width)
		list.formatted[index] = TuiRow{normal, tui_selection(normal)}
	}
	line := list.formatted[index]
	return if selected { line.selected } else { line.normal }
}

fn tui_locate_source(target string, entries [][][]string, visible [][]int) ?(int, int) {
	for view in [0, 1, 2, 3, 4, tui_follow_ups] {
		for i, index in visible[view] {
			entry := entries[view][index]
			source_id := entry[0] or { '' }
			if view == tui_follow_ups && '${entry[1]}#item=${entry[4]}' == target { return view, i }
			if source_id == target || (view in [0, 1, 2, 3] && source_id.to_lower() == target.to_lower()) {
				return view, i
			}
		}
	}
	return none
}
