module main

import os
import rand
import term

const version = $embed_file('../VERSION').to_string().trim_space()

// Prefer explicit environment settings, including empty values, then .gsadv.ini, then Git configuration.
fn setting(name string) ?string {
	if value := os.getenv_opt('GSADV_${name}') { return value }
	if value := os.getenv_opt('GHADV_${name}') { return value }
	values := project_ini()
	if name.to_lower() in values { return values[name.to_lower()] }
	r := os.exec(['git', 'config', '--get', 'gsadv.${name.to_lower().replace('_', '-')}'])
	if r.exit_code != 0 { return none }
	return r.output.trim_right('\r\n')
}

fn create_temp_dir(prefix string) !string {
	// V's os.temp_dir ignores TMPDIR on macOS.
	tmpdir := os.getenv('TMPDIR')
	root := if tmpdir == '' { os.temp_dir() } else { tmpdir }
	dir := os.join_path(root, '${prefix}${rand.ulid()}')
	os.mkdir(dir, mode: 0o700)!
	return dir
}

// Report a fatal error. The TUI sets GSADV_ERROR_FILE to repeat it once the
// child exits, so a failure is not lost in the scrolled output.
@[noreturn]
fn die(err IError) {
	label := if term.can_show_color_on_stderr() { term.bold(term.red('error:')) } else { 'error:' }
	eprintln('${label} ${err.msg()}')
	if path := os.getenv_opt('GSADV_ERROR_FILE') {
		os.write_file(path, err.msg()) or {}
	}
	exit(1)
}

fn main() {
	if os.args.len == 3 && os.args[1] == '--agent-worker' {
		agent_worker(os.args[2]) or { die(err) }
		return
	}
	run_cli(parse_cli(os.args[1..]) or { die(err) }) or { die(err) }
}
