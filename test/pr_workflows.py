#!/usr/bin/env python3
"""Exercise PR/MR merge and quick review with local Git and stub agents and forge."""

import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time

from credits import Terminal


PR = 'https://github.com/owner/repo/pull/42'
TOPIC = 'Keep the compatible parser behavior'
SUBJECT = 'Add the compatible parser behavior'
DESCRIPTION = 'The parser should keep accepting fixtures.'
DIFF = 'diff --git a/parser.txt b/parser.txt\n-old parser\n+compatible parser'
REVIEW = 'Please include a fixture covering the old parser behavior.'


def forge():
    args = sys.argv[2:]
    endpoint = next(arg for arg in args if arg.startswith('repos/'))
    root = Path(os.environ['PR_FIXTURE'])
    if '--method' in args:
        assert endpoint == 'repos/owner/repo/issues/42/comments' and args[args.index('--method') + 1] == 'POST'
        (root / 'posted').write_text(Path(args[args.index('--input') + 1]).read_text())
        print(PR + '#issuecomment-1')
    elif '/issues?' in endpoint:
        assert '.user.login' in args[args.index('--jq') + 1]
        print(f'{PR}\t42\tPR\topen\tCompatible parser\t0\t2026-01-01T00:00:00Z\tparser-dev')
    elif endpoint.startswith('repos/owner/repo/issues/42/comments?'):
        print(json.dumps(dict(author='alice', created_at='2026-01-01T00:00:00Z', body='Fixture discussion')))
        posted = root / 'posted'
        if posted.exists():
            print(json.dumps(dict(author='reviewer', created_at='2026-01-01T00:00:01Z',
                                  body=json.loads(posted.read_text())['body'])))
    elif endpoint.startswith('repos/owner/repo/pulls/42/comments?'):
        return
    elif endpoint == 'repos/owner/repo/pulls/42':
        kind = 'diff' if any(f'Accept: application/vnd.github.{fmt}' in args for fmt in ('diff', 'patch')) else 'description'
        with (root / 'reads').open('a') as log:
            print(kind, file=log)
        if kind == 'diff':
            print(DIFF)
        elif '--jq' in args:
            print(DESCRIPTION)
        else:
            print(json.dumps({'body': DESCRIPTION}))
    elif not endpoint.endswith('/security-advisories'):
        raise AssertionError(args)


def agent():
    prompt = sys.stdin.read()
    if prompt.startswith('Review pull request') or 'Write a quick review' in prompt:
        assert DESCRIPTION in prompt and DIFF in prompt, prompt
        print(REVIEW)
        return
    assert TOPIC in prompt and 'git merge --squash' in prompt, prompt
    parser = Path('parser.txt')
    if 'https://gitlab.com/' in prompt:
        assert '<<<<<<< HEAD' in parser.read_text()
        parser.write_text('compatible parser and local behavior\n')
        subprocess.run(['git', 'add', '--', str(parser)], check=True)
    else:
        assert parser.read_text() == 'compatible parser\n'
        assert Path('fixture.txt').read_text() == 'new fixture\n'
        assert subprocess.check_output(['git', 'diff', '--cached', '--name-only'], text=True).splitlines() == [
            'fixture.txt', 'parser.txt']
        release = Path(os.environ['PR_FIXTURE']) / 'release'
        deadline = time.monotonic() + 20
        print('Waiting for merge test', file=sys.stderr, flush=True)
        while not release.exists():
            assert time.monotonic() < deadline
            time.sleep(.025)
    print(f'Commit message:\n{SUBJECT}')


