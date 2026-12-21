#!/usr/bin/env python3
"""Check ANT report publishing with a local bare remote, fake SSH and stub gh/glab."""

import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


ID = 'ANT-2026-ABCDEFGH'
BRANCH = 'gsadv/fix-' + ID.lower()
TITLE = 'Fix the fixture ##crash'
BODY = f'* OSS-SCAN - {ID}\n* Fixture tests passed'
PR = 'https://github.com/owner/repo/pull/42'
MR = 'https://gitlab.com/group/sub/repo/-/merge_requests/43'


def agent():
    prompt = sys.stdin.read()
    mode = os.environ['FIX_MODE']
    finding = Path(os.environ['FIX_ROOT']) / 'finding'
    (finding / 'prompt').write_text(prompt)
    if mode == 'inconclusive':
        print('Verdict: inconclusive\nReason: Missing evidence.')
        return
    print('Verdict: confirmed\nReason: Fixture validation.')
    Path('tracked.txt').write_text('fixed\n')
    if mode in ('proposal', 'edits'):
        if mode == 'edits':
            assert 'Do not stage, commit, push' in prompt
            assert 'run git commit' not in prompt and 'write a draft' not in prompt
            assert 'gsadv will push' not in prompt and '{{' not in prompt
        else:
            print('Commit blocked: Git hook failed.')
        print(f'Suggested commit:\n{TITLE}\n\n{BODY}')
        return
    (finding / 'ADVISORY.md').write_text('Private advisory')
    subprocess.run(['git', 'add', '--', 'tracked.txt'], check=True)
    if mode == 'artifact':
        Path('ADVISORY.md').write_text('Private draft')
        subprocess.run(['git', 'add', '--', 'ADVISORY.md'], check=True)
    body = BODY.replace(ID, 'ANT-2026-OTHERONE') if mode == 'wrong-id' else BODY
    subprocess.run(['git', 'commit', '-q', '-m', TITLE, '-m', body], check=True)
    print('Private report summary')


def claude():
    root = Path(os.environ['FIX_ROOT'])
    args = sys.argv[2:]
    (root / 'claude-args').write_text(json.dumps(args))
    prompt = sys.stdin.read()
    print(json.dumps(dict(type='system', subtype='init', session_id='fixture-session')))
    if '--resume' not in args:
        (root / 'claude-prompt').write_text(prompt)
        Path('tracked.txt').write_text('pending\n')
        # A successful Claude result can still contain rejected shell commands.
        print(json.dumps(dict(type='system', subtype='permission_denied', message='Requires approval')))
        reply = ('Verdict: confirmed\nReason: Fixture validation.\n\n'
                 f'Could not verify the edit. Commit as `{TITLE}` after testing.')
        print(json.dumps(dict(type='result', subtype='success', is_error=False, result=reply,
                              permission_denials=[dict(tool_name='Bash', tool_input=dict(command='make -j4'))])))
        return
    assert args[args.index('--resume') + 1] == 'fixture-session'
    assert 'Continue where it stopped' in prompt
    assert Path('tracked.txt').read_text() == 'pending\n'
    subprocess.run(['git', 'add', '--', 'tracked.txt'], check=True)
    subprocess.run(['git', 'commit', '-q', '-m', TITLE, '-m', BODY], check=True)
    print(json.dumps(dict(type='result', result='Verdict: confirmed\nReason: Verified the pending edit.')))


def forge():
    args = sys.argv[2:]
    root = Path(os.environ['FIX_ROOT'])
    with (root / 'calls').open('a') as log:
        print(json.dumps(args), file=log)
    assert args[0] == 'api' and args[args.index('--method') + 1] == 'POST', args
    payload = json.loads(Path(args[args.index('--input') + 1]).read_text())
    if 'github.com' in args:
        assert 'repos/owner/repo/pulls' in args and '.html_url' in args
        assert payload == dict(base='trunk', head=BRANCH, title=TITLE, body=BODY), payload
        if os.environ['FIX_MODE'] == 'denied':
            sys.exit('fixture denied PR creation')
        print(PR)
    else:
        assert 'gitlab.com' in args and 'projects/group%2Fsub%2Frepo/merge_requests' in args
        assert payload == dict(target_branch='trunk', source_branch=BRANCH, title=TITLE, description=BODY), payload
        print(json.dumps(dict(web_url=MR, iid=43)))


