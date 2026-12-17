module main

import gsadv
import os
import term

const global_ai_execution = 'ai_execution (global)'

fn setting_choices(key string) []string {
	return match key {
		'ai' { [gsadv.agents[0], gsadv.agents[1], gsadv.agents[2], gsadv.agents[3], 'custom…'] }
		'ai_execution', global_ai_execution { [gsadv.default_ai_execution, 'background'] }
		'ai_checkout' { ['current', 'worktree'] }
		'ai_isolation' { ['default', 'sandbox', 'box'] }
		'ai_quick_launch' { ['confirm', 'direct'] }
		else { []string{} }
	}
}

fn save_global_ai_execution(value ?string) ! {
	mut args := ['git', 'config', '--global']
	if mode := value {
		args << ['--replace-all', gsadv.ai_execution_git_key, mode]
	} else {
		args << ['--unset-all', gsadv.ai_execution_git_key]
	}
	r := os.exec(args)
	if r.exit_code != 0 && !(value == none && r.exit_code == 5) {
		return error(r.output.trim_space())
	}
}

// Edit settings and return the keys saved. Keys in live show and receive the
// value the session uses, which may come from flags or the environment.
fn settings_tui(mut live map[string]string, groups ...string) []string {
	path := gsadv.settings_path()
	ai_only := (groups[0] or { '' }) == 'ai'
	mut base_keys := gsadv.project_settings.map(it.key).filter(!ai_only || it.starts_with('ai') || it in ['worktree_dir', 'pmai_box'])
	base_keys.insert(base_keys.index('ai_execution') + 1, global_ai_execution)
	mut sel := if ai_only { base_keys.index('ai') } else { 0 }
	mut top := 0
	mut status := ''
	mut saved := []string{}
	mut screen := TuiScreen{}
	mut values := gsadv.parse_ini(os.read_file(path) or { '' })
	mut effective := map[string]string{}
	mut global_mode := gsadv.default_ai_execution
	for {
		mut keys := base_keys.clone()
		for k, _ in values {
			if !ai_only && k !in keys && k != 'ai_background_view' { keys << k }
		}
		if effective.len == 0 {
			for k in keys {
				if k == global_ai_execution {
					r := os.exec(['git', 'config', '--global', '--get', gsadv.ai_execution_git_key])
					global_mode = if r.exit_code == 0 { r.output.trim_right('\r\n') } else { gsadv.default_ai_execution }
					effective[k] = '${global_mode}  (${if r.exit_code == 0 { 'Git global config' } else { 'default' }})'
					continue
				}
				default := gsadv.project_settings.filter(it.key == k).map(it.value)[0] or { '' }
				value, origin := gsadv.setting_source(k.to_upper(), values) or { default, 'default' }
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
			gsadv.project_settings.filter(it.key == keys[sel]).map(it.description)[0] or { 'custom setting' }
		}
		screen.draw(list_frame(layout, [term.bold('Settings | ${path}'), ''], body, [info, status,
			key_hints(['j/k move', 'Enter edit', 'Space cycle', 'd reset', 'q/Esc back'], width)]), w, h)
		k := key(w, h)
		status = ''
		if next := list_move(k, sel, keys.len, 10) { sel = next; continue }
		match k {
			'q', '\x1b', '\x03', ',' { return saved }
			'\n', '\r', ' ', 'd' {
				name := keys[sel]
				mut value := ?string(none)
				if k != 'd' {
					screen.width = 0
					current := if name == global_ai_execution { global_mode } else {
						live[name] or { values[name] or { gsadv.project_setting(name) } }
					}
					choices := setting_choices(name)
					if k == ' ' && choices.len > 0 {
						value = choices[(choices.index(current) + 1) % choices.len]
					} else if choices.len > 0 {
						value = tui_choice('Set ${name}', choices, current) or { continue }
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
				text := gsadv.set_ini(os.read_file(path) or { '' }, name, if v := value { v.trim_space() } else { none })
				os.write_file(path, text) or {
					status = 'error: ${err}'
					continue
				}
				values = gsadv.parse_ini(text)
				effective.clear()
				if name in live {
					live[name] = if v := value { v.trim_space() } else {
						gsadv.project_settings.filter(it.key == name).map(it.value)[0] or { '' }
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
