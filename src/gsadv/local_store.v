module gsadv

import crypto.sha256
import json2
import os
import os.filelock
import rand

pub fn cache_path(dir string, identity []string) string {
	configured := os.getenv('XDG_CACHE_HOME')
	base := if configured != '' { configured } else { os.join_path(os.home_dir(), '.cache') }
	return os.join_path(base, 'gsadv', dir, sha256.hexhash(json2.encode(identity)) + '.json')
}

pub fn write_private_file(path string, content string) ! {
	os.mkdir_all(os.dir(path), mode: 0o700)!
	tmp := '${path}.${rand.ulid()}.tmp'
	mut file := os.open_file(tmp, 'wb', 0o600)!
	defer { os.rm(tmp) or {} }
	file.write_string(content) or {
		file.close()
		return err
	}
	file.close()
	os.rename(tmp, path)!
}

// Keep the lock inode stable across atomic replacements of state files.
fn acquire_local_guard(path string) !filelock.FileLock {
	os.mkdir_all(os.dir(path), mode: 0o700)!
	mut file := os.open_file(path, 'ab', 0o600)!
	file.close()
	mut guard := filelock.new_file(path)
	guard.acquire()!
	return guard
}

pub fn create_temp_dir(prefix string) !string {
	// V's os.temp_dir ignores TMPDIR on macOS.
	tmpdir := os.getenv('TMPDIR')
	root := if tmpdir == '' { os.temp_dir() } else { tmpdir }
	dir := os.join_path(root, '${prefix}${rand.ulid()}')
	os.mkdir(dir, mode: 0o700)!
	return dir
}