def check(binary, root):
    repo = root / 'repo'
    repo.mkdir()
    upstream = root / 'upstream'
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(('GSADV_', 'GHADV_', 'GIT_AUTHOR_', 'GIT_COMMITTER_'))
           and k not in ('GH_HOST', 'GITLAB_HOST')}
    cmd = shlex.join([sys.executable, str(Path(__file__).resolve())])
    env.update(TMPDIR=str(root), XDG_STATE_HOME=str(root / 'state'), XDG_CACHE_HOME=str(root / 'cache'),
               PATH=str(root) + os.pathsep + env['PATH'], PR_FIXTURE=str(root), EDITOR='true',
               GSADV_AI=cmd + ' agent', GSADV_WORKTREE_DIR=str(root / 'worktrees'),
               GIT_CONFIG_GLOBAL=str(root / 'gitconfig'), GIT_CONFIG_NOSYSTEM='1',
               GIT_SSH_VARIANT='ssh', GIT_SSH_COMMAND=shlex.quote(str(root / 'fixture-ssh')))
    for name, body in [('gh', f'exec {cmd} forge "$@"'),
                       ('fixture-ssh', 'exec git-upload-pack "$PR_FIXTURE/upstream"')]:
        (root / name).write_text('#!/bin/sh\n' + body + '\n')
        (root / name).chmod(0o700)

    def git(*args, cwd=repo):
        return subprocess.check_output(['git', *args], cwd=cwd, env=env, text=True).strip()

    def check_attribution(cwd=repo):
        assert git('log', '-1', '--format=%an <%ae>%n%cn <%ce>', cwd=cwd).splitlines() == [
            'Parser Author <parser@example.invalid>',
            'Fixture <fixture@example.invalid>',
        ]
        trailers = git('log', '-1', '--format=%(trailers:key=Co-authored-by)', cwd=cwd)
        assert trailers.splitlines() == [
            'Co-authored-by: Fixture Author <fixture-author@example.invalid>',
            'Co-authored-by: Fixture Reviewer <reviewer@example.invalid>',
        ]

    def run(*args, expected=0):
        result = subprocess.run([binary, *args], cwd=repo, env=env, input='', capture_output=True,
                                text=True, timeout=15)
        assert result.returncode == expected, (args, result.stdout, result.stderr)
        return result.stdout + result.stderr if expected else result.stdout

    git('init', '-q', '-b', 'main')
    git('init', '-q', '--bare', str(upstream))
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    git('config', 'commit.gpgsign', 'false')
    git('remote', 'add', 'origin', 'git@github.com:owner/repo.git')
    git('remote', 'add', 'gitlab', 'git@gitlab.com:group/repo.git')
    parser = repo / 'parser.txt'
    parser.write_text('old parser\n')
    git('add', 'parser.txt')
    git('commit', '-qm', 'Add the parser')
    base = git('rev-parse', 'HEAD')
    git('switch', '-qc', 'feature')
    parser.write_text('compatible parser\n')
    git('commit', '-qa', '--author', 'Parser Author <parser@example.invalid>', '-m', 'Update the parser')
    (repo / 'fixture.txt').write_text('new fixture\n')
    git('add', 'fixture.txt')
    git('commit', '-q', '--author', 'Fixture Author <fixture-author@example.invalid>', '-m', 'Add a fixture',
        '-m', 'Co-authored-by: Fixture Reviewer <reviewer@example.invalid>\n'
              'Co-authored-by: Parser Author <parser@example.invalid>')
    git('push', '-q', str(upstream), 'feature:refs/pull/42/head', 'feature:refs/merge-requests/42/head')
    git('switch', '-q', 'main')

    draft = json.loads(run('pr-review', '42', '--quick', '--batch', '--json'))
    assert 'old parser behavior' in Path(draft['file']).read_text()
    assert (root / 'reads').read_text().splitlines() == ['description', 'diff']

    parser.write_text('uncommitted local changes\n')
    assert 'Clean the tracked changes' in run('pr-merge', PR, expected=1)
    assert parser.read_text() == 'uncommitted local changes\n' and git('rev-parse', 'HEAD') == base

    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.expect('2026-01-01')
        ui.expect('@parser-dev')
        ui.send('a')
        menu = ui.expect('Choose a key')
        assert 'M merge with AI' in menu and 'Q quick review' in menu
        ui.send(',')
        ui.expect('Settings |')
        ui.expect('ai_execution (global)=foreground')
        ui.send('j' * 8 + '\n')
        ui.expect('Set ai_execution (global)')
        ui.send('2')
        ui.expect('Saved ai_execution (global).')
        assert git('config', '--global', '--get', 'gsadv.ai-execution') == 'background'
        assert not (repo / '.gsadv.ini').exists()
        ui.send('q')
        ui.expect('[PRs 1 (open)]')
        ui.send('a')
        ui.expect('Choose a key')
        ui.send('M')
        ui.expect('AI run [Merge with AI')
        ui.expect('Execution    Background')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(TOPIC + '\n')
        ui.expect('AI run [')
        ui.send('c\n')
        screen = ui.expect('Started background run')
        assert '[PRs 1 (open)]' in screen, screen
        merge, = json.loads(run('agents', '--running', '--json'))
        assert merge['target'] == PR and merge['detached'] and Path(merge['worktree']).is_dir(), merge
        ui.send('H\t\t')
        ui.expect('🤖 Merge in progress | W agent')
        ui.send('Q')
        ui.expect('Execution    Background')
        ui.send('\n')
        screen = ui.expect('Started background run')
        assert '[PRs 1 (open)]' in screen, screen
        ui.send('H\t\t')
        ui.expect('🤖 Merge in progress | W agent')
        ui.send('W')
        ui.expect(merge['id'])
        (root / 'release').touch()
        assert '✅ Squashed' in run('agent-log', merge['id'], '--follow')
        ui.send('H\t\t')
        ui.expect('✅ Merge completed | W agent')
        ui.send('z')
        ui.expect('+compatible parser')
        ui.send('q')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()

    assert parser.read_text() == 'uncommitted local changes\n' and git('rev-parse', 'HEAD') == base
    worktree = Path(merge['worktree'])
    assert git('log', '-1', '--format=%s', cwd=worktree) == SUBJECT
    check_attribution(worktree)
    assert git('rev-list', '--count', f'{base}..HEAD', cwd=worktree) == '1'
    assert git('rev-parse', 'HEAD^', cwd=worktree) == base
    assert git('status', '--porcelain', cwd=worktree) == ''
    assert '✅ Squashed' in run('resume', merge['recovery'])

    (root / 'release').unlink()
    stopped = json.loads(run('pr-merge', PR, TOPIC, '--worktree', '--detach', '--json'))
    deadline = time.monotonic() + 10
    while 'Waiting for merge test' not in run('agent-log', stopped['id']):
        assert time.monotonic() < deadline
        time.sleep(.05)
    run('agent-stop', stopped['id'])
    run('agent-log', stopped['id'], '--follow')
    assert json.loads(run('agent-show', stopped['id'], '--json'))['state'] == 'interrupted'
    assert git('rev-parse', 'HEAD', cwd=stopped['worktree']) == base
    assert git('diff', '--cached', '--name-only', cwd=stopped['worktree']).splitlines() == ['fixture.txt', 'parser.txt']

    parser.write_text('local behavior\n')
    git('commit', '-qam', 'Keep local behavior')
    base = git('rev-parse', 'HEAD')
    out = run('pr-merge', 'https://gitlab.com/group/repo/-/merge_requests/42', TOPIC)
    assert '✅ Squashed https://gitlab.com/' in out, out
    assert git('rev-parse', 'HEAD^') == base and git('log', '-1', '--format=%s') == SUBJECT
    check_attribution()
    assert parser.read_text() == 'compatible parser and local behavior\n'
    assert git('status', '--porcelain') == '' and git('for-each-ref', 'refs/gsadv') == ''

    env.update(XDG_CACHE_HOME=str(root / 'queue-cache'), GSADV_AI_QUICK_LAUNCH='direct',
               EDITOR='printf "Edited fixture review\\n" >')
    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('/')
        ui.expect('Filter text')
        ui.send('Compatible parser\n')
        ui.expect('/Compatible parser')
        ui.send('\n')
        ui.expect(DESCRIPTION)
        ui.send('\t')
        ui.expect('Fixture discussion')
        ui.send('Q')
        ui.expect('Agent run ')
        screen = ui.expect('Fixture discussion')
        assert '[PRs 1 (open)]' in screen and 'Preview ' + PR in screen, screen
        ui.expect('Unposted draft · u opens it, then p confirms posting')
        assert not (root / 'posted').exists()
        ui.send('u')
        ui.expect('old parser behavior')
        ui.send('e')
        ui.expect('Edited fixture review')
        ui.send('p')
        ui.expect('Post comment for ' + PR)
        assert not (root / 'posted').exists()
        ui.send('y')
        ui.expect('No review drafts for this source')
        assert json.loads((root / 'posted').read_text()) == {'body': 'Edited fixture review\n'}
        ui.send('O')
        ui.expect('[PRs 1 (open)]')
        ui.expect(DESCRIPTION)
        ui.send('\t')
        ui.expect('Edited fixture review')
        ui.send('q')
        ui.expect('/Compatible parser')
        ui.send('q')
        ui.finish()

    # CLI submission consumes the same persistent edit as the TUI queue.
    queued = json.loads(run('pr-review', PR, '--quick', '--batch', '--json'))
    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('u')
        ui.expect('old parser behavior')
        ui.send('e')
        ui.expect('Edited fixture review')
        ui.send('q')
        ui.finish()
    run('post-review', queued['session'], '--yes')
    assert json.loads((root / 'posted').read_text()) == {'body': 'Edited fixture review'}

    env.update(EDITOR='true', GSADV_AI_EXECUTION='foreground')
    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('\n')
        ui.expect(DESCRIPTION)
        ui.send('\t')
        ui.expect('Edited fixture review')
        ui.send('R')
        ui.expect('Execution    Foreground')
        ui.send('\n')
        ui.expect('Post this comment to ' + PR)
        ui.expect(REVIEW)
        assert json.loads((root / 'posted').read_text()) == {'body': 'Edited fixture review'}
        ui.send('y\n')
        ui.expect(f'Comment posted: {PR}#issuecomment-1')
        ui.expect('Press Enter to return')
        ui.send('\n')
        ui.expect('[Comments]')
        ui.expect(REVIEW)
        assert json.loads((root / 'posted').read_text()) == {'body': REVIEW}
        ui.send('qq')
        ui.finish()


if __name__ == '__main__':
    if sys.argv[1] == 'forge':
        forge()
    elif sys.argv[1] == 'agent':
        agent()
    else:
        with tempfile.TemporaryDirectory(prefix='gsadv-pr-test-') as tmp:
            check(str(Path(sys.argv[1]).resolve()), Path(tmp))
        print('PR/MR merge and quick review checks passed')
