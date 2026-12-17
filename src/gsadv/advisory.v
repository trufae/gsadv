module gsadv

const states = ['all', 'triage', 'draft', 'published', 'closed']

pub fn advisory_template(name string) string {
	return '# Fill in the fields and sections below, or paste a complete advisory in this format.
# Save and close to create a draft; leave unchanged or empty the file to cancel.
# severity: low, medium, high or critical. A CVSS:3.1/... vector overrides severity.
# cwe: CWE-nnn, ...; credits: login:finder, login:reporter, login:remediation_developer
summary:
severity:
cvss:
cwe:
credits:
package: ${name}
ecosystem: other
affected:
patched:
---
## Impact

<Who is affected, attack preconditions, impact and its limits.>

## Details

<Root cause, affected functions and when the vulnerable code was introduced.>

## Proof of concept

<Reproduction steps, input or commands, and observed results.>

## Patches

<Fix commits and the first patched release, or explain what is unknown.>

## Workarounds

<Available mitigations, or state that none are known.>

## References

<Links to the report, fix, related advisories and any assigned CVE.>

## Acknowledgements

<Verified finder, reporter, fix author and tool attribution.>
'
}

pub struct Package {
pub:
	ecosystem string
	name      string
}

pub struct Vulnerability {
pub mut:
	package                  Package
	vulnerable_version_range string @[omitempty]
	patched_versions         string @[omitempty]
}

pub struct Credit {
pub:
	login string
	typ   string @[json: 'type']
}

pub struct CreditRole {
pub:
	typ         string
	description string
}

// GitHub repository advisory credit types. Keep their API spellings in one place.
pub const credit_roles = [
	CreditRole{'finder', 'Discovered the vulnerability'},
	CreditRole{'reporter', 'Reported the vulnerability'},
	CreditRole{'analyst', 'Analyzed or documented the vulnerability'},
	CreditRole{'coordinator', 'Coordinated disclosure and response'},
	CreditRole{'remediation_developer', 'Developed the fix'},
	CreditRole{'remediation_reviewer', 'Reviewed the fix'},
	CreditRole{'remediation_verifier', 'Verified that the fix works'},
	CreditRole{'tool', 'Tool used to discover or investigate the bug'},
	CreditRole{'sponsor', 'Supported or funded the work'},
	CreditRole{'other', 'Another contribution'},
]

pub fn credit_description(typ string) string {
	for role in credit_roles {
		if role.typ == typ { return role.description }
	}
	return 'Unknown role: ${typ}'
}

// A person can hold several roles, but each login/role pair must be unique.
pub fn change_credit(credits []Credit, index int, input Credit) ![]Credit {
	login := input.login.trim_space().trim_string_left('@')
	name := login.trim_string_right('[bot]')
	if name == '' || !name.bytes().all(it.is_alnum() || it == `-`) {
		return error('enter a GitHub username, optionally starting with @')
	}
	if !credit_roles.any(it.typ == input.typ) {
		return error('choose a credit role from the list')
	}
	if index < -1 || index >= credits.len {
		return error('no credit selected')
	}
	for i, item in credits {
		if i != index && item.login.to_lower() == login.to_lower() && item.typ == input.typ {
			return error('@${login} already has the ${input.typ} credit')
		}
	}
	mut result := credits.clone()
	value := Credit{login, input.typ}
	if index == -1 { result << value } else { result[index] = value }
	return result
}

pub struct Advisory {
pub mut:
	summary            string
	description        string
	severity           string @[omitempty]
	cvss_vector_string string @[omitempty]
	cwe_ids            []string
	credits            []Credit
	vulnerabilities    []Vulnerability
}

fn csv(s string) []string {
	return s.split(',').map(it.trim_space()).filter(it != '')
}

// Compare editable values, ignoring the order of sets and GitHub username casing.
pub fn advisory_changes(a Advisory, b Advisory) []string {
	mut fields := []string{}
	if a.summary != b.summary { fields << 'summary' }
	if a.description != b.description { fields << 'description' }
	if a.severity != b.severity { fields << 'severity' }
	if a.cvss_vector_string != b.cvss_vector_string { fields << 'cvss' }
	if a.cwe_ids.sorted() != b.cwe_ids.sorted() { fields << 'cwe' }
	if a.credits.map(it.login.to_lower() + ':' + it.typ).sorted()
		!= b.credits.map(it.login.to_lower() + ':' + it.typ).sorted() {
		fields << 'credits'
	}
	if a.vulnerabilities.map(it.str()).sorted() != b.vulnerabilities.map(it.str()).sorted() {
		fields << 'vulnerabilities'
	}
	return fields
}

