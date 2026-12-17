module gsadv

import os
import net.urllib
import time

@[noinit]
pub struct Source {
pub:
	repo string
	kind string // commit, issues, pull or merge_requests
	ref  string
	url  string
	provider string = 'github'
	host string = 'github.com'
}

pub enum SourceField {
	title
	description
}

pub fn (s Source) label() string {
	return if s.url == '' { 'local commit ${s.ref}' } else { s.url }
}

fn source_comment_heading(author string, created_at string) string {
	created := time.parse_rfc3339(created_at) or { return '### @${author}' }
	return '### ${time.unix(created.unix()).format_ss()} @${author}'
}

// Compatibility helper for callers that only supply a GitHub repository path.
pub fn source(repo string, input string) !Source {
	if repo == '' && input.contains('://') {
		return source_url(input, 'github', 'github.com')
	}
	return Repository{repo: repo}.source(input)
}

fn source_url(input string, provider string, host string) !Source {
	u := urllib.parse(input)!
	if u.scheme != 'https' { return error('expected an HTTPS source URL') }
	parts := u.path.trim('/').split('/')
	if parts.len < 4 { return error('expected a commit, issue or pull/merge request URL') }
	is_gitlab := parts.len >= 5 && parts[parts.len - 3] == '-'
	// GitLab now links issues as /-/work_items/<iid>; the REST API still serves them as issues.
	kind := if is_gitlab && parts[parts.len - 2] == 'work_items' { 'issues' } else { parts[parts.len - 2] }
	ref := parts.last()
	if (is_gitlab && kind !in ['commit', 'issues', 'merge_requests'])
		|| (!is_gitlab && kind !in ['commit', 'issues', 'pull']) {
		return error('unsupported source URL')
	}
	end := parts.len - if is_gitlab { 3 } else { 2 }
	// Keep credentials in this validation URL so repository_location rejects them.
	base := input.all_before('?').all_before('#').trim_right('/')
	path := base[..base.len - (parts[end..].join('/').len + 1)]
	location := repository_location(path, provider, host)!
	if is_gitlab != (location.provider == 'gitlab') { return error('source URL does not match provider') }
	if ref == '' || (kind == 'commit' && !ref.bytes().all(it.is_hex_digit()))
		|| (kind != 'commit' && (!ref.bytes().all(it.is_digit()) || ref.u64() == 0)) {
		return error('invalid commit or issue/MR number in URL')
	}
	return Source{repo: location.repo, kind: kind, ref: ref,
		url: location.url() + if is_gitlab { '/-/' } else { '/' } + '${kind}/${ref}',
		provider: location.provider, host: location.host}
}

pub fn (api Repository) source(input string) !Source {
	if input.contains('://') {
		s := source_url(input, api.provider, api.host)!
		if api.repo != '' && s.repo.to_lower() != api.repo.to_lower() {
			return error('URL repository ${s.repo} does not match ${api.repo}')
		}
		return s
	}
	if input == '' || input.contains_any('?#') { return error('expected a commit or issue/MR URL') }
	return Source{repo: api.repo, kind: 'commit', ref: input,
		url: api.url() + if api.provider == 'gitlab' { '/-/commit/' } else { '/commit/' } + input,
		provider: api.provider, host: api.host}
}

pub fn is_full_commit_sha(sha string) bool {
	return sha.len in [40, 64] && sha.bytes().all(it.is_hex_digit())
}

pub fn local_commit_sha(ref string) ?string {
	resolved := os.exec(['git', 'rev-parse', '--verify', '--end-of-options', '${ref}^{commit}'])
	if resolved.exit_code != 0 { return none }
	for line in resolved.output.split_into_lines() {
		if is_full_commit_sha(line) { return line }
	}
	return none
}

pub fn local_commit_text(sha string) !string {
	show := os.exec(['git', '--no-pager', 'show', '--no-color', '--no-relative',
		'--diff-merges=first-parent', sha, '--'])
	if show.exit_code != 0 {
		message := show.output.trim_space()
		return error(if message == '' { 'Could not read commit ${sha}' } else { message })
	}
	return show.output
}

