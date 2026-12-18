module gsadv

import os
import json2

pub struct AgentIsolation {
pub:
	kind string
	box string
	project string
	engine string
	runner string
	worktree string
}

pub fn (isolation AgentIsolation) describe() string {
	return match isolation.kind {
		'pmai-box' {
			'pmai box ${isolation.box} (${isolation.project})' + if isolation.worktree == '' { '' } else { ', branch pmai/${isolation.worktree}' }
		}
		'codex' { 'Codex tool sandbox' }
		'claude-bash' { 'Claude Bash sandbox' }
		'external' { isolation.runner }
		else { '' }
	}
}

pub struct EditSession {
pub:
	repo string
	id   string
	kind string
	provider string = 'github'
	host string
	advisory_label string
	draft_id string
	worktree string
	branch string
	target string
	source_key string
	cwd string
	agent string
	isolation AgentIsolation
	post_review bool
	reuse_squash bool
	follow_up_commit bool
	follow_up_author string
	pr_report_id string
	no_commit bool
}

pub fn read_edit_session(dir string) !EditSession {
	return json2.decode[EditSession](os.read_file(os.join_path(dir, 'session.json'))!)
}

// Keep each attempt separate, including repeated reviews of the same advisory.
pub fn start_edit(api Repository, id string, kind string, orig string, prompt string) !string {
	session := EditSession{
		repo: api.repo, id: id, kind: kind, provider: api.provider, host: api.host
		advisory_label: gitlab_advisory_label()
	}
	return start_session(session, orig, prompt)
}

pub fn start_session(session EditSession, orig string, prompt string) !string {
	dir := os.real_path(create_temp_dir('gsadv-')!)
	mut ready := false
	defer {
		if !ready { os.rmdir_all(dir) or {} }
	}
	os.write_file(os.join_path(dir, 'session.json'), json2.encode(EditSession{
		...session
		draft_id: os.file_name(dir)
		cwd: if session.cwd == '' { os.getwd() } else { session.cwd }
	}))!
	os.write_file(os.join_path(dir, 'original.md'), orig)!
	os.write_file(os.join_path(dir, 'prompt.txt'), prompt)!
	ready = true
	return dir
}

pub fn (session EditSession) configured_agent() string {
	return if session.agent == '' { setting('AI') or { agents[0] } } else { session.agent }
}

pub fn (session EditSession) agent_cwd() string {
	if session.worktree != '' { return session.worktree }
	return if session.cwd == '' { os.getwd() } else { session.cwd }
}
