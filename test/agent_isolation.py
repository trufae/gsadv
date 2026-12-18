#!/usr/bin/env python3
"""Offline agent isolation checks. PMAI_TEST_BINARY can select a real pmai launcher."""
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import sys
import tempfile
import time

from credits import Terminal


BOX_ID = 'e56a10c4-5cb7-4815-a673-9d17822f4e04'
CONTAINER = f'pmai-box-{BOX_ID}'
ISSUE = 'https://github.com/owner/repo/issues/42'


def fixture(name, args):
    root = Path(os.environ['ISOLATION_FIXTURE'])
    with (root / 'calls').open('a') as calls:
        calls.write(json.dumps([name, *args]) + '\n')
    if name == 'gh':
        if any('/issues?' in arg for arg in args):
            print(f'{ISSUE}\t42\tissue\topen\tFixture issue\t0')
        elif any(arg.endswith('/issues/42') for arg in args):
            print('Fixture issue evidence')
    elif name == 'codex':
        assert args[:4] == ['--ask-for-approval', 'never', 'exec', '--sandbox'], args
        assert args[-1] == '-' and '--add-dir' not in args
        prompt = sys.stdin.read()
        assert args[4] == ('workspace-write' if ISSUE in prompt else 'read-only'), (args, prompt)
        print('Codex isolated reply')
    elif name == 'claude':
        settings = json.loads(args[args.index('--settings') + 1])
        assert settings['sandbox'] == {'enabled': True, 'failIfUnavailable': True, 'allowUnsandboxedCommands': False}
        assert args[args.index('--setting-sources') + 1] == '' and '--strict-mcp-config' in args
        assert ISSUE in sys.stdin.read()
        print(json.dumps({'type': 'result', 'result': 'Claude isolated reply'}))
    elif name == 'launcher':
        assert args[0:2] == ['sh', '-c'], args
        os.execvp(args[0], args)
    elif name == 'opencode':
        assert args[0] == 'run' and 'Fixture commit' in args[-1], args
        print('OpenCode isolated reply')
    elif name in ('pmai', 'pmai-guest'):
        if name == 'pmai':
            assert args[:2] == ['--box', BOX_ID], args
        assert '--progress' in args and '--add-dir' not in args
        marker = args[args.index('--outcome-json') + 1]
        assert marker.startswith('/tmp/gsadv-') and marker.endswith('.json'), marker
        assert args[-2] == '--' and 'Fixture' in args[-1], args
        if os.getenv('BOX_HOLD'):
            if name == 'pmai':
                child = subprocess.Popen([sys.executable, __file__, '--fixture', 'pmai-guest', *args], start_new_session=True)
                sys.exit(child.wait())
            stop = root / 'guest-stopped'

            def terminate(*_):
                stop.write_text(marker)
                sys.exit(130)

            signal.signal(signal.SIGTERM, terminate)
            (root / 'guest-pid').write_text(f'{os.getpid()} {marker}')
            print('Guest agent ready', file=sys.stderr, flush=True)
            time.sleep(20)
            sys.exit(10)
        if 'Report ANT-2026-BOXEDFIX' in args[-1]:
            assert 'Keep the commit local.' in args[-1] and 'gsadv will push' not in args[-1]
            print('Verdict: confirmed\nReason: Fixture validation.')
        else:
            print('Pmai boxed reply')
    elif name == 'docker':
        if args[:2] == ['container', 'ls']:
            print(CONTAINER)
        elif args == ['start', CONTAINER]:
            print(CONTAINER)
        elif args[:2] == ['exec', '-i']:
            assert args[2] == '--workdir' and Path(args[3]).resolve() == (root / 'repo').resolve(), args
            assert args[4:6] == [CONTAINER, '/opt/pmai/pmai'], args
            fixture('pmai-guest', args[6:])
        else:
            assert args[:4] == ['exec', CONTAINER, '/bin/sh', '-c'], args
            pid, marker = (root / 'guest-pid').read_text().split()
            assert args[-1] == marker
            os.kill(int(pid), signal.SIGTERM)
    else:
        raise AssertionError((name, args))


