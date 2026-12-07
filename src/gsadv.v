module main

import os
import rand
import term

const version = $embed_file('../VERSION').to_string().trim_space()

fn cmd_update() ! {
	binary := os.real_path(os.executable())
	checkout := os.exec(['git', '-C', os.dir(binary), 'rev-parse', '--show-toplevel'])
	required := 'gsadv -U requires a source checkout. Run make install from a gsadv Git checkout.'
	if checkout.exit_code != 0 { return error(required) }
	dir := os.real_path(checkout.output.trim_space())
	prefix := dir + os.path_separator
	if !binary.starts_with(prefix) || !os.is_file(os.join_path(dir, 'Makefile'))
		|| !os.is_file(os.join_path(dir, 'src', 'gsadv.v')) {
		return error(required)
	}
	println('Updating gsadv in ${dir}')
	if os.system_args(['git', '-C', dir, 'pull', '--ff-only']) != 0 {
		return error('git pull failed in ${dir}')
	}
	if os.system_args(['make', '-B', '-C', dir, 'BIN=${binary[prefix.len..]}']) != 0 {
		return error('make failed in ${dir}')
	}
}

// Prefer explicit environment settings, including empty values, then .gsadv.ini, then Git configuration.
fn setting(name string) ?string {
	if value := os.getenv_opt('GSADV_${name}') { return value }
	if value := os.getenv_opt('GHADV_${name}') { return value }
	value, _ := setting_source(name, project_ini()) or { return none }
	return value
}

fn create_temp_dir(prefix string) !string {
	// V's os.temp_dir ignores TMPDIR on macOS.
	tmpdir := os.getenv('TMPDIR')
	root := if tmpdir == '' { os.temp_dir() } else { tmpdir }
	dir := os.join_path(root, '${prefix}${rand.ulid()}')
	os.mkdir(dir, mode: 0o700)!
	return dir
}

fn record_tui_change(change string) {
	if path := os.getenv_opt('_GSADV_TUI_CHANGE') { os.write_file(path, change) or {} }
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