def check(binary, root):
    repo, remote, finding = root / 'repo', root / 'upstream', root / 'finding'
    repo.mkdir()
    finding.mkdir()
    report = finding / 'REPORT.md'
    result = finding / 'RESULT.md'
    report.write_text(f'```\n{ID}  [high]  CWE-476  dos\nPrivate report\n```\n')
    command = shlex.join([sys.executable, str(Path(__file__).resolve())])
    env = {k: v for k, v in os.environ.items() if not k.startswith(('GSADV_', 'GHADV_', 'GIT_'))
           and k not in ('GH_HOST', 'GITLAB_HOST')}
    env.update(TMPDIR=str(root), XDG_STATE_HOME=str(root / 'state'), FIX_ROOT=str(root), PAGER='',
               GSADV_AI=command + ' agent', GSADV_WORKTREE_DIR=str(root / 'trees'),
               PATH=str(root) + os.pathsep + env['PATH'], GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
               GIT_SSH_VARIANT='ssh', GIT_SSH_COMMAND=shlex.quote(str(root / 'fixture-ssh')))
    for name in ['gh', 'glab', 'claude', 'fixture-ssh']:
        handler = 'claude' if name == 'claude' else 'forge'
        script = f'exec {command} {handler} "$@"' if name != 'fixture-ssh' else '''
case "$*" in
    *git-receive-pack*) exec git-receive-pack "$FIX_ROOT/upstream" ;;
    *git-upload-pack*) exec git-upload-pack "$FIX_ROOT/upstream" ;;
    *) exit 1 ;;
esac'''
        (root / name).write_text('#!/bin/sh\n' + script + '\n')
        (root / name).chmod(0o700)

    def git(*args, cwd=repo):
        return subprocess.check_output(['git', *args], cwd=cwd, env=env, text=True).strip()

    def run(*args, mode='ok', expected=0):
        overrides = {'GSADV_AI': 'claude -p'} if mode == 'claude' else {}
        proc = subprocess.run([binary, *args], cwd=repo, env=env | {'FIX_MODE': mode} | overrides,
                              input='', text=True, capture_output=True, timeout=20)
        assert proc.returncode == expected, (args, mode, proc.stdout, proc.stderr)
        return proc.stdout + proc.stderr if expected else proc.stdout

    git('init', '-q', '-b', 'trunk')
    git('init', '-q', '--bare', '-b', 'trunk', str(remote))
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    git('remote', 'add', 'origin', 'git@github.com:owner/repo.git')
    (repo / 'tracked.txt').write_text('original\n')
    git('add', 'tracked.txt')
    git('commit', '-qm', 'Initial')
    git('push', '-q', str(remote), 'trunk')
    base = git('rev-parse', 'HEAD')

    for action in ['fix', 'quickfix']:
        job = json.loads(run(action, str(report), '--no-commit', '--worktree', '--detach', '--json', mode='edits'))
        run('agent-log', job['id'], '--follow')
        assert json.loads(run('agent-show', job['id'], '--json'))['state'] == 'completed'
        tree = Path(job['worktree'])
        assert git('rev-parse', 'HEAD', cwd=tree) == base
        assert (tree / 'tracked.txt').read_text() == 'fixed\n'
        assert 'Suggested commit' in result.read_text() and not (finding / 'ADVISORY.md').exists()

    for mode, reason in [('proposal', 'no new fix commit'), ('wrong-id', 'third line'),
                         ('artifact', 'includes a report file')]:
        output = run('fix', str(report), '--worktree', mode=mode, expected=1)
        assert reason in result.read_text(), result.read_text()
        if mode == 'proposal':
            assert 'Commit blocked: Git hook failed.' in output
            assert result.read_text().count(TITLE) == 1
            assert result.read_text().count('Commit blocked:') == 1
    run('fix', str(report), mode='inconclusive')
    assert result.read_text().startswith('Verdict: inconclusive')
    run('fix', str(report), '--no-pr', '--worktree')
    assert 'Keep the commit local' in (finding / 'prompt').read_text()
    run('quickfix', str(report), '--worktree')
    blocked = run('quickfix', str(report), '--worktree', mode='claude', expected=1)
    args = json.loads((root / 'claude-args').read_text())
    assert args[args.index('--permission-mode') + 1] == 'auto', args
    assert 'could not verify a new local commit' in blocked
    recovery = Path(blocked.split('Recovery files: ')[1].splitlines()[0])
    tree = Path(json.loads((recovery / 'session.json').read_text())['worktree'])
    assert git('rev-parse', 'HEAD', cwd=tree) == base
    assert (tree / 'tracked.txt').read_text() == 'pending\n'
    assert 'could not verify a new local commit' in result.read_text()
    git('remote', 'set-url', '--push', 'origin', 'git@github.com:other/repo.git')
    run('fix', str(report), '--worktree', expected=1)
    assert 'push destination' in result.read_text()
    git('config', '--unset', 'remote.origin.pushurl')
    git('switch', '-qc', 'local')
    git('commit', '--allow-empty', '-qm', 'Unpublished work')
    run('fix', str(report), '--worktree', expected=1)
    assert 'commits outside' in result.read_text()
    git('switch', '-q', 'trunk')
    assert git('branch', '--list', cwd=remote) == '* trunk'
    assert not (root / 'calls').exists()

    blocked = run('fix', str(report), '--worktree', mode='claude', expected=1)
    assert 'Claude denied 1 tool call.' in blocked and 'no new fix commit' in blocked, blocked
    assert 'Could not open PR/MR' not in blocked and not (root / 'calls').exists()
    saved = result.read_text()
    assert f'{TITLE}\n\n* OSS-SCAN - {ID}' in saved and 'Claude denied' in saved, saved
    assert 'Suggested commit message' in (root / 'claude-prompt').read_text()
    args = json.loads((root / 'claude-args').read_text())
    assert args[args.index('--permission-mode') + 1] == 'auto', args
    recovery = Path(blocked.split('Recovery files: ')[1].splitlines()[0])
    checkout = Path(json.loads((recovery / 'session.json').read_text())['worktree'])
    assert git('rev-parse', 'HEAD', cwd=checkout) == base
    assert git('status', '--porcelain', cwd=checkout) == 'M tracked.txt'
    assert git('diff', '--cached', cwd=checkout) == ''
    run('resume', str(recovery))
    assert result.read_text() == saved and not (root / 'calls').exists()
    job = json.loads(run('fix', str(report), '--worktree', '--detach', '--json', mode='claude'))
    run('agent-log', job['id'], '--follow')
    failed = json.loads(run('agent-show', job['id'], '--json'))
    assert failed['state'] == 'failed' and 'Claude denied 1 tool call.' in failed['message']
    assert not (root / 'calls').exists()
    assert PR in run('continue', str(recovery), mode='claude')
    args = json.loads((root / 'claude-args').read_text())
    assert args[args.index('--permission-mode') + 1] == 'auto', args
    assert 'Claude denied' not in result.read_text() and result.read_text().count(PR) == 1
    git('branch', '-D', BRANCH, cwd=remote)

    job = json.loads(run('fix', str(report), '--worktree', '--detach', '--json', mode='denied'))
    run('agent-log', job['id'], '--follow')
    assert json.loads(run('agent-show', job['id'], '--json'))['state'] == 'failed'
    assert 'fixture denied PR creation' in result.read_text() and BRANCH in result.read_text()
    assert 'Private report summary' in result.read_text()
    run('fix', str(report), '--worktree', expected=1)
    assert 'already exists' in result.read_text()
    git('branch', '-D', BRANCH, cwd=remote)

    git('remote', 'set-url', 'origin', 'git@gitlab.com:group/sub/repo.git')
    job = json.loads(run('fix', str(report), '--detach', '--worktree', '--json'))
    log = run('agent-log', job['id'], '--follow')
    assert MR in log and MR in result.read_text(), log
    assert git('rev-parse', BRANCH, cwd=remote) == git('rev-parse', 'HEAD', cwd=job['worktree'])
    assert git('rev-parse', 'HEAD') == base
    assert MR in run('resume', job['recovery'])
    assert result.read_text().count(MR) == 1
    git('branch', '-D', BRANCH, cwd=remote)

    git('remote', 'set-url', 'origin', 'git@github.com:owner/repo.git')
    output = run('fix', str(report))
    assert PR in output and PR in result.read_text(), output
    assert 'gsadv will push the verified commit' in (finding / 'prompt').read_text()
    assert (finding / 'ADVISORY.md').read_text() == 'Private advisory'
    assert git('rev-parse', BRANCH, cwd=remote) == git('rev-parse', 'HEAD')
    assert git('rev-parse', 'trunk', cwd=remote) == base

    # Inspecting stale or partial replies must leave the current finding alone.
    run('mark', 'report:' + ID, 'wip', 'Rechecking')
    marks = run('marks', '--json')
    (finding / 'WIP.txt').write_text('Current run log\n')
    (finding / 'SIMILAR.md').write_text('Newer findings\n')
    current = {path: path.read_text() for path in [result, finding / 'WIP.txt', finding / 'SIMILAR.md']}
    for action in ['fix', 'quickfix', 'similar']:
        old = root / ('old-' + action)
        old.mkdir()
        session = dict(repo='owner/repo', provider='github', host='github.com', id=str(report), kind=action)
        (old / 'session.json').write_text(json.dumps(session))
        reply = 'Partial findings' if action == 'similar' else 'Verdict: false positive\nReason: Earlier check'
        (old / 'reply.txt').write_text(reply)
        assert reply in run('resume', str(old))
        assert (old / 'reply.txt').read_text() == reply
        (old / 'reply.txt').write_text(' \n')
        error = 'empty findings report' if action == 'similar' else 'empty fix summary'
        assert error in run('resume', str(old), expected=1)
        assert run('marks', '--json') == marks
        for path, content in current.items():
            assert path.read_text() == content, (action, path)
    assert len((root / 'calls').read_text().splitlines()) == 4
    print('Passed offline ANT fix PR/MR checks.')


if __name__ == '__main__':
    if sys.argv[1] == 'agent':
        agent()
    elif sys.argv[1] == 'claude':
        claude()
    elif sys.argv[1] == 'forge':
        forge()
    else:
        with tempfile.TemporaryDirectory() as tmp:
            check(str(Path(sys.argv[1]).resolve()), Path(tmp).resolve())