pub fn parse_advisory(text string) !Advisory {
	sep := text.index('\n---\n') or { return error('missing --- separator') }
	mut a := Advisory{
		description: text[sep + 5..].trim_space().trim_string_right('```').trim_space()
	}
	for line in text[..sep].split_into_lines() {
		l := line.trim_space()
		if l == '' || l.starts_with('#') {
			continue
		}
		k := l.all_before(':').trim_space()
		v := l.all_after_first(':').trim_space()
		if k in ['ecosystem', 'affected', 'patched', 'functions'] && a.vulnerabilities.len == 0 {
			return error('${k}: must follow a package: line')
		}
		mut last := if a.vulnerabilities.len > 0 {
			&a.vulnerabilities[a.vulnerabilities.len - 1]
		} else {
			unsafe { nil }
		}
		match k {
			'summary' { a.summary = v }
			'severity' { a.severity = v }
			'cvss' { a.cvss_vector_string = v }
			'cwe' { a.cwe_ids = csv(v) }
			'credits' {
				a.credits = csv(v).map(Credit{it.all_before(':'), if it.contains(':') {
					it.all_after_first(':')
				} else {
					'finder'
				}})
			}
			'package' { a.vulnerabilities << Vulnerability{ package: Package{'other', v} } }
			'ecosystem' { last.package = Package{v, last.package.name} }
			'affected' { last.vulnerable_version_range = v }
			'patched' { last.patched_versions = v }
			'functions' {
				// GitHub accepts vulnerable_functions but never stores them.
				if v != '' {
					return error('functions: GitHub does not store vulnerable functions; name them in the description')
				}
			}
			else { return error('unknown field: ${k}') }
		}
	}
	if a.summary == '' || a.description == '' {
		return error('summary and description are required')
	}
	if a.cvss_vector_string != '' {
		a.severity = '' // github rejects both
	}
	return a
}

// URL references link issues/PRs. Commit SHAs take precedence over finding IDs.
// Build once per advisory snapshot, so list navigation never scans descriptions.
pub struct AdvisoryLinks {
mut:
	references map[string][]int
}

pub fn advisory_links(items []AdvisorySummary) AdvisoryLinks {
	mut links := AdvisoryLinks{}
	for i, item in items {
		links.add(i, item.references, item.urls)
	}
	return links
}

pub fn (mut links AdvisoryLinks) add(index int, references []string, urls []string) {
	for reference in references {
		if reference != '' && index !in links.references[reference] { links.references[reference] << index }
	}
	for url in urls {
		key := url.to_lower()
		if key != '' && index !in links.references[key] { links.references[key] << index }
	}
}

// matches returns all matching indices, with SHA matches before finding-only matches.
pub fn (links AdvisoryLinks) matches(input string, finding string) []int {
	if input.starts_with('https://') { return links.references[input.to_lower()] }
	mut result := []int{}
	for end in 1 .. input.len + 1 {
		if refs := links.references[input[..end]] {
			for i in refs {
				if i !in result { result << i }
			}
		}
	}
	if result.len > 1 { result.sort() }
	for i in links.references[finding] {
		if i !in result { result << i }
	}
	return result
}

pub fn (links AdvisoryLinks) find(input string, findings ...string) int {
	return links.matches(input, findings[0] or { '' })[0] or { -1 }
}

pub fn advisory_text(a Advisory) string {
	mut text := 'summary: ${a.summary}\nseverity: ${a.severity}\ncvss: ${a.cvss_vector_string}\ncwe: ${a.cwe_ids.join(', ')}\ncredits: ' +
		a.credits.map('${it.login}:${it.typ}').join(', ') + '\n'
	for v in a.vulnerabilities {
		text += 'package: ${v.package.name}\necosystem: ${v.package.ecosystem}\naffected: ${v.vulnerable_version_range}\npatched: ${v.patched_versions}\n'
	}
	return text + '---\n' + a.description
}
