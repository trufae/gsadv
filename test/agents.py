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
        print('Partial implementation notes')
        print('Fixture error', file=sys.stderr, flush=True)
        sys.exit(7)
    if mode == 'hold':
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        print('Agent ready to interrupt', file=sys.stderr, flush=True)
    elif mode in ('report', 'report-existing'):
        assert 'Fixture report evidence' in prompt
        advisory = Path('ADVISORY.md')
        if mode == 'report':
            assert not advisory.exists()
            advisory.write_text('Fixture advisory draft')
        else:
            assert advisory.read_text() == 'Repository advisory'
            os.utime(advisory, None)
        print('Verdict: confirmed\nReason: Fixture validation.', flush=True)
        print('Report worktree ready', file=sys.stderr, flush=True)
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


def fixture_claude():
    assert sys.argv[2:] == ['-p', '--resume', 'fixture-session', '--permission-mode',
                            'acceptEdits', '--output-format', 'stream-json', '--verbose']
    assert 'Continue where it stopped' in sys.stdin.read()
    assert Path('pending-edit').read_text() == 'Keep this change'
    Path('resumed').write_text('Saved in the original worktree')
    print(json.dumps({'type': 'result', 'result': 'Continued implementation.'}))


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
    *"/issues/42/comments?"*) ;;
    *"/issues/42"*) printf 'Fixture issue evidence\\n' ;;
