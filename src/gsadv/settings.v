module gsadv

import os

pub const agents = ['claude -p', 'codex exec -', 'pmai --progress "\$(cat)"', 'opencode run "\$(cat)"']

const settings_file = '.gsadv.ini'
const ai_execution_git_key = 'gsadv.ai-execution'
pub const default_ai_execution = 'foreground'

pub struct ProjectSetting {
pub:
	key         string
	value       string // default
	description string
}

pub const project_settings = [
	ProjectSetting{'grep', '', 'commits tab: git log -E --grep regex; empty shows all commits'},
	ProjectSetting{'label', '', 'issues and PRs/MRs tabs: label filter; empty shows all labels'},
	ProjectSetting{'antfind', 'ANTFIND', 'directory searched for REPORT.md and RESULT.md files, relative to the project root; if unset and ANTFIND is missing, three levels below the root'},
	ProjectSetting{'attic', 'Attic', 'directory name (or path below antfind) skipped by Reports and Follow-ups; empty skips nothing'},
	ProjectSetting{'worktree_dir', '/tmp', 'directory for AI worktrees; relative paths start at the main checkout'},
	ProjectSetting{'pmai_box', '', 'optional project path or ID for opt-in pmai box runs; empty selects this project'},
	ProjectSetting{'ai', agents[0], 'agent preset or custom command'},
	ProjectSetting{'ai_execution', default_ai_execution, 'project execution override; reset to inherit'},
	ProjectSetting{'ai_checkout', 'current', 'current checkout or a new worktree'},
	ProjectSetting{'ai_isolation', 'default', 'default, sandbox, or pmai box'},
	ProjectSetting{'ai_quick_launch', 'confirm', 'show the launch panel or start Q directly'},
	ProjectSetting{'ai_chat', 'claude', 'interactive PR/MR chat command; the prompt is passed as one argument'},
]

pub fn git_checkout_root() ?string {
	r := os.exec(['git', 'rev-parse', '--show-toplevel'])
	if r.exit_code != 0 { return none }
	root := r.output.trim_right('\r\n')
	if os.is_abs_path(root) && os.is_dir(root) { return root }
	// os.exec merges stderr into stdout. Ignore warnings from the Git executable.
	for line in root.split_into_lines().reverse() {
		if os.is_abs_path(line) && os.is_dir(line) { return line }
	}
	return none
}

// Per-project settings live next to the checkout, or the cwd outside Git.
pub fn project_root() string {
	return git_checkout_root() or { os.getwd() }
}

pub fn settings_path() string {
	root := project_root()
	// A linked checkout has a .git file. Read settings from the main checkout.
	if os.is_file(os.join_path(root, '.git')) {
		r := os.exec(['git', 'worktree', 'list', '--porcelain', '-z'])
		first := r.output.all_before('\x00')
		if r.exit_code == 0 && first.starts_with('worktree ') && !r.output.starts_with(first + '\x00bare\x00') {
			return os.join_path(first['worktree '.len..], settings_file)
		}
	}
	return os.join_path(root, settings_file)
}

fn ini_key(line string) string {
	t := line.trim_space()
	if t == '' || t[0] in [`#`, `;`, `[`] || !t.contains('=') { return '' }
	return t.all_before('=').trim_space().to_lower()
}

pub fn parse_ini(text string) map[string]string {
	mut values := map[string]string{}
	for line in text.split_into_lines() {
		k := ini_key(line)
		if k != '' { values[k] = line.all_after_first('=').trim_space() }
	}
	return values
}

fn project_ini() map[string]string {
	return parse_ini(os.read_file(settings_path()) or { '' })
}

// Replace or remove a key in place, keeping comments and the order of other keys.
pub fn set_ini(text string, key string, value ?string) string {
	mut lines := []string{}
	mut found := false
	for line in text.split_into_lines() {
		if ini_key(line) != key {
			lines << line
		} else if v := value {
			if !found { lines << '${key}=${v}' }
			found = true
		}
	}
	if v := value {
		if !found { lines << '${key}=${v}' }
	}
	return if lines.len == 0 { '' } else { lines.join('\n') + '\n' }
}

pub fn project_setting(key string) string {
	if value := setting(key.to_upper()) { return value }
	return project_settings.filter(it.key == key).map(it.value)[0] or { '' }
}

pub fn setting_source(name string, values map[string]string) ?(string, string) {
	for prefix in ['GSADV', 'GHADV'] {
		env_name := '${prefix}_${name}'
		if value := os.getenv_opt(env_name) { return value, env_name }
	}
	setting_name := name.to_lower()
	if value := values[setting_name] { return value, settings_file }
	git_key := 'gsadv.${setting_name.replace('_', '-')}'
	r := os.exec(['git', 'config', '--get', git_key])
	if r.exit_code != 0 { return none }
	return r.output.trim_right('\r\n'), git_key
}

// Prefer explicit environment settings, including empty values, then .gsadv.ini, then Git configuration.
pub fn setting(name string) ?string {
	if value := os.getenv_opt('GSADV_${name}') { return value }
	if value := os.getenv_opt('GHADV_${name}') { return value }
	value, _ := setting_source(name, project_ini()) or { return none }
	return value
}

pub fn save_global_ai_execution(value ?string) ! {
	mut args := ['git', 'config', '--global']
	if mode := value {
		args << ['--replace-all', ai_execution_git_key, mode]
	} else {
		args << ['--unset-all', ai_execution_git_key]
	}
	r := os.exec(args)
	if r.exit_code != 0 && !(value == none && r.exit_code == 5) {
		return error(r.output.trim_space())
	}
}

pub fn global_ai_execution() ?string {
	r := os.exec(['git', 'config', '--global', '--get', ai_execution_git_key])
	if r.exit_code != 0 { return none }
	return r.output.trim_right('\r\n')
}

pub fn save_project_setting(path string, key string, value ?string) !map[string]string {
	text := set_ini(os.read_file(path) or { '' }, key, if v := value { v.trim_space() } else { none })
	os.write_file(path, text)!
	return parse_ini(text)
}
