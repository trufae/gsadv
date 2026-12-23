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
MR = 'https://gitlab.com/group/repo/-/merge_requests/42'
TOPIC = 'Keep the compatible parser behavior'
SUBJECT = 'Add the compatible parser behavior'
FOLLOW_UP = 'Handle the review feedback'
OTHER_AUTHOR = "Alex O'Neil <alex+review@example.invalid>"
DESCRIPTION = 'The parser should keep accepting fixtures.'
DIFF = 'diff --git a/parser.txt b/parser.txt\n-old parser\n+compatible parser'
REVIEW = 'Please include a fixture covering the old parser behavior.'


def forge():
    args = sys.argv[2:]
    endpoint = next(arg for arg in args if arg.startswith(('repos/', 'projects/')))
    root = Path(os.environ['PR_FIXTURE'])
    if endpoint == 'projects/group%2Frepo/merge_requests/42':
        assert '--method' not in args
        print(json.dumps(dict(title='Compatible parser', description=DESCRIPTION,
                              diff_refs={'base_sha': (root / 'base').read_text()})))
    elif '--method' in args:
        assert endpoint == 'repos/owner/repo/issues/42/comments' and args[args.index('--method') + 1] == 'POST'
        if (root / 'reject-post').exists():
            sys.exit('HTTP 403: posting denied')
        (root / 'posted').write_text(Path(args[args.index('--input') + 1]).read_text())
        with (root / 'posts').open('a') as log:
            print('POST', file=log)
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
        print(json.dumps(dict(author='bob', created_at='2026-01-01T00:00:02Z', body='Keep the old syntax too.',
                              path='parser.txt', line=1)))
    elif endpoint == 'repos/owner/repo/pulls/42/reviews?per_page=100':
        assert '--paginate' in args
        print(json.dumps(dict(author='carol', created_at='2026-01-01T00:00:03Z', body='Review summary')))
    elif endpoint == 'repos/owner/repo/pulls/42':
        kind = 'diff' if any(f'Accept: application/vnd.github.{fmt}' in args for fmt in ('diff', 'patch')) else 'description'
        with (root / 'reads').open('a') as log:
            print(kind, file=log)
        if kind == 'diff':
            print(DIFF)
        elif '--jq' in args:
            print(DESCRIPTION)
        else:
            print(json.dumps(dict(title='Compatible parser', body=DESCRIPTION,
                                  base={'sha': (root / 'base').read_text()})))
    elif not endpoint.endswith('/security-advisories'):
        raise AssertionError(args)


def agent():
    prompt = sys.stdin.read()
    if prompt.startswith('Review pull request') or 'Write a quick review' in prompt:
        assert DESCRIPTION in prompt and DIFF in prompt, prompt
        if os.environ.get('PR_FIXTURE_CONTEXT'):
            assert os.environ['PR_FIXTURE_CONTEXT'] in prompt, prompt
        print(os.environ.get('PR_FIXTURE_REVIEW', REVIEW))
        return
    assert TOPIC in prompt, prompt
    branch = subprocess.check_output(['git', 'symbolic-ref', 'HEAD'], text=True).strip()
    mode = 'Separate worktree' if branch.startswith('refs/heads/gsadv/') else 'Current checkout'
    assert f'{mode}: {Path.cwd()}\nTarget branch: {branch}\n' in prompt, prompt
    assert 'another worktree, branch or clone' in prompt
    if os.environ.get('PR_FIXTURE_SWITCH'):
        subprocess.run(['git', 'switch', '-qc', 'unexpected'], check=True)
        print(f'Commit message:\n{SUBJECT}')
        return
    parser = Path('parser.txt')
    if prompt.startswith('Resolve only the conflicts'):
        assert 'Conflicted paths:\nparser.txt' in prompt and not Path('fixture.txt').exists()
        if os.environ.get('PR_FIXTURE_MARKERS'):
            subprocess.run(['git', 'add', '--', str(parser)], check=True)
            print('Resolved')
            return
        assert '<<<<<<< HEAD' in parser.read_text()
        parser.write_text('compatible parser and local behavior\n')
        subprocess.run(['git', 'add', '--', str(parser)], check=True)
        print('Resolved')
        return
    assert 'staged the rebased result' in prompt
    if 'https://gitlab.com/' in prompt:
        assert parser.read_text() == 'compatible parser and local behavior\n'
        assert Path('fixture.txt').read_text() == 'new fixture\n'
    else:
        assert parser.read_text() in ('compatible parser\n', 'compatible parser and local behavior\n')
        assert Path('fixture.txt').read_text() == 'new fixture\n'
        assert subprocess.check_output(['git', 'diff', '--cached', '--name-only'], text=True).splitlines() == [
            'fixture.txt', 'parser.txt'] + (['resolution.txt'] if '/pull/43' in prompt else [])
        if 'Follow-up message:' in prompt:
            assert 'Fixture discussion' in prompt and 'Keep the old syntax too.' in prompt, prompt
            if not os.environ.get('PR_FIXTURE_EMPTY'):
                parser.write_text(parser.read_text().rstrip() + ' and old syntax\n')
                subprocess.run(['git', 'add', '--', str(parser)], check=True)
            print(f'Commit message:\n{SUBJECT}\n\nFollow-up message:\n{FOLLOW_UP}')
            return
        if os.environ.get('PR_FIXTURE_UNSTAGED'):
            parser.write_text('unverified cleanup\n')
            print('Left the follow-up unstaged.')
            return
        release = Path(os.environ['PR_FIXTURE']) / 'release'
        deadline = time.monotonic() + 20
        print('Waiting for merge test', file=sys.stderr, flush=True)
        while not release.exists():
            assert time.monotonic() < deadline
            time.sleep(.025)
    print(f'Commit message:\n{SUBJECT}')


