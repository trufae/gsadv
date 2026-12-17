module gsadv

import time

fn test_fixed_versions_require_release_evidence() {
	releases := {'v1.2.0': 'released', '2.0': 'draft', 'v3.0-rc1': 'prerelease',
		'4.0': 'upcoming', 'project-5': 'released'}
	for patched in ['1.2.0', 'v1.2.0', 'V1.2.0', ' 1.2.0 '] {
		assert fixed_release_state(patched, releases, true) == 'released'
	}
	assert fixed_release_state('v2.0', releases, true) == 'draft'
	assert fixed_release_state('3.0-rc1', releases, true) == 'prerelease'
	assert fixed_release_state('4.0', releases, true) == 'upcoming'
	assert fixed_release_state('project-5', releases, true) == 'released'
	assert fixed_release_state('1.1.0', releases, true) == 'no release'
	assert fixed_release_state('1.2.0', {}, true) == 'no release'
	assert fixed_release_state('1.2.0', releases, false) == 'unknown'
	for patched in ['', '-', 'unknown', '>= 1.2.0', '1.2.0, 2.0', 'master', 'none'] {
		assert fixed_release_state(patched, releases, true) == 'unknown'
	}
	status, detail := fixed_release_summary('1.2.0; 2.0; 1.2.0', releases, '')
	assert status == 'mixed'
	assert detail == '1.2.0 (released); 2.0 (draft)'
	failed, reason := fixed_release_summary('1.2.0; 2.0', releases, 'HTTP 403\nDenied')
	assert failed == 'unknown'
	assert reason.contains('1.2.0 (unknown)') && reason.contains('HTTP 403 Denied')
}

fn test_gitlab_future_releases_are_not_released() ! {
	now := time.parse_rfc3339('2026-01-01T00:00:00Z')!
	assert gitlab_release_state(GitLabRelease{released_at: '2025-12-31T23:59:59Z'}, now) == 'released'
	assert gitlab_release_state(GitLabRelease{released_at: '2026-01-01T00:00:00Z'}, now) == 'released'
	assert gitlab_release_state(GitLabRelease{released_at: '2026-01-01T00:00:01Z'}, now) == 'upcoming'
	assert gitlab_release_state(GitLabRelease{upcoming_release: true}, now) == 'upcoming'
	assert gitlab_release_state(GitLabRelease{}, now) == 'unknown'
}