pub fn local_commit_source(input string) ?Source {
	if input == '' || input.contains('://') { return none }
	sha := local_commit_sha(input) or { return none }
	return Source{kind: 'commit', ref: sha}
}

pub fn local_commit_evidence(sha string) !string {
	return diff_evidence(local_commit_text(sha)!)
}

fn diff_evidence(patch string) string {
	if patch.len <= 200000 { return patch }
	return patch[..200000] + '\n[Diff truncated by gsadv; inspect the commit locally.]\n'
}

pub fn (api Repository) source_with_patch(input string) !(Source, string) {
	if commit := local_commit_source(input) {
		return commit, local_commit_evidence(commit.ref)!
	}
	s := api.source(input)!
	return s, api.source_text(s, true)!
}

// Commit subject regex for git log; empty lists all commits.
pub fn commit_grep() string {
	return project_setting('grep')
}

pub struct Commit {
pub:
	sha string
	date string
	subject string
	advisory_path string
	finding_id string
	author string
}

// commits uses the configured grep for the current checkout.
pub fn commits() ![]Commit {
	return matching_commits(commit_grep())
}

pub fn matching_commits(grep string) ![]Commit {
	// Frame both ends of each record so diagnostics before a commit stay separate.
	// Use a unit separator so tabs in names and subjects stay in their fields.
	mut args := ['git', 'log', '-z', '-n', '2000', '--format=%x00%H%x1f%as%x1f%an%x1f%s%x1f%b']
	if grep != '' { args << ['-E', '--grep=${grep}'] }
	r := os.exec(args)
	if r.exit_code != 0 {
		return error(r.output.trim_space())
	}
	mut findings := map[string]string{}
	mut indexed := false
	mut rows := []Commit{}
	for entry in r.output.split('\x00') {
		f := entry.trim_left('\n').split_nth('\x1f', 5)
		if f.len != 5 || !is_full_commit_sha(f[0]) { continue }
		id := ant_id(f[3] + '\n' + f[4])
		if id != '' && !indexed {
			finding_dirs(reports_base(), mut findings)
			indexed = true
		}
		path := os.join_path(findings[id] or { '' }, 'ADVISORY.md')
		rows << Commit{
			sha: f[0]
			date: f[1]
			author: f[2]
			subject: f[3]
			advisory_path: if id in findings && os.is_file(path) { path } else { '' }
			finding_id: id
		}
	}
	return rows
}

pub struct CommitTag {
pub:
	before int
	names string
}

// Locate tags in the same HEAD walk, including tags on commits hidden by grep.
pub fn commit_tags(rows []Commit, filtered bool) []CommitTag {
	if rows.len == 0 { return [] }
	refs := os.exec(['git', 'show-ref', '--tags', '--dereference'])
	if refs.exit_code != 0 { return [] }
	mut names := map[string][]string{}
	for line in refs.output.split_into_lines() {
		sha, ref := line.all_before(' '), line.all_after(' ')
		if ref.starts_with('refs/tags/') {
			names[sha] << ref['refs/tags/'.len..].trim_string_right('^{}')
		}
	}
	history := if filtered {
		walk := os.exec(['git', 'rev-list', 'HEAD', '--'])
		if walk.exit_code != 0 { return [] }
		walk.output.split_into_lines()
	} else {
		rows.map(it.sha)
	}
	mut tags := []CommitTag{}
	mut next := 0
	for sha in history {
		if labels := names[sha] {
			tags << CommitTag{before: next, names: labels.join(', ')}
		}
		if sha == rows[next].sha {
			next++
			if next == rows.len { return tags }
		}
	}
	// HEAD may have changed between the two walks.
	return []
}