def chat():
    assert len(sys.argv) == 3 and all(os.isatty(fd) for fd in (0, 1, 2))
    root = Path(os.environ['PR_FIXTURE'])
    (root / 'chat').write_text(json.dumps({'cwd': os.getcwd(), 'prompt': sys.argv[2]}))
    print('Interactive chat ready', flush=True)
    assert input() == 'Show me the history'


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
               GSADV_AI=cmd + ' agent', GSADV_AI_CHAT=cmd + ' chat', GSADV_WORKTREE_DIR=str(root / 'worktrees'),
               GIT_CONFIG_GLOBAL=str(root / 'gitconfig'), GIT_CONFIG_NOSYSTEM='1',
               GIT_SSH_VARIANT='ssh', GIT_SSH_COMMAND=shlex.quote(str(root / 'fixture-ssh')))
    for name, body in [('gh', f'exec {cmd} forge "$@"'),
                       ('glab', f'exec {cmd} forge "$@"'),
                       ('fixture-ssh', 'exec git-upload-pack "$PR_FIXTURE/upstream"')]:
        (root / name).write_text('#!/bin/sh\n' + body + '\n')
        (root / name).chmod(0o700)

    def git(*args, cwd=repo):
        return subprocess.check_output(['git', *args], cwd=cwd, env=env, text=True).strip()

    def check_attribution(cwd=repo, revision='HEAD'):
        assert git('log', '-1', '--format=%an <%ae>%n%cn <%ce>', revision, cwd=cwd).splitlines() == [
            'Parser Author <parser@example.invalid>',
            'Fixture <fixture@example.invalid>',
        ]
        trailers = git('log', '-1', '--format=%(trailers:key=Co-authored-by)', revision, cwd=cwd)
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
    (root / 'base').write_text(base)
    git('switch', '-qc', 'feature')
    parser.write_text('compatible parser\n')
    git('commit', '-qa', '--author', 'Parser Author <parser@example.invalid>', '-m', 'Update the parser')
    (repo / 'fixture.txt').write_text('new fixture\n')
    git('add', 'fixture.txt')
    git('commit', '-q', '--author', 'Fixture Author <fixture-author@example.invalid>', '-m', 'Add a fixture',
        '-m', 'Co-authored-by: Fixture Reviewer <reviewer@example.invalid>\n'
              'Co-authored-by: Parser Author <parser@example.invalid>')
    head = git('rev-parse', 'HEAD')
    git('push', '-q', str(upstream), 'feature:refs/pull/42/head', 'feature:refs/merge-requests/42/head')
    git('switch', '-q', 'main')

    # A merged side branch may include hand edits made in the merge commit.
    git('switch', '-qc', 'combined', base)
    git('merge', '--no-ff', '--no-commit', 'feature')
    (repo / 'resolution.txt').write_text('manual merge edit\n')
    git('add', 'resolution.txt')
    git('commit', '-qm', 'Merge feature with a manual edit')
    git('push', '-q', str(upstream), 'combined:refs/pull/43/head')
    git('switch', '-q', 'main')
    (repo / '.git' / 'info' / 'exclude').write_text('resolution.txt\n')
    (repo / 'resolution.txt').write_text('ignored local data\n')
    assert 'untracked or ignored' in run('pr-merge', '43', TOPIC, expected=1)
    assert (repo / 'resolution.txt').read_text() == 'ignored local data\n'
    assert git('status', '--porcelain') == ''
    (repo / 'resolution.txt').unlink()
    (root / 'release').touch()
    combined = json.loads(run('pr-merge', '43', TOPIC, '--worktree', '--detach', '--json'))
    assert '✅ Squashed' in run('agent-log', combined['id'], '--follow')
    assert git('rev-parse', 'HEAD^{tree}', cwd=combined['worktree']) == git('rev-parse', 'combined^{tree}')
    assert git('log', '-1', '--format=%P', cwd=combined['worktree']) == base
    (root / 'release').unlink()

    draft = json.loads(run('pr-review', '42', '--quick', '--batch', '--json'))
    assert 'old parser behavior' in Path(draft['file']).read_text()
    assert (root / 'reads').read_text().splitlines() == ['description', 'diff']

    parser.write_text('uncommitted local changes\n')
    assert 'Clean the tracked changes' in run('pr-merge', PR, expected=1)
    assert 'No unfinished squash' in run('pr-merge', PR, '--reuse-squash', expected=1)
    assert 'cannot be used with --worktree' in run('pr-merge', PR, '--reuse-squash', '--worktree', expected=1)
    assert parser.read_text() == 'uncommitted local changes\n' and git('rev-parse', 'HEAD') == base

    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.expect('2026-01-01')
        ui.expect('@parser-dev')
        ui.send('a')
        menu = ui.expect('Choose a key')
        assert 'M squash and commit locally' in menu and 'Q quick review' in menu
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
        ui.expect('Commit directly to main in this worktree')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(TOPIC + '\n')
        ui.expect('AI run [')
        ui.send('c')
        choices = ui.expect('2 Create a new worktree')
        assert 'Choose merge destination' in choices and '1 Commit directly to main' in choices
        ui.send('q')
        panel = ui.expect(TOPIC)
        assert 'Commit directly to main' in panel and 'Execution    Background' in panel
        assert 'b worktree background' not in panel
        ui.send('c')
        ui.expect('Choose merge destination')
        ui.send('j\n')
        ui.expect('New worktree, separate branch (main stays unchanged)')
        ui.expect('Execution    Background')
        ui.send('\n')
        screen = ui.expect('Started background run')
        assert '[PRs 1 (open)]' in screen, screen
        merge, = json.loads(run('agents', '--running', '--json'))
        assert merge['target'] == PR and merge['detached'] and Path(merge['worktree']).is_dir(), merge
        ui.send('H\t\t')
        ui.expect('🤖 Merge in progress · separate worktree | W agent')
        ui.send('Q')
        ui.expect('Execution    Background')
        ui.send('\n')
        screen = ui.expect('Started background run')
        assert '[PRs 1 (open)]' in screen, screen
        ui.send('H\t\t')
        ui.expect('🤖 Merge in progress · separate worktree | W agent')
        ui.send('W')
        ui.expect(merge['id'])
        (root / 'release').touch()
        assert '✅ Squashed' in run('agent-log', merge['id'], '--follow')
        ui.send('H\t\t')
        ui.expect('✅ Merge completed · separate worktree | W agent')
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
    result = run('resume', merge['recovery'])
    assert '✅ Squashed' in result and 'The original branch was left unchanged.' in result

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

    # First run leaves both a staged squash and edits to the same file. A fresh
    # attempt must preserve both, and inspection should find the first reply.
    parser.write_text('old parser\n')
    env['PR_FIXTURE_UNSTAGED'] = '1'
    failed = json.loads(run('pr-merge', PR, TOPIC, '--detach', '--json'))
    assert failed['branch'] == 'main' and not failed['worktree']
    assert 'unstaged tracked changes' in run('agent-log', failed['id'], '--follow')
    del env['PR_FIXTURE_UNSTAGED']
    staged = git('write-tree')
    marker = repo / '.git' / 'SQUASH_MSG'
    squash_message = marker.read_bytes()
    retry = run('pr-merge', PR, TOPIC, expected=1)
    assert failed['id'] in retry and '--worktree' in retry, retry
    retry_dir = retry.split('Recovery files: ')[1].splitlines()[0]
    saved = run('resume', retry_dir)
    assert 'MM parser.txt' in saved and 'Left the follow-up unstaged.' in saved, saved
    assert failed['id'] not in run('pr-merge', '43', TOPIC, expected=1)
    assert 'unstaged edits' in run('pr-merge', PR, TOPIC, '--reuse-squash', expected=1)
    assert git('write-tree') == staged and parser.read_text() == 'unverified cleanup\n'

    with Terminal(binary, repo, 'tui', env | {'GSADV_AI_EXECUTION': 'foreground'},
                  size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('M')
        ui.expect('One squash commit')
        ui.send('o')
        ui.expect('Squash + follow-up as local author')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(TOPIC + '\n')
        ui.expect('AI run [')
        ui.send('\n')
        ui.expect('1 Continue the staged squash directly on main')
        ui.send('1')
        ui.expect('Continue staged squash directly on main')
        ui.send('\n')
        failure = ui.expect('Enter return')
        assert 'w retry in new worktree' in failure
        assert 'u inspect squash' in failure and 'unstaged edits' in failure, failure
        assert 'c choose merge destination' in failure
        ui.send('xxw')
        result = ui.expect('Press Enter to return')
        assert 'Follow-up commit:' in result and result.count('\r\n> ') <= 1, result
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()

    split = next(job for job in json.loads(run('agents', '--json')) if job['kind'] == 'pr-merge')
    separate = Path(split['worktree'])
    assert split['state'] == 'completed' and separate != worktree, split
    assert git('rev-parse', 'HEAD^^', cwd=separate) == base
    assert git('rev-parse', 'HEAD^{tree}', cwd=separate) != staged
    assert git('rev-parse', 'HEAD~1^{tree}', cwd=separate) == staged
    check_attribution(separate, 'HEAD^')
    assert git('log', '-1', '--format=%B', 'HEAD^', cwd=separate).splitlines()[0] == SUBJECT
    assert git('log', '-1', '--format=%an <%ae>%n%B', cwd=separate) == 'Fixture <fixture@example.invalid>\n' + FOLLOW_UP
    assert git('show', 'HEAD:parser.txt', cwd=separate) == 'compatible parser and old syntax'
    assert git('status', '--porcelain', cwd=separate) == ''
    assert 'Follow-up commit:' in run('resume', split['recovery'])

    # Explicit authorship implies two commits. The squash and committer are unchanged.
    before = git('worktree', 'list', '--porcelain')
    assert 'Name <email>' in run('pr-merge', PR, TOPIC, '--follow-up-author', 'Alex', '--worktree', expected=1)
    assert 'Name <email>' in run('pr-merge', PR, TOPIC + ' in a second commit as @alex', '--worktree', expected=1)
    assert git('worktree', 'list', '--porcelain') == before
    custom = json.loads(run('pr-merge', PR, TOPIC, '--follow-up-author', OTHER_AUTHOR, '--worktree', '--detach', '--json'))
    assert custom['follow_up_commit'] and custom['follow_up_author'] == OTHER_AUTHOR
    assert 'Follow-up commit:' in run('agent-log', custom['id'], '--follow')
    custom_tree = custom['worktree']
    assert git('rev-parse', 'HEAD^^', cwd=custom_tree) == base
    assert git('rev-parse', 'HEAD~1^{tree}', cwd=custom_tree) == staged
    check_attribution(custom_tree, 'HEAD^')
    assert git('log', '-1', '--format=%an <%ae>%n%cn <%ce>', cwd=custom_tree).splitlines() == [
        OTHER_AUTHOR, 'Fixture <fixture@example.invalid>']
    assert git('config', 'user.name', cwd=custom_tree) == 'Fixture'
    assert OTHER_AUTHOR in (Path(custom['recovery']) / 'prompt.txt').read_text()
    assert 'Follow-up author: ' + OTHER_AUTHOR in run('resume', custom['recovery'])

    # Context alone selects the split prompt and sets the second author.
    request = TOPIC + ' in a second commit as ' + OTHER_AUTHOR + '.'
    inferred = json.loads(run('pr-merge', PR, request, '--worktree', '--detach', '--json'))
    assert inferred['follow_up_commit'] and inferred['follow_up_author'] == OTHER_AUTHOR
    assert 'Follow-up commit:' in run('agent-log', inferred['id'], '--follow')
    prompt = (Path(inferred['recovery']) / 'prompt.txt').read_text()
    assert 'one local squash commit' not in prompt and 'using ' + OTHER_AUTHOR in prompt
    assert git('log', '-1', '--format=%an <%ae>', cwd=inferred['worktree']) == OTHER_AUTHOR
    check_attribution(inferred['worktree'], 'HEAD^')

    args = ('pr-merge', PR, TOPIC, '--follow-up-commit', '--worktree', '--detach', '--json')
    env['PR_FIXTURE_EMPTY'] = '1'
    empty = json.loads(run(*args, '--follow-up-author', OTHER_AUTHOR))
    assert 'No follow-up changes' in run('agent-log', empty['id'], '--follow')
    assert git('rev-parse', 'HEAD', cwd=empty['worktree']) == base
    del env['PR_FIXTURE_EMPTY']

    # A rejected second commit must leave the original intact and recoverable.
    hook = repo / '.git' / 'hooks' / 'commit-msg'
    hook.write_text(f'#!/bin/sh\nif grep -q "{FOLLOW_UP}" "$1"; then echo "Rejected follow-up" >&2; exit 1; fi\n')
    hook.chmod(0o700)
    rejected = json.loads(run(*args))
    assert 'Rejected follow-up' in run('agent-log', rejected['id'], '--follow')
    hook.unlink()
    partial = rejected['worktree']
    assert git('rev-parse', 'HEAD^', cwd=partial) == base
    assert git('rev-parse', 'HEAD^{tree}', cwd=partial) == staged
    check_attribution(partial)
    assert git('write-tree', cwd=partial) == git('rev-parse', 'HEAD^{tree}', cwd=separate)
    assert 'Squash committed as ' + git('rev-parse', 'HEAD', cwd=partial) in run('resume', rejected['recovery'])

    assert git('rev-parse', 'HEAD') == base and git('write-tree') == staged
    assert parser.read_text() == 'unverified cleanup\n' and marker.read_bytes() == squash_message
    git('reset', '--hard', base)

    # A single-commit refusal must offer a useful retry without resetting the squash.
    blocked = 'Blocked: Select the follow-up commit option (o or --follow-up-commit).'
    retry_env = env | {'GSADV_AI_EXECUTION': 'foreground', 'GSADV_AI': 'echo ' + shlex.quote(blocked)}
    with Terminal(binary, repo, 'tui', retry_env, size=(72, 24), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('[PRs 1 (open)]')
        ui.send('M')
        ui.expect('One squash commit')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(TOPIC + '\n')
        ui.expect(TOPIC)
        ui.send('\n')
        failure = ui.expect('Enter return')
        assert 'One squash commit was selected' in failure and 'L opens Failed' in failure
        assert 'a change agent' in failure and 'e edit context' in failure and 'o select a separate' in failure
        assert git('write-tree') == staged
        ui.send('u')
        ui.expect('Saved agent reply:')
        ui.expect('Press Enter to return to retry options')
        ui.send('\n')
        ui.expect('Enter return')
        ui.send('a')
        ui.expect('Choose agent for this run')
        ui.send('5')
        ui.expect('Custom agent for this run')
        ui.send('\x15' + env['GSADV_AI'] + '\n')
        ui.expect('Unfinished squash on main')
        ui.send('c')
        ui.expect('Choose merge destination')
        ui.send('2')
        ui.expect('New worktree, separate branch')
        ui.send('e')
        ui.expect('Extra context: ' + TOPIC)
        ui.send(' and add a test in a second commit as ' + OTHER_AUTHOR + '\n')
        ui.expect('Squash + follow-up')
        ui.expect('u  Author       ' + OTHER_AUTHOR)
        ui.send('\n')
        result = ui.expect('Press Enter to return')
        assert 'Follow-up commit:' in result and 'Separate worktree' in result, result
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()
    retried = json.loads(run('agents', '--json'))[0]
    assert retried['agent'] == env['GSADV_AI'] and retried['worktree']
    assert git('log', '-1', '--format=%an <%ae>', cwd=retried['worktree']) == OTHER_AUTHOR
    assert TOPIC + ' and add a test' in (Path(retried['recovery']) / 'prompt.txt').read_text()
    assert git('write-tree') == staged and git('rev-parse', 'HEAD') == base and marker.exists()

    # Reopen a previous failure outside the repo. Use its saved checkout and
    # context, then launch a new attempt without changing the saved session.
    with Terminal(binary, root, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('L')
        ui.expect('[Failed ')
        ui.send('/')
        ui.expect('Filter text:')
        ui.send(rejected['id'] + '\n')
        ui.expect('[Failed 1 (all)]')
        ui.send('a')
        actions = ui.expect('Choose a key')
        assert 'r inspect saved squash' in actions and 'T retry' not in actions, actions
        ui.send('q')
        ui.expect('[Failed 1 (all)]')
        ui.send('/')
        ui.expect('Filter text:')
        ui.send(empty['id'] + '\n')
        ui.expect('[Failed 1 (all)]')
        ui.send('T')
        ui.expect('u  Author       ' + OTHER_AUTHOR)
        ui.send('u')
        ui.expect('Author: ' + OTHER_AUTHOR)
        ui.send('\x15\n')
        ui.expect('Squash + follow-up as local author')
        ui.send('q')
        ui.expect('[Failed 1 (all)]')
        ui.send('/')
        ui.expect('Filter text:')
        ui.send(failed['id'] + '\n')
        ui.expect('[Failed 1 (all)]')
        ui.expect('r inspect squash')
        ui.send('r')
        ui.expect('Left the follow-up unstaged.')
        ui.expect('Press Enter to return')
        ui.send('\n')
        ui.expect('[Failed 1 (all)]')
        ui.send('T')
        launch = ui.expect('One squash commit')
        assert str(repo.resolve()) in launch and TOPIC in launch and 'Background' in launch, launch
        ui.expect('Unfinished squash on main')
        ui.send('c')
        ui.expect('1 Continue the staged squash directly on main')
        ui.send('2')
        ui.expect('New worktree, separate branch')
        ui.send('fo')
        ui.expect('Squash + follow-up as local author')
        ui.send('\n')
        result = ui.expect('Press Enter to return')
        assert 'Follow-up commit:' in result and 'Separate worktree' in result, result
        ui.send('\n')
        ui.expect('[Failed 1 (all)]')
        ui.send('q')
        ui.finish()
    assert git('write-tree') == staged and git('rev-parse', 'HEAD') == base and marker.exists()
    assert (Path(failed['recovery']) / 'original.md').read_text() == TOPIC

    # Even a fully staged index can include unrelated work. Reuse requires
    # exactly the tree Git would create from the current base and PR head.
    parser.write_text('a different staged edit\n')
    git('add', 'parser.txt')
    modified = git('write-tree')
    original_marker = marker.read_bytes()
    assert 'do not match' in run('pr-merge', PR, TOPIC, '--reuse-squash', expected=1)
    assert git('write-tree') == modified and git('rev-parse', 'HEAD') == base
    assert marker.read_bytes() == original_marker
    parser.write_text('compatible parser\n')
    git('add', 'parser.txt')
    assert git('write-tree') == staged
    (root / 'release').touch()
    assert '✅ Squashed' in run('pr-merge', PR, TOPIC, '--reuse-squash')
    assert git('rev-parse', 'HEAD^') == base and git('rev-parse', 'HEAD^{tree}') == staged
    assert not marker.exists() and git('status', '--porcelain') == ''
    check_attribution()
    git('reset', '--hard', base)

    # Do not silently adopt a different branch, even at the same commit.
    foreground = env | {'GSADV_AI_EXECUTION': 'foreground'}
    with Terminal(binary, repo, 'tui', foreground, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('M')
        ui.expect('Commit directly to main')
        git('switch', '-qc', 'master')
        ui.send('\n')
        assert 'branch changed since the merge panel opened' in ui.expect('Enter return')
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()
    assert git('status', '--porcelain') == '' and git('rev-parse', 'master') == base

    env['PR_FIXTURE_SWITCH'] = '1'
    switched = json.loads(run('pr-merge', PR, TOPIC, '--worktree', '--detach', '--json'))
    assert 'branch or HEAD changed' in run('agent-log', switched['id'], '--follow')
    del env['PR_FIXTURE_SWITCH']
    assert git('rev-parse', 'unexpected') == git('rev-parse', switched['branch']) == base

    # Explicitly selecting the current checkout overrides a worktree default.
    # Both commits go to master and no extra worktree is created.
    before = git('worktree', 'list', '--porcelain').splitlines()
    with Terminal(binary, repo, 'tui', foreground | {'GSADV_AI_CHECKOUT': 'worktree'},
                  size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('M')
        ui.expect('New worktree, separate branch (master stays unchanged)')
        ui.send('c')
        ui.expect('1 Commit directly to master in this worktree')
        ui.send('1')
        panel = ui.expect('Commit directly to master')
        assert 'Execution    Foreground' in panel
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(TOPIC + ' in a separate commit as @alex\n')
        ui.expect('u  Author       @alex')
        ui.send('\n')
        ui.expect('Press u to edit the follow-up author.')
        ui.send('u')
        ui.expect('Author: @alex')
        ui.send('\x15' + OTHER_AUTHOR + '\n')
        ui.expect('Squash + follow-up')
        ui.expect('u  Author       ' + OTHER_AUTHOR)
        ui.expect('Commit directly to master in this worktree')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(' and run tests\n')
        ui.expect('u  Author       ' + OTHER_AUTHOR)
        ui.expect('Commit directly to master')
        ui.send('\n')
        result = ui.expect('Press Enter to return')
        assert ' on master' in result and f'Current checkout: {repo.resolve()}' in result, result
        assert 'Follow-up commit:' in result, result
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()
    assert git('branch', '--show-current') == 'master' and git('rev-parse', 'master~2') == base
    assert git('rev-parse', 'master~1^{tree}') == staged and git('rev-parse', 'main') == base
    assert git('log', '-1', '--format=%s') == FOLLOW_UP
    assert git('log', '-1', '--format=%an <%ae>') == OTHER_AUTHOR
    check_attribution(repo, 'master^')
    assert git('status', '--porcelain') == ''
    after = git('worktree', 'list', '--porcelain').splitlines()
    assert [s for s in before if s.startswith('worktree ')] == [s for s in after if s.startswith('worktree ')]

    # A refused merge can also be retried on master from the failure screen.
    # Selecting the destination must leave the agent and context editable.
    git('reset', '--hard', base)
    with Terminal(binary, repo, 'tui', retry_env, size=(100, 24), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('M')
        ui.expect('Commit directly to master')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(TOPIC + '\n')
        ui.expect('AI run [')
        ui.send('\n')
        ui.expect('Enter return')
        assert git('write-tree') == staged and marker.exists()
        ui.send('c')
        ui.expect('1 Continue the staged squash directly on master')
        ui.send('1')
        ui.expect('Continue staged squash directly on master')
        ui.expect(TOPIC)
        ui.send('a')
        ui.expect('Choose agent for this run')
        ui.send('5')
        ui.expect('Custom agent for this run')
        ui.send('\x15' + env['GSADV_AI'] + '\n')
        ui.expect('Continue staged squash directly on master')
        ui.send('o')
        ui.expect('Squash + follow-up as local author')
        ui.send('\n')
        result = ui.expect('Press Enter to return')
        assert ' on master' in result and 'Follow-up commit:' in result, result
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()
    assert git('rev-parse', 'master~2') == base and git('rev-parse', 'master~1^{tree}') == staged
    assert git('status', '--porcelain') == '' and not marker.exists()
    assert git('log', '-1', '--format=%an <%ae>') == 'Fixture <fixture@example.invalid>'
    assert [s for s in git('worktree', 'list', '--porcelain').splitlines() if s.startswith('worktree ')] == [
        s for s in before if s.startswith('worktree ')]
    git('switch', '-q', 'main')

    parser.write_text('local behavior\n')
    git('commit', '-qam', 'Keep local behavior')
    base = git('rev-parse', 'HEAD')
    env['PR_FIXTURE_MARKERS'] = '1'
    bad = json.loads(run(*args))
    assert 'still contain conflict markers' in run('agent-log', bad['id'], '--follow')
    assert git('rev-parse', 'HEAD', cwd=bad['worktree']) == base
    del env['PR_FIXTURE_MARKERS']
    resolved = json.loads(run(*args))
    assert 'Follow-up commit:' in run('agent-log', resolved['id'], '--follow')
    dest = resolved['worktree']
    assert git('rev-list', '--merges', base + '..HEAD', cwd=dest) == ''
    assert git('rev-parse', 'HEAD^^', cwd=dest) == base
    assert git('show', 'HEAD^:parser.txt', cwd=dest) == 'compatible parser and local behavior'
    assert git('show', 'HEAD:parser.txt', cwd=dest) == 'compatible parser and local behavior and old syntax'
    check_attribution(dest, 'HEAD^')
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
        ui.expect('Pending draft · u opens drafts')
        assert not (root / 'posted').exists()
        ui.send('u')
        ui.expect('old parser behavior')
        ui.send('\x1b[<64;2;12M')
        ui.send('e')
        ui.expect('Edited fixture review')
        ui.send('p')
        ui.expect('Post comment for ' + PR)
        assert not (root / 'posted').exists()
        ui.send('y')
        ui.expect('No drafts for this source')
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
    edited = json.loads(run('review-drafts', '--json'))
    assert len(edited) == 1 and edited[0]['edited']
    resumed = json.loads(run('resume', queued['session'], '--batch', '--json'))
    assert Path(resumed['file']).read_text() == 'Edited fixture review\n'
    assert json.loads(run('review-drafts', '--json')) == edited
    final_review = 'Edited fixture review with a later file change'
    Path(resumed['file']).write_text(final_review)
    run('post-review', queued['session'], '--yes')
    assert json.loads((root / 'posted').read_text()) == {'body': final_review}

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
        assert json.loads((root / 'posted').read_text()) == {'body': final_review}
        ui.send('y\n')
        ui.expect(f'Comment posted: {PR}#issuecomment-1')
        ui.expect('Press Enter to return')
        ui.send('\n')
        ui.expect('[Comments]')
        ui.expect(REVIEW)
        assert json.loads((root / 'posted').read_text()) == {'body': REVIEW}
        ui.send('qq')
        ui.finish()

    assert 'requires --detach' in run('pr-review', '42', '--yes', expected=1)
    env['PR_FIXTURE_REVIEW'] = 'Posted directly by the background review.'
    args = ('pr-review', '42', '--quick', '--detach', '--yes', '--json')
    job = json.loads(run(*args))
    assert f'Comment posted: {PR}#issuecomment-1' in run('agent-log', job['id'], '--follow')
    assert json.loads(run('agent-show', job['id'], '--json'))['state'] == 'completed'
    assert json.loads((root / 'posted').read_text()) == {'body': env['PR_FIXTURE_REVIEW']}
    assert json.loads(run('review-drafts', '--json')) == []
    posts = (root / 'posts').read_text()
    run('post-review', job['recovery'], '--yes')
    assert (root / 'posts').read_text() == posts

    (root / 'reject-post').touch()
    failed = json.loads(run(*args))
    log = run('agent-log', failed['id'], '--follow')
    assert 'HTTP 403: posting denied' in log and 'Draft saved in Unstaged' in log, log
    assert json.loads(run('agent-show', failed['id'], '--json'))['state'] == 'failed'
    assert len(json.loads(run('review-drafts', '--json'))) == 1
    assert (root / 'posts').read_text() == posts
    (root / 'reject-post').unlink()
    run('post-review', failed['recovery'], '--yes')
    assert json.loads(run('review-drafts', '--json')) == []

    previous_review = env['PR_FIXTURE_REVIEW']
    env.update(GSADV_AI_EXECUTION='background', GSADV_AI_QUICK_LAUNCH='confirm', PAGER='',
               PR_FIXTURE_REVIEW='Posted from the launch panel.')
    context = 'Check whether the old parser still works.'
    with Terminal(binary, repo, 'tui', env | {'PR_FIXTURE_CONTEXT': context}, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('\n')
        ui.expect(DESCRIPTION)
        ui.send('\t')
        ui.expect(previous_review)
        ui.send('Q')
        ui.expect('Save draft for confirmation')
        ui.send('o')
        ui.expect('Post final reply automatically')
        ui.send('v')
        ui.expect('+compatible parser')
        ui.send('q')
        ui.expect('Post final reply automatically')
        ui.send('e')
        ui.expect('Extra context:')
        ui.send(context + '\n')
        ui.expect(context)
        ui.send('\n')
        ui.expect('Agent run ')
        ui.expect(env['PR_FIXTURE_REVIEW'])
        ui.send('\t')
        ui.expect('[Diff]')
        ui.send('\t')
        ui.expect('[Agent]')
        ui.expect(env['PR_FIXTURE_REVIEW'])
        env['PR_FIXTURE_REVIEW'] = 'Newest saved review document.'
        latest = json.loads(run('pr-review', '42', '--quick', '--detach', '--json'))
        assert 'Review draft:' in run('agent-log', latest['id'], '--follow')
        ui.expect(env['PR_FIXTURE_REVIEW'])
        ui.send('qq')
        ui.finish()

    assert 'interactive terminal' in run('pr-chat', '42', expected=1)
    old_head = git('rev-parse', 'HEAD')
    empty = root / 'empty'
    empty.mkdir()
    context = 'Explain "$syntax" and {{diff}}'
    with Terminal(binary, empty, 'pr-chat', env, controlling=True, arguments=('42', '--diff', context)) as ui:
        ui.expect('Interactive chat ready')
        ui.send('Show me the history\n')
        ui.finish()
    receipt = json.loads((root / 'chat').read_text())
    assert Path(receipt['cwd']) == empty.resolve() and not list(empty.iterdir())
    assert all(text in receipt['prompt'] for text in (PR, DESCRIPTION, context, DIFF, 'Fixture discussion',
                                                      'Keep the old syntax too.', 'parser.txt:1', 'Review summary'))

    revision_range = (root / 'base').read_text() + '..HEAD'
    for url in (PR, MR):
        context = 'Walk through the parser changes with "quotes" and $variables.'
        with Terminal(binary, repo, 'pr-chat', env, controlling=True, repo=None,
                      arguments=(url, context)) as ui:
            screen = ui.expect('Interactive chat ready')
            assert 'Update the parser' in screen and 'Add a fixture' in screen
            ui.send('Show me the history\n')
            ui.finish()
        receipt = json.loads((root / 'chat').read_text())
        assert all(text in receipt['prompt'] for text in (url, DESCRIPTION, context, revision_range))
        path = Path(receipt['cwd'])
        assert path.parent == (root / 'worktrees').resolve()
        assert git('branch', '--show-current', cwd=path).startswith('gsadv/pr-chat-42-')
        assert git('rev-parse', 'HEAD', cwd=path) == head
        assert git('log', '--format=%s', revision_range, cwd=path).splitlines() == ['Add a fixture', 'Update the parser']
    assert git('rev-parse', 'HEAD') == old_head and git('branch', '--show-current') == 'main'
    assert git('for-each-ref', 'refs/gsadv') == ''

    with Terminal(binary, repo, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t\t')
        ui.expect('Compatible parser')
        ui.send('a')
        ui.expect('A open AI chat in a PR/MR worktree')
        ui.expect('Z chat here with diff and discussion')
        refs = git('show-ref')
        trees = git('worktree', 'list', '--porcelain')
        ui.send('Z')
        ui.expect('Interactive chat ready')
        receipt = json.loads((root / 'chat').read_text())
        assert Path(receipt['cwd']) == repo.resolve() and DIFF in receipt['prompt']
        ui.send('Show me the history\n')
        ui.expect('Press Enter to return')
        assert git('show-ref') == refs and git('worktree', 'list', '--porcelain') == trees
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('A')
        ui.expect('Interactive chat ready')
        ui.send('Show me the history\n')
        ui.expect('Press Enter to return')
        ui.send('\n')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()


if __name__ == '__main__':
    if sys.argv[1] == 'forge':
        forge()
    elif sys.argv[1] == 'agent':
        agent()
    elif sys.argv[1] == 'chat':
        chat()
    else:
        with tempfile.TemporaryDirectory(prefix='gsadv-pr-test-') as tmp:
            check(str(Path(sys.argv[1]).resolve()), Path(tmp))
        print('PR/MR merge, review posting, and interactive chat checks passed')