esac
""")
    gh.chmod(0o700)
    claude = root / 'claude'
    claude.write_text('#!/bin/sh\nexec ' + shlex.join([sys.executable, str(Path(__file__).resolve()), 'claude']) + ' "$@"\n')
    claude.chmod(0o700)

    def git(*args, cwd=repo):
        return subprocess.check_output(['git', *args], cwd=cwd, env=env, text=True).strip()

    def run(*args, cwd=repo, mode='', expected=0, overrides=None):
        result = subprocess.run([binary, *args], cwd=cwd, env=env | {'AGENT_MODE': mode} | (overrides or {}),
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
        assert json.loads(run('agents', '--running', '--detached', '--json', cwd=root))[0]['id'] == job['id']
        assert job_info(job)['state'] == 'running'
        worktree = Path(job['worktree'])
        assert worktree.parent == (root / 'work trees').resolve()
        assert worktree.stat().st_mode & 0o777 == 0o700
        assert git('branch', '--show-current', cwd=worktree) == job['branch']
        progress = ('agent-log', job['id'])
        wait_for(lambda: run(*progress, cwd=root), lambda s: 'Agent is checking' in s)
        wait_for(lambda: run(*progress, '--stdout', cwd=root), lambda s: 'Implementation is ready' in s)
        assert worktree.joinpath('tracked.txt').read_text() == 'implementation\n'
        assert tracked.read_text() == 'uncommitted\n'
        run('agent-delete', job['id'], '--yes', expected=1)
        parallel = json.loads(run('issue-fix', '42', '--worktree', '--detach', '--json', mode='hold'))
        assert parallel['worktree'] != job['worktree'] and parallel['branch'] != job['branch']
        wait_for(lambda: run('agent-log', parallel['id']), lambda s: 'ready to interrupt' in s)
        run('agent-stop', parallel['id'])
        run('agent-log', parallel['id'], '--follow')
        assert job_info(parallel)['state'] == 'interrupted'
        assert job_info(job)['state'] == 'running'
        run('agent-delete', parallel['id'], '--yes')
        (root / 'release').touch()
        assert 'Implementation summary saved' in run(*progress, '--follow', cwd=root)
        assert job_info(job)['state'] == 'completed'
        assert json.loads(run('agents', '--running', '--detached', '--json')) == []
        assert job['id'] in run('agents', '--detached')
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
        local = json.loads(run('review', 'HEAD', '--detach', '--json', mode='fail'))
        run('agent-log', local['id'], '--follow')
        assert local['project'] == str(repo.resolve())
        # Both tabs start scoped to the selected repository and toggle independently.
        with Terminal(binary, root, 'tui', env | {'AGENT_MODE': 'fail'}, size=(140, 30), repo='other/repo') as ui:
            ui.expect('github:github.com/other/repo')
            ui.send('L')
            ui.expect('[Failed 0 (all)]')
            ui.send('P')
            ui.expect('[Failed 2 (all) · all projects]')
            ui.expect(ISSUE)
            ui.send('h')
            ui.expect('[Agents 0 (all)]')
            ui.send('P')
            ui.expect('[Agents 2 (all) · all projects]')
            ui.expect(local['id'])
            ui.send('P')
            ui.expect('[Agents 0 (all)]')
            ui.send('L')
            ui.expect('[Failed 2 (all) · all projects]')
            ui.send('P')
            ui.expect('[Failed 0 (all)]')
            # Retrying another project's task must not reveal it in the scoped Agents tab.
            ui.send('PT')
            ui.expect('r retry in background')
            ui.send('r')
            ui.expect('in another project')
            ui.send('h')
            ui.expect('[Agents 0 (all)]')
            ui.send('q')
            ui.finish()
        retry = json.loads(run('agents', '--json'))[0]
        assert retry['id'] != local['id'] and retry['project'] == local['project']
        run('agent-log', retry['id'], '--follow')
        run('agent-delete', retry['id'], '--yes')
        run('agent-delete', local['id'], '--yes')
        # A fresh UI finds a failed task and can resume its saved output directly.
        with Terminal(binary, repo, 'tui', env | {'PAGER': 'cat'}, size=(140, 30), controlling=True) as ui:
            ui.expect('Reports')
            ui.send('L')
            ui.expect('[Failed 1 (all)]')
            ui.expect('r resume')
            ui.expect('T retry')
            ui.send('>')
            ui.expect('[Failed 1 (failed)]')
            ui.send('\n')
            ui.expect('Fixture error')
            ui.send('H')
            ui.expect('[commits ')
            ui.send('L')
            ui.expect('[Failed 1 (failed)]')
            ui.expect('Fixture error')
            ui.send('r')
            ui.expect('Partial implementation notes')
            ui.expect('Press Enter to return')
            ui.send('\n')
            ui.expect('[Failed 1 (failed)]')
            ui.send('qq')
            ui.finish()
        assert len(json.loads(run('agents', '--json'))) == 1
        prompt = Path(job['recovery']) / 'prompt.txt'
        original = prompt.read_text()
        editor = root / 'edit-prompt'
        editor.write_text('#!/bin/sh\necho "Revised instructions" >> "$1"\n')
        editor.chmod(0o700)
        with Terminal(binary, repo, 'tui', env | {'EDITOR': str(editor)}, size=(140, 30), controlling=True) as ui:
            ui.expect('Reports')
            ui.send('L')
            ui.expect('T retry')
            ui.send('T')
            ui.expect('e edit saved prompt')
            ui.send('e')
            ui.expect('e edit revised prompt')
            ui.send('q')
            ui.expect('[Failed 1 (all)]')
            assert prompt.read_text() == original and len(json.loads(run('agents', '--json'))) == 1
            ui.send('T')
            ui.expect('e edit saved prompt')
            ui.send('e')
            ui.expect('e edit revised prompt')
            ui.send('a')
            ui.expect('Choose agent for this run')
            ui.send('5')
            ui.expect('Custom agent for this run')
            ui.send('\x15cat\n')
            ui.expect('change agent (cat)')
            ui.send('r')
            ui.expect('[Agents 2 (all)]')
            ui.send('q')
            ui.finish()
        retried = json.loads(run('agents', '--json'))[0]
        run('agent-log', retried['id'], '--follow')
        assert job_info(retried)['state'] == 'completed' and retried['agent'] == 'cat'
        assert 'Revised instructions' in (Path(retried['recovery']) / 'reply.txt').read_text()
        assert prompt.read_text() == original
        run('agent-delete', retried['id'], '--yes')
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
            ui.send('\x06')
            ui.expect('Current checkout')
            choices = ui.expect('b worktree background')
            assert 'Foreground' in choices
            ui.send('b\n')
            screen = ui.expect('Started background run')
            assert '[issues ' in screen, screen
            ui.send('W')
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
            ui.send('Lh')
            ui.expect('[Agents 0 (all)]')
            ui.expect(f'{"DATE":<10} {"STATE":<12} TASK / TARGET')
            ui.send('P')
            ui.expect('[Agents 1 (all) · all projects]')
            started = time.strftime('%Y-%m-%d', time.localtime(job['started']))
            ui.expect(f'{started} {"running":<12} issue-fix {ISSUE}')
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
            ui.expect('[Agents 0 (all) · all projects]')
            ui.send('q')
            ui.finish()
        assert json.loads(run('agents', '--json')) == []
        assert Path(job['worktree']).is_dir()

        with subprocess.Popen([binary, 'issue-fix', ISSUE, '--worktree'], cwd=repo, env=env | {'AGENT_MODE': 'hold'},
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True) as foreground:
            job = wait_for(lambda: json.loads(run('agents', '--json')), bool)[0]
            assert not job['detached'] and job['cwd'] == job['worktree'], job
            assert job['id'] in run('agents', '--running')
            assert json.loads(run('agents', '--running', '--detached', '--json')) == []
            wait_for(lambda: run('agent-log', job['id']), lambda s: 'ready to interrupt' in s)
            run('agent-stop', job['id'], cwd=root)
            stdout, stderr = foreground.communicate(timeout=10)
            assert foreground.returncode == 130 and 'Interrupted.' in stderr, (stdout, stderr)
            assert job_info(job)['state'] == 'interrupted'
            run('agent-delete', job['id'], '--yes', cwd=root)
            assert Path(job['recovery']).is_dir()
        worktree = Path(job['worktree'])
        (worktree / 'pending-edit').write_text('Keep this change')
        (Path(job['recovery']) / 'claude.jsonl').write_text(
            json.dumps({'type': 'system', 'subtype': 'init', 'session_id': 'fixture-session'}) + '\n')
        continued = run('continue', job['recovery'], cwd=root, overrides={'GSADV_AI': 'claude -p'})
        assert 'Continued implementation.' in continued
        assert (worktree / 'resumed').read_text() == 'Saved in the original worktree'
        assert not (root / 'resumed').exists()

        # Report fixes keep their artifacts by the report. An existing advisory in
        # the new checkout must survive even when its timestamp is recent.
        for mode in ('report', 'report-existing'):
            if mode == 'report-existing':
                (repo / 'ADVISORY.md').write_text('Repository advisory')
                git('add', 'ADVISORY.md')
                git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                    'commit', '-qm', 'Fixture advisory')
            finding = root / mode
            finding.mkdir()
            report = finding / 'REPORT.md'
            report.write_text('Fixture report evidence\n')
            job = json.loads(run('fix', str(report), '--worktree', '--detach', '--json', mode=mode))
            wait_for(lambda: run('agent-log', job['id']), lambda s: 'Report worktree ready' in s)
            assert (finding / 'WIP.txt').is_file()
            (root / 'release').touch()
            run('agent-log', job['id'], '--follow')
            (root / 'release').unlink()
            assert job_info(job)['state'] == 'completed'
            assert (finding / 'RESULT.md').read_text().startswith('Verdict: confirmed')
            assert not (finding / 'WIP.txt').exists()
            if mode == 'report':
                assert (finding / 'ADVISORY.md').read_text() == 'Fixture advisory draft'
                # Opening an older fix in Agents must preserve the newer result and run log.
                (finding / 'RESULT.md').write_text('Newer result')
                (finding / 'WIP.txt').write_text('Current run log')
                with Terminal(binary, repo, 'tui', env | {'PAGER': 'cat'}, size=(140, 30), controlling=True) as ui:
                    ui.expect('Reports')
                    ui.send('Lh')
                    ui.expect(job['id'])
                    ui.send('r')
                    ui.expect('Reason: Fixture validation.')
                    ui.expect('Press Enter to return')
                    ui.send('\n')
                    ui.expect(job['id'])
                    ui.send('q')
                    ui.finish()
                assert (finding / 'RESULT.md').read_text() == 'Newer result'
                assert (finding / 'WIP.txt').read_text() == 'Current run log'
            else:
                worktree = Path(job['worktree'])
                assert (worktree / 'ADVISORY.md').read_text() == 'Repository advisory'
                assert not (finding / 'ADVISORY.md').exists()
    finally:
        (root / 'release').touch()
        for unfinished in json.loads(run('agents', '--json')):
            if unfinished['state'] in ('starting', 'running', 'interrupting'):
                run('agent-log', unfinished['id'], '--follow')


if __name__ == '__main__':
    if sys.argv[1] == 'agent':
        fixture_agent()
    elif sys.argv[1] == 'claude':
        fixture_claude()
    else:
        with tempfile.TemporaryDirectory(prefix='gsadv-agent-test-') as tmp:
            check(str(Path(sys.argv[1]).resolve()), Path(tmp))
        print('Agent run and worktree checks passed')
