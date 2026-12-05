#!/usr/bin/env python3
"""Exercise saved agent runs using a local Git repository and fake agent and forge."""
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


ISSUE = 'https://github.com/owner/repo/issues/42'


def fixture_agent():
    root = Path(os.environ['AGENT_FIXTURE'])
    mode = os.environ.get('AGENT_MODE')
    prompt = sys.stdin.read()
    if mode == 'fail':
        print('Fixture error', file=sys.stderr, flush=True)
        sys.exit(7)
    if mode == 'hold':
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        print('Agent ready to interrupt', file=sys.stderr, flush=True)
    else:
        assert ISSUE in prompt
        assert Path('tracked.txt').read_text() == 'committed\n'
        Path('tracked.txt').write_text('implementation\n')
        print('Implementation is ready', flush=True)
        print('Agent is checking the implementation', file=sys.stderr, flush=True)
    deadline = time.monotonic() + 20
    while not (root / 'release').exists():
        assert time.monotonic() < deadline
        time.sleep(.025)


def check(binary, root):
    repo = root / 'repo'
    repo.mkdir()
    state = root / 'state'
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(('GSADV_', 'GHADV_')) and k not in ('GH_HOST', 'GITLAB_HOST')}
    env.update(TMPDIR=str(root), XDG_STATE_HOME=str(state), XDG_CACHE_HOME=str(root / 'cache'),
               PATH=str(root) + os.pathsep + env['PATH'], AGENT_FIXTURE=str(root),
               EDITOR='true', TERM='xterm-256color',
               GSADV_AI=shlex.join([sys.executable, str(Path(__file__).resolve()), 'agent']))
    gh = root / 'gh'
    gh.write_text(f"""#!/bin/sh
case "$*" in
    *"/issues?"*) printf '%s\\t42\\tissue\\topen\\tFixture issue\\t0\\n' '{ISSUE}' ;;
    *"/issues/42"*) printf 'Fixture issue evidence\\n' ;;
esac
""")
    gh.chmod(0o700)

    def git(*args, cwd=repo):
        return subprocess.check_output(['git', *args], cwd=cwd, env=env, text=True).strip()

    def run(*args, cwd=repo, mode='', expected=0):
        result = subprocess.run([binary, *args], cwd=cwd, env=env | {'AGENT_MODE': mode},
                                input='', capture_output=True, text=True, timeout=10)
        assert result.returncode == expected, (args, result.stdout, result.stderr)
        return result.stdout

    def job_info(job):
        return json.loads(run('agent-show', job['id'], '--json', cwd=root))

    def wait_for(read, accept):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            value = read()
            if accept(value):
                return value
            time.sleep(.05)
        raise AssertionError(value)

    git('init', '-q')
    git('remote', 'add', 'origin', 'git@github.com:owner/repo.git')
    tracked = repo / 'tracked.txt'
    tracked.write_text('committed\n')
    git('add', 'tracked.txt')
    git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'Fixture')
    tracked.write_text('uncommitted\n')
    (repo / '.gsadv.ini').write_text('worktree_dir=../work trees\n')
    job = json.loads(run('issue-fix', '42', '--worktree', '--detach', '--batch', '--json'))
    try:
        assert job['state'] == 'running' and job['target'] == ISSUE and job['kind'] == 'issue-fix', job
        assert job['project'] == 'github:github.com/owner/repo'
        assert os.getsid(job['pid']) == job['pid']
        assert json.loads(run('agents', '--json', cwd=root))[0]['id'] == job['id']
        assert job_info(job)['state'] == 'running'
        worktree = Path(job['worktree'])
        assert worktree.parent == (root / 'work trees').resolve()
        assert git('branch', '--show-current', cwd=worktree) == job['branch']
        progress = ('agent-log', job['id'])
        wait_for(lambda: run(*progress, cwd=root), lambda s: 'Agent is checking' in s)
        wait_for(lambda: run(*progress, '--stdout', cwd=root), lambda s: 'Implementation is ready' in s)
        assert worktree.joinpath('tracked.txt').read_text() == 'implementation\n'
        assert tracked.read_text() == 'uncommitted\n'
        run('agent-delete', job['id'], '--yes', expected=1)
        (root / 'release').touch()
        assert 'Implementation summary saved' in run(*progress, '--follow', cwd=root)
        assert job_info(job)['state'] == 'completed'
        assert 'Implementation is ready' in run('resume', job['recovery'])
        run('agent-delete', job['id'], expected=1)
        run('agent-delete', job['id'], '--yes', cwd=root)
        assert not Path(job['recovery']).exists() and worktree.is_dir()
        (root / 'release').unlink()

        # A separate gsadv invocation can stop a worker after its launch CLI has exited.
        job = json.loads(run('issue-fix', ISSUE, '--detach', '--json', mode='hold'))
        wait_for(lambda: run('agent-log', job['id']), lambda s: 'ready to interrupt' in s)
        run('agent-stop', job['id'], cwd=root)
        assert 'Agent interrupted' in run('agent-log', job['id'], '--follow', cwd=root)
        assert job_info(job)['state'] == 'interrupted'
        run('agent-delete', job['id'], '--yes')

        job = json.loads(run('issue-fix', ISSUE, '--detach', '--json', mode='fail'))
        assert 'Fixture error' in run('agent-log', job['id'], '--follow')
        failure = job_info(job)
        assert failure['state'] == 'failed' and failure['exit_code'] == 7, failure
        run('agent-delete', job['id'], '--yes')
        assert json.loads(run('agents', '--json', cwd=root)) == []

        with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
            ui.expect('Agents')
            ui.send(',')
            ui.expect('worktree_dir=../work trees')
            ui.send('\x1b')
            ui.expect('Agents')
            ui.send('H\t')
            ui.expect('Fixture issue')
            ui.send('S')
            ui.expect('Extra context')
            ui.send('\n')
            choices = ui.expect('AI run [')
            assert 'New worktree, background' in choices and 'Current checkout, foreground' in choices
            ui.send('b\n')
            ui.expect('[Agents 1 (all)]')
            ui.expect('issue-fix ' + ISSUE)
            ui.send('\n')
            ui.expect('Agent is checking the implementation')
            ui.send('v')
            ui.expect('o stdout')
            ui.send('o')
            ui.expect('Implementation is ready')
            ui.send('q')
            ui.expect('[Agents 1 (all)]')
            ui.send('qq')
            ui.finish()
        job = json.loads(run('agents', '--json'))[0]
        assert job['state'] == 'running' and job['detached'] and Path(job['worktree']).is_dir(), job
        assert tracked.read_text() == 'uncommitted\n'
        with Terminal(binary, root, 'tui', env, size=(140, 30), repo='') as ui:
            ui.expect('Agents')
            ui.send('L')
            ui.expect('[Agents 1 (all)]')
            ui.expect(job['id'])
            ui.send('x')
            ui.expect('Interrupt agent run')
            ui.send('y')
            ui.expect('interrupted  issue-fix')
            ui.send('d')
            ui.expect('Delete agent run')
            ui.send('\x1b')
            ui.expect(job['id'])
            assert job_info(job)['state'] == 'interrupted'
            ui.send('d')
            ui.expect('Delete agent run')
            ui.send('y')
            ui.expect('[Agents 0 (all)]')
            ui.send('q')
            ui.finish()
        assert json.loads(run('agents', '--json')) == []
        assert Path(job['worktree']).is_dir()
    finally:
        (root / 'release').touch()
        for unfinished in json.loads(run('agents', '--json')):
            if unfinished['state'] in ('starting', 'running', 'interrupting'):
                run('agent-log', unfinished['id'], '--follow')


if __name__ == '__main__':
    if sys.argv[1] == 'agent':
        fixture_agent()
    else:
        with tempfile.TemporaryDirectory(prefix='gsadv-agent-test-') as tmp:
            check(str(Path(sys.argv[1]).resolve()), Path(tmp))
        print('Agent run and worktree checks passed')