def checks(binary, root):
    repo = root / 'repo'
    repo.mkdir()
    home = root / 'pmai-home'
    box = home / 'box' / BOX_ID / 'box.json'
    box.parent.mkdir(parents=True)
    settings = {
        'id': BOX_ID.upper(), 'project': str(repo), 'engine': 'docker', 'enabled': True,
        'baseCommit': '0' * 40, 'image': 'ubuntu:24.04', 'network': 'none',
        'ports': [], 'debug': False, 'memory': '4g', 'cpus': 2,
    }
    box.write_text(json.dumps(settings))
    (repo / '.gsadv.ini').write_text(f'pmai_box={BOX_ID[:8]}\n')
    bindir = root / 'bin'
    bindir.mkdir()
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(('GSADV_', 'GHADV_', 'PMAI_')) and k not in ('GH_HOST', 'GITLAB_HOST')}
    env.update(TMPDIR=str(root), XDG_STATE_HOME=str(root / 'state'), XDG_CACHE_HOME=str(root / 'cache'),
               PATH=str(bindir) + os.pathsep + env['PATH'], PMAI_HOME=str(home),
               ISOLATION_FIXTURE=str(root), GSADV_AI='codex exec -', EDITOR='true', TERM='xterm-256color')
    real_pmai = os.environ.get('PMAI_TEST_BINARY')
    for name in ('claude', 'codex', 'docker', 'gh', 'launcher', 'opencode', 'pmai'):
        path = bindir / name
        if name == 'pmai' and real_pmai:
            path.symlink_to(Path(real_pmai).resolve())
        else:
            invocation = shlex.join([sys.executable, str(Path(__file__).resolve()), '--fixture', name])
            path.write_text(f'#!/bin/sh\nexec {invocation} "$@"\n')
            path.chmod(0o700)

    def git(*args):
        return subprocess.check_output(['git', *args], cwd=repo, env=env, text=True)

    def run(*args, expected=0, overrides=None, cwd=repo):
        result = subprocess.run([binary, *args], cwd=cwd, env=env | (overrides or {}), input='',
                                capture_output=True, text=True, timeout=12)
        assert result.returncode == expected, (args, result)
        return result.stdout

    def launch(*args, overrides=None):
        return json.loads(run(*args, '--detach', '--json', overrides=overrides))

    def finish(job, reply):
        progress = run('agent-log', job['id'], '--follow', cwd=root)
        final = json.loads(run('agent-show', job['id'], '--json', cwd=root))
        assert final['state'] == 'completed', (final, progress)
        assert reply in run('agent-log', job['id'], '--stdout', cwd=root)

    git('init', '-q')
    git('remote', 'add', 'origin', 'https://github.com/owner/repo')
    (repo / 'fixture.txt').write_text('Fixture commit\n')
    git('add', 'fixture.txt')
    git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Fixture commit')
    job = launch('issue-fix', '42', '--worktree', '--sandbox')
    assert job['isolation']['kind'] == 'codex' and Path(job['worktree']).is_dir(), job
    finish(job, 'Codex isolated reply')
    finish(launch('review', 'HEAD', '--sandbox'), 'Codex isolated reply')

    job = launch('issue-fix', '42', '--sandbox', overrides={'GSADV_AI': 'claude -p'})
    assert job['isolation']['kind'] == 'claude-bash'
    finish(job, 'Claude isolated reply')

    opencode = {'GSADV_AI': 'opencode run "$(cat)"'}
    run('review', 'HEAD', '--sandbox', expected=1, overrides=opencode)
    job = launch('review', 'HEAD', '--sandbox',
                 overrides=opencode | {'GSADV_SANDBOX_RUNNER': str(bindir / 'launcher')})
    assert job['isolation']['kind'] == 'external'
    finish(job, 'OpenCode isolated reply')

    host_trees = git('worktree', 'list')
    job = launch('issue-fix', '42', '--box', BOX_ID[:8], '--worktree')
    assert job['isolation']['box'] == BOX_ID and job['isolation']['worktree'].startswith('gsadv-')
    assert git('worktree', 'list') == host_trees
    finish(job, 'Pmai boxed reply')
    finish(launch('review', 'HEAD', '--sandbox', overrides={'GSADV_AI': 'pmai --progress "$(cat)"'}),
           'Pmai boxed reply')
    report = root / 'REPORT.md'
    report.write_text('```\nANT-2026-BOXEDFIX  [low]  CWE-476  dos\nFixture report\n```\n')
    finish(launch('fix', str(report), '--sandbox', overrides={'GSADV_AI': 'pmai --progress "$(cat)"'}),
           'Verdict: confirmed')
    assert 'PR/MR' not in (root / 'RESULT.md').read_text()
    job = launch('issue-fix', '42', '--box', str(repo), overrides={'BOX_HOLD': '1'})
    deadline = time.monotonic() + 10
    while not (root / 'guest-pid').exists():
        assert time.monotonic() < deadline, run('agent-log', job['id'])
        time.sleep(.025)
    run('agent-stop', job['id'], cwd=root)
    run('agent-log', job['id'], '--follow', cwd=root)
    stopped = json.loads(run('agent-show', job['id'], '--json'))
    assert stopped['state'] == 'interrupted', stopped
    assert (root / 'guest-stopped').read_text() == f'/tmp/gsadv-{job["id"]}.json'

    box.write_text(json.dumps(settings | {'enabled': False}))
    calls = (root / 'calls').read_text()
    run('review', 'HEAD', '--box', BOX_ID, expected=1)
    run('review', 'HEAD', '--box', 'missing', expected=1)
    assert (root / 'calls').read_text() == calls
    box.write_text(json.dumps(settings))

    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('advisories')
        ui.send('H')
        ui.expect('[commits 1]')
        ui.expect('Fixture commit')
        ui.send('r')
        ui.expect('AI run [')
        ui.send('p')
        ui.expect('Box:')
        ui.send('\n')
        ui.expect('AI run [')
        ui.send('d\n')
        screen = ui.expect('Started background run')
        assert '[commits 1]' in screen, screen
        ui.send('Lh')
        ui.expect('[Agents ')
        ui.expect('pmai box ' + BOX_ID)
        ui.send('q')
        ui.finish()
    newest = json.loads(run('agents', '--json'))[0]
    finish(newest, 'Pmai boxed reply')


if __name__ == '__main__':
    if sys.argv[1] == '--fixture':
        fixture(sys.argv[2], sys.argv[3:])
    else:
        with tempfile.TemporaryDirectory(prefix='gsadv-isolation-test-') as tmp:
            checks(str(Path(sys.argv[1]).resolve()), Path(tmp))
        print('Agent isolation checks passed')
