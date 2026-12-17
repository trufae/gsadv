module main

import gsadv { EditSession, Repository }
import json2
import os
import crypto.sha256

fn test_provider_identity_in_saved_sessions_and_local_tags() ! {
	api := Repository{provider: 'gitlab', repo: 'group/sub/repo', host: 'code.example'}
	dir := gsadv.start_edit(api, 'GL-7', 'review', 'original', 'prompt')!
	defer { os.rmdir_all(dir) or {} }
	session := json2.decode[EditSession](os.read_file(os.join_path(dir, 'session.json'))!)!
	assert session.provider == 'gitlab' && session.host == 'code.example'
	assert session.repo == api.repo && session.id == 'GL-7'
	old := json2.decode[EditSession]('{"repo":"owner/repo","id":"GHSA-test","kind":"edit"}')!
	assert old.provider == 'github'
	assert api.invalid_target('GL-7')! == api.invalid_target('https://code.example/group/sub/repo/-/issues/7')!
	assert api.state_path('invalid', '') != Repository{repo: api.repo, host: api.host}.state_path('invalid', '')
	github := Repository{repo: 'owner/repo'}
	assert os.file_name(github.state_path('cve-requests', 'GHSA-test')) == sha256.hexhash('github.com\nowner/repo\nghsa-test')
}

fn test_gitlab_action_labels() ! {
	api := gsadv.repository_location('group/repo', 'gitlab', '')!
	assert advisory_actions(api, ['GL-1', 'opened', '-', '', 'Title']) == ['c CVE request instructions', 'x close issue']
	assert advisory_actions(api, ['GL-1', 'closed', '-', '', 'Title']) == ['c CVE request instructions', 'd reopen issue']
	assert reply_instructions(api).contains('Use glab')
	assert !reply_instructions(api).contains('GitHub')
	advisory := ['GL-1', 'opened', '-', '', 'Title']
	choices := tui_actions(api, TuiActionContext{id: advisory[0], lifecycle: advisory_actions(api, advisory), selected: advisory})
	assert !choices.any(it.key in ['p', 'C'])
	assert choices.any(it.key == 'c' && it.label == 'CVE request instructions')
	assert choices.any(it.key == ',' && it.label == 'settings')
}
