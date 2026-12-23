module main

import gsadv { AgentRun }
import json2
import os
import time

struct PmaiBox {
	id string
	project string
	engine string
	enabled bool
}

fn pmai_box_id(id string) bool {
	parts := id.split('-')
	return parts.map(it.len) == [8, 4, 4, 4, 12] && parts.join('').bytes().all(it.is_hex_digit())
}

fn pmai_box(selector string) !PmaiBox {
	configured := os.getenv('PMAI_HOME')
	home := if configured == '' { os.join_path(os.home_dir(), '.pmai') } else { os.expand_tilde_to_home(configured) }
	root := os.join_path(home, 'box')
	candidate := os.real_path(os.expand_tilde_to_home(selector))
	mut matches := []PmaiBox{}
	mut nearest := PmaiBox{}
	for name in os.ls(root) or { []string{} } {
		if !pmai_box_id(name) { continue }
		path := os.join_path(root, name, 'box.json')
		content := os.read_file(path) or { continue }
		box := json2.decode[PmaiBox](content) or { continue }
		if box.id.to_lower() != name || box.engine !in ['docker', 'podman'] || !os.is_abs_path(box.project) { continue }
		if name.starts_with(selector.to_lower()) { matches << box }
		project := os.real_path(box.project)
		workspace := os.real_path(os.join_path(home, 'worktree', name))
		if (candidate == project || candidate.starts_with(project + '/') ||
			candidate == workspace || candidate.starts_with(workspace + '/')) && box.project.len > nearest.project.len {
			nearest = box
		}
	}
	if nearest.id != '' { return require_enabled_box(nearest) }
	if matches.len == 1 { return require_enabled_box(matches[0]) }
	return error('no unique pmai box matches ${selector}; use pmai box list')
}

fn require_enabled_box(box PmaiBox) !PmaiBox {
	if !box.enabled { return error('pmai box for ${box.project} is disabled; enable it with pmai box on') }
	return box
}

fn pmai_run_marker(id string) string {
	return '/tmp/gsadv-${id}.json'
}

// Docker exec does not forward the client process group's signals to the box.
// Match the exact per-run argument and executable before signaling a guest PID.
const stop_pmai_guest = r'marker=$1
for signal in TERM TERM KILL KILL; do
	for file in /proc/[0-9]*/cmdline; do
		grep -zFqx -- "$marker" "$file" 2>/dev/null || continue
		pid=${file#/proc/}; pid=${pid%/cmdline}
		[ "$(readlink "/proc/$pid/exe")" = /opt/pmai/pmai ] || continue
		kill -"$signal" "-$pid" 2>/dev/null || kill -"$signal" "$pid" 2>/dev/null
	done
	sleep 0.25
done
for file in /proc/[0-9]*/cmdline; do
	if grep -zFqx -- "$marker" "$file" 2>/dev/null; then
		pid=${file#/proc/}; pid=${pid%/cmdline}
		[ "$(readlink "/proc/$pid/exe")" != /opt/pmai/pmai ] || exit 1
	fi
done
rm -f -- "$marker"'

fn stop_pmai_box_run(run AgentRun) ! {
	box := run.isolation
	if !pmai_box_id(box.box) || box.engine !in ['docker', 'podman'] {
		return error('could not identify the pmai box for interruption')
	}
	mut process := os.new_process(box.engine)
	process.set_args(['exec', 'pmai-box-${box.box}', '/bin/sh', '-c', stop_pmai_guest, 'sh', pmai_run_marker(run.id)])
	process.set_stdin_path(os.path_devnull)
	process.use_pgroup = true
	process.run()
	defer { process.close() }
	if process.pid <= 1 { return error('could not start the pmai box interrupt command') }
	mut elapsed := time.new_stopwatch()
	for process.is_alive() {
		if elapsed.elapsed() >= 4 * time.second {
			process.signal_pgkill()
			process.wait()
			return error('timed out checking whether the pmai box agent stopped')
		}
		time.sleep(agent_poll)
	}
	if process.code != 0 { return error('could not verify that the pmai box agent stopped') }
}