// Porcelain -z keeps filenames opaque, including newlines and rename sources.
pub fn git_changes(porcelain string) string {
	mut staged, unstaged, untracked, conflicted := false, false, false, false
	mut rename_source := false
	for entry in porcelain.split('\x00') {
		if rename_source {
			rename_source = false
			continue
		}
		if entry.len < 3 { continue }
		xy := entry[..2]
		if xy == '??' {
			untracked = true
		} else if xy in ['DD', 'AU', 'UD', 'UA', 'DU', 'AA', 'UU'] {
			conflicted = true
		} else if xy != '!!' {
			staged = staged || entry[0] != ` `
			unstaged = unstaged || entry[1] != ` `
			rename_source = entry[0] in [`R`, `C`] || entry[1] in [`R`, `C`]
		}
	}
	mut changes := []string{}
	if conflicted { changes << 'conflicts' }
	if unstaged { changes << 'unstaged' }
	if staged { changes << 'staged' }
	if untracked { changes << 'untracked' }
	return if changes.len == 0 { 'clean' } else { changes.join(', ') }
}

// This describes the cwd checkout, which may differ from an explicit -r repo.
pub fn local_git_status() string {
	status := os.exec(['git', '--no-optional-locks', 'status', '--porcelain=v1', '-z',
		'--untracked-files=normal', '--ignore-submodules=none'])
	if status.exit_code != 0 { return 'unavailable' }
	changes := git_changes(status.output)
	latest := os.exec(['git', 'log', '-1', '--format=%h%x09%s', '--no-show-signature'])
	if latest.exit_code != 0 { return 'HEAD unavailable | ${changes}' }
	parts := latest.output.trim_space().split('\t')
	return '${parts[0]} | ${changes}' + if parts.len > 1 { ' | ' + parts[1..].join(' ') } else { '' }
}

// Rough display-only ratings from tagged fix subjects, strongest match first.
pub fn commit_severity(subject string) string {
	message := subject.to_lower().replace('##crash', '').replace('##security', '')
		.replace('##vulnerability', '').replace('##vuln', '').replace('##sandbox', '')
	text := ' ' + message.bytes().map(if it.is_alnum() { it } else { u8(` `) }).bytestr()
		.fields().join(' ') + ' '
	for severity in ['critical', 'high', 'medium', 'low'] {
		keywords := match severity {
			'critical' {
				['rce', 'remote code execution', 'arbitrary code execution', 'command injection',
					'cmdinj', 'shell injection', 'script injection', 'sandbox escape', 'sandbox bypass']
			}
			'high' {
				['uaf', 'use after free', 'double free', 'type confusion', 'type confussion',
					'format string', 'heap overflow', 'stack overflow', 'buffer overflow',
					'oobwrite', 'oob write', 'out of bounds write', 'memory corruption', 'arbitrary write']
			}
			'medium' {
				['oobread', 'oob read', 'out of bounds read', 'overread', 'over read', 'underread',
					'under read', 'invalid read', 'invalid memory read', 'integer overflow', 'int overflow',
					'intovf', 'wraparound', 'memory disclosure', 'uninitialized memory', 'memory exhaustion',
					'excessive memory', 'exhaust memory', 'stack exhaustion', 'exhaust the stack',
					'infinite loop', 'infinite recursion', 'unbounded recursion', 'unbound recursion',
					'nesting depth', 'hang', 'hanging', 'division by zero', 'divisions by zero', 'divby0',
					'zipbomb', 'xzbomb', 'decompression bomb', 'denial of service', 'dos']
			}
			else { ['null', 'nullptr', 'segfault', 'crash', 'leak', 'assertion'] }
		}
		if keywords.any(text.contains(' ${it} ') || text.contains(' ${it}s ')) {
			return severity
		}
	}
	return ''
}

// A frontend can hold sources from several projects at once. Never send
// another project's issue number to the selected repository.
fn (api Repository) check_source(s Source, discussion bool) ! {
	if s.provider != api.provider || s.host != api.host || s.repo.to_lower() != api.repo.to_lower() {
		return error('source does not belong to ${api.url()}')
	}
	if discussion && s.kind == 'commit' { return error('expected an issue or PR/MR URL') }
}
