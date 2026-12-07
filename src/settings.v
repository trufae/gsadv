module main

import os
import term

const settings_file = '.gsadv.ini'
const global_ai_execution = 'ai_execution (global)'
const ai_execution_git_key = 'gsadv.ai-execution'
const default_ai_execution = 'foreground'

struct ProjectSetting {
	key         string
	value       string // default
	description string
}

const project_settings = [
	ProjectSetting{'grep', '', 'commits tab: git log -E --grep regex; empty shows all commits'},
	ProjectSetting{'label', '', 'issues and PRs/MRs tabs: label filter; empty shows all labels'},
	ProjectSetting{'antfind', 'ANTFIND', 'directory searched for REPORT.md and RESULT.md files, relative to the project root'},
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

fn git_checkout_root() ?string {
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
fn project_root() string {
	return git_checkout_root() or { os.getwd() }
}

fn settings_path() string {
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

fn parse_ini(text string) map[string]string {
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
fn set_ini(text string, key string, value ?string) string {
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

fn project_setting(key string) string {
	if value := setting(key.to_upper()) { return value }
	return project_settings.filter(it.key == key).map(it.value)[0] or { '' }
}

fn setting_source(name string, values map[string]string) ?(string, string) {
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

fn setting_choices(key string) []string {
	return match key {
		'ai' { [agents[0], agents[1], agents[2], agents[3], 'custom…'] }
		'ai_execution', global_ai_execution { [default_ai_execution, 'background'] }
		'ai_checkout' { ['current', 'worktree'] }
		'ai_isolation' { ['default', 'sandbox', 'box'] }
		'ai_quick_launch' { ['confirm', 'direct'] }
		else { []string{} }
	}
}

fn save_global_ai_execution(value ?string) ! {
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

// Edit settings and return the keys saved. Keys in live show and receive the
// value the session uses, which may come from flags or the environment.
fn settings_tui(mut live map[string]string, groups ...string) []string {
	path := settings_path()
	ai_only := (groups[0] or { '' }) == 'ai'
	mut sel := 0
	mut top := 0
	mut status := ''
	mut saved := []string{}
	mut screen := TuiScreen{}
	mut values := parse_ini(os.read_file(path) or { '' })
	mut effective := map[string]string{}
	mut global_mode := default_ai_execution
	for {
		mut keys := project_settings.map(it.key).filter(!ai_only || it.starts_with('ai') || it in ['worktree_dir', 'pmai_box'])
		keys.insert(keys.index('ai_execution') + 1, global_ai_execution)
		for k, _ in values {
			if !ai_only && k !in keys && k != 'ai_background_view' { keys << k }
		}
		if effective.len == 0 {
			for k in keys {
				if k == global_ai_execution {
					r := os.exec(['git', 'config', '--global', '--get', ai_execution_git_key])
					global_mode = if r.exit_code == 0 { r.output.trim_right('\r\n') } else { default_ai_execution }
					effective[k] = '${global_mode}  (${if r.exit_code == 0 { 'Git global config' } else { 'default' }})'
					continue
				}
				default := project_settings.filter(it.key == k).map(it.value)[0] or { '' }
				value, origin := setting_source(k.to_upper(), values) or { default, 'default' }
				effective[k] = if current := live[k] {
					'${current}  (${if current == value { origin } else { 'session' }})'
				} else if stored := values[k] {
					if stored != value { '${value}  (${origin}, project value: ${stored})' } else { '${value}  (${origin})' }
				} else { '${value}  (${origin})' }
			}
		}
		w, h := terminal_size()
		width := line_width(w)
		layout := tui_layout(h, 2, 3)
		sel = int_min(int_max(0, sel), keys.len - 1)
		top = list_top(top, sel, keys.len, layout.page)
		mut body := []string{}
		for i in top .. int_min(keys.len, top + layout.page) {
			k := keys[i]
			line := '${k}=${effective[k]}'
			body << clip_line(if i == sel { term.inverse(term.strip_ansi(line)) } else { line }, width)
		}
		info := if keys[sel] == global_ai_execution { 'default AI execution across projects' } else {
			project_settings.filter(it.key == keys[sel]).map(it.description)[0] or { 'custom setting' }
		}
		screen.draw(list_frame(layout, [term.bold('Settings | ${path}'), ''], body, [info, status,
			key_hints(['j/k move', 'Enter edit', 'Space cycle', 'd reset', 'q/Esc back'], width)]), w, h)
		k := key(w, h)
		status = ''
		match k {
			'q', '\x1b', '\x03', ',' { return saved }
			'j', '\x1b[B' { sel++ }
			'k', '\x1b[A' { sel-- }
			'\n', '\r', ' ', 'd' {
				name := keys[sel]
				mut value := ?string(none)
				if k != 'd' {
					screen.width = 0
					current := if name == global_ai_execution { global_mode } else {
						live[name] or { values[name] or { project_setting(name) } }
					}
					choices := setting_choices(name)
					if k == ' ' && choices.len > 0 {
						value = choices[(choices.index(current) + 1) % choices.len]
					} else if choices.len > 0 {
						mut menu := []string{}
						for i, option in choices { menu << '${i + 1} ${option}' }
						choice := tui_dialog('Set ${name}\n\n${menu.join('\n')}')
						if choice.len != 1 || choice[0] < `1` || choice[0] > `0` + choices.len { continue }
						value = choices[choice.int() - 1]
					}
					if choices.len == 0 || (value or { '' }) == 'custom…' {
						value = tui_input('Set ${name} in ${path}. Enter saves; Esc cancels.', '${name}=', current, false) or { continue }
					}
				}
				if name == global_ai_execution {
					save_global_ai_execution(value) or {
						status = 'error: ${err}'
						continue
					}
					effective.clear()
					if 'ai_execution' !in saved { saved << 'ai_execution' }
					status = 'Saved ${name}.'
					continue
				}
				text := set_ini(os.read_file(path) or { '' }, name, if v := value { v.trim_space() } else { none })
				os.write_file(path, text) or {
					status = 'error: ${err}'
					continue
				}
				values = parse_ini(text)
				effective.clear()
				if name in live {
					live[name] = if v := value { v.trim_space() } else {
						project_settings.filter(it.key == name).map(it.value)[0] or { '' }
					}
				}
				if name !in saved { saved << name }
				status = 'Saved ${name}.'
			}
			else {}
		}
	}
	return saved
}
