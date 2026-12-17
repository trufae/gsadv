module gsadv

import json2

fn test_gitlab_disclosure_roundtrip_and_unstructured_reports() ! {
	// GitLab sends JSON null for absent descriptions and lifecycle timestamps.
	nullable := json2.decode[GitLabIssue]('{"iid":1,"title":"Empty report","description":null,"closed_at":null,"merged_at":null,"merge_commit_sha":null}')!
	assert nullable.description == '' && nullable.closed_at == '' && nullable.merged_at == ''
	a := parse_advisory('summary: Bounds check\nseverity: high\ncvss: \ncwe: CWE-125\ncredits: alice:finder\npackage: parser\necosystem: other\naffected: < 2\npatched: 2\n---\nDetails with a code block:\n```c\nfoo();\n```\n\nCVE-2026-12345\n')!
	issue := GitLabIssue{iid: 42, title: a.summary, description: gitlab_description(a)}
	assert advisory_changes(a, gitlab_issue_advisory(issue)!) == []string{}
	assert gitlab_cves(issue) == 'CVE-2026-12345'
	assert gitlab_cves(GitLabIssue{description: 'CVE-2026-12345 CVE-2026-12345 CVE-2025-123456'}) == 'CVE-2026-12345,CVE-2025-123456'
	assert gitlab_cves(GitLabIssue{}) == '-'
	raw := GitLabIssue{title: 'Existing issue', description: 'Original report\n\n# Details\nText'}
	assert gitlab_issue_advisory(raw)!.description == raw.description
	assert gitlab_issue_advisory(raw)!.summary == raw.title
	if _ := gitlab_issue_advisory(GitLabIssue{description: gitlab_advisory_marker + 'broken'}) { assert false }
	assert gitlab_iid('GL-123')! == '123'
	for id in ['GL-0', 'GL-../1', 'GHSA-foo', 'GL-nope'] {
		if _ := gitlab_iid(id) { assert false, id }
	}
}

fn test_gitlab_payload_confidentiality_and_supported_actions() ! {
	payload := json2.encode(GitLabCreate{title: 'Test', description: 'Report', labels: 'security-advisory'})
	assert payload.contains('"confidential":true')
	edit := json2.encode(GitLabEdit{'Title', 'Body'})
	assert !edit.contains('confidential') && !edit.contains('labels') && !edit.contains('state')
	api := Repository{provider: 'gitlab', repo: 'group/repo', host: 'gitlab.com'}
	assert api.states() == ['all', 'opened', 'closed']
	for state in ['draft', 'published'] {
		if _ := api.forge().set_state('GL-1', state) { assert false, 'unsupported transition reached API' }
	}
	assert GitLab{api}.project() == 'projects/group%2Frepo'
	assert GitLab{Repository{repo: 'group/sub/repo'}}.project() == 'projects/group%2Fsub%2Frepo'
}
