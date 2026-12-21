#!/usr/bin/env python3
"""Offline integration checks: python3 test/gitlab_smoke.py /path/to/gsadv."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time
from urllib.parse import parse_qs, urlsplit


FINDING = Path('ANTFIND/ANT-2026-QUICKFIX')


def stub():
    args = sys.argv[1:]
    client = Path(sys.argv[0]).name
    root = Path(os.environ['FORGE_FIXTURE'])
    if client in ('agent', 'codex'):
        prompt = sys.stdin.read()
        if client == 'codex':
            assert args == ['exec', '--add-dir', str((root / FINDING).resolve()), '-'], args
            (root / 'codex-ran').touch()
        if (root / 'fail-agent').exists():
            (root / 'fail-agent').unlink()
            sys.exit('fixture agent crashed')
        (root / 'prompt').write_text(prompt)
        if prompt.startswith('This is a read-only review.'):
            assert 'Do not develop or reproduce exploits' in prompt
            prompt = prompt.split('\n\n', 1)[1]
        if prompt.startswith('Quickfix report '):
            finding = root / FINDING
            assert (finding / 'WIP.txt').is_file()
            assert 'git -c core.hooksPath=/dev/null commit' in prompt
            (root / 'preview-fixture.txt').write_text('Fixed fixture\n')
            subprocess.run(['git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                            '-c', 'core.hooksPath=/dev/null', 'commit', '-qm', 'Fix fixture ##crash',
                            '--', 'preview-fixture.txt'], cwd=root, check=True)
            (finding / 'ADVISORY.md').write_text('summary: Fixture advisory from static inspection\n')
            print('Verdict: confirmed\nReason: Source inspection confirms the report and patch.')
            return
        if prompt.startswith('Report ANT-2026-QUICKFIX '):
            print('Verdict: inconclusive\nReason: Fixture did not run a reproducer.')
            return
        if prompt.startswith('Review this commit, issue or pull/merge request'):
            print('## Review\nCheck the parser bounds before reading.\nVerified the supplied diff.')
            sys.exit(1 if os.environ.get('FAIL_AI') else 0)
        if prompt.startswith(('Review merge request https://', 'Review pull request https://')):
            print('Add a regression test for truncated parser input.')
            return
        if prompt.startswith('Find other bugs in '):
            print('## Similar bugs\nChecked the supplied diff.')
            return
        if prompt.startswith('Implement the change requested by '):
            assert 'AGENTS.md' in prompt and 'Follow-up evidence' in prompt
            (root / 'issue-implementation.txt').write_text('Fixture implementation\n')
            print('Implemented the issue locally.')
            return
        if prompt.startswith('Implement a defensive fix for the selected follow-up'):
            assert 'Preserve the original label.' in prompt and 'Keep the saved settings.' not in prompt
            assert 'Extra context: Check empty labels' in prompt
            (root / 'follow-up-implementation.txt').write_text('Fixture follow-up implementation\n')
            print('Implemented the follow-up locally.')
            return
        if prompt.startswith('Investigate https://'):
            assert 'AGENTS.md' in prompt and 'Follow-up evidence' in prompt
            print('Keep the current parser API and handle truncated records at the input boundary.')
            return
        if prompt.startswith('Find issues related to '):
            assert 'Use glab' in prompt and 'open and closed' in prompt
            prefix = 'https://gitlab.com/group/sub/repo/-/issues/'
            matches = [{'url': prefix + '42', 'body': 'Related parser behavior is tracked in #43.'},
                       {'url': prefix + '43', 'body': 'The requirements for this parser are discussed in #42.'}]
            if os.environ.get('RELATED_OTHER_PROJECT'):
                matches[1]['url'] = 'https://gitlab.com/wrong/repo/-/issues/43'
            print(json.dumps({'summary': 'Issue 43 concerns the same parser.', 'comments': matches}))
            return
        print('summary: Reviewed report\nseverity: high\ncwe: CWE-125\ncredits: alice:finder\n'
              'package: parser\necosystem: other\naffected: < 2\npatched: 2\n---\n'
              'Verified bounds check. CVE-2026-12345\n'
              'https://gitlab.com/group/sub/repo/-/merge_requests/42')
        sys.exit(1 if os.environ.get('FAIL_AI') else 0)
    assert args[0] == 'api', args
    host = args[args.index('--hostname') + 1]
    method = args[args.index('--method') + 1] if '--method' in args else 'GET'
    path = next(a for a in args if a.startswith(('projects/', 'repos/')))
    payload = json.loads(Path(args[args.index('--input') + 1]).read_text()) if '--input' in args else {}
    with (root / 'calls').open('a') as f:
        f.write(json.dumps(dict(client=client, host=host, method=method, path=path, payload=payload, args=args)) + '\n')
    if os.environ.get('GSADV_SMOKE_HOLD_REQUESTS'):
        deadline = time.monotonic() + 30
        while not (root / 'release-tui-requests').exists():
            assert time.monotonic() < deadline, 'timed out waiting to release TUI requests'
            time.sleep(0.01)
    if os.environ.get('FAIL_API'):
        sys.exit('403 Forbidden: fixture denied access')
    if client == 'gh':
        assert host in ['github.com', 'code.example']
        if method == 'GET' and path in ['repos/owner/repo/issues/17', 'repos/owner/repo/issues/42']:
            assert '.pull_request.html_url' in args[args.index('--jq') + 1]
            target = 'issues/17' if path.endswith('/17') else 'pull/42'
            print(os.environ.get('CLOSE_TARGET', f'https://{host}/owner/repo/{target}'))
            return
        if method == 'PATCH' and path in ['repos/owner/repo/issues/17', 'repos/owner/repo/pulls/42']:
            assert payload == {'state': 'closed'}
            if os.environ.get('FAIL_CLOSE'):
                sys.exit('fixture refused to close')
            print(path.split('/')[-1])
            return
        if path.split('?')[0] == 'repos/owner/repo/issues/42/comments':
            if method == 'POST':
                assert set(payload) == {'body'} and payload['body'].strip()
                if os.environ.get('FAIL_CLOSE_COMMENT'):
                    sys.exit('fixture refused comment')
                print(f'https://{host}/owner/repo/pull/42#issuecomment-99')
            else:
                print(json.dumps(dict(author='alice', html_url=f'https://{host}/owner/repo/pull/42#issuecomment-1',
                                      created_at='2026-12-01T10:00:00Z', body='Discussion evidence')))
            return
        if path.startswith('repos/owner/repo/issues?'):
            if os.environ.get('BATCH_FIXTURE'):
                assert '--paginate' in args
                query = parse_qs(urlsplit(path).query)
                for number, kind, state, title, comments, updated in json.loads((root / 'watch.json').read_text()):
                    if query['state'][0] not in ['all', state]:
                        continue
                    target = 'issues' if kind == 'issue' else 'pull'
                    print(f'https://{host}/owner/repo/{target}/{number}\t{number}\t{kind}\t{state}\t{title}\t{comments}\t{updated}\tgithub-dev')
                if os.environ.get('FAIL_WATCH'):
                    sys.exit('fixture: page two unavailable')
                return
            if 'labels=' not in path:
                print(f'https://{host}/owner/repo/pull/42\t42\tPR\topen\tUnlabelled pull request')
            return
        if path == 'repos/owner/repo/pulls/42':
            print('diff --git a/parser.c b/parser.c\n-old\n+fixed' if '-H' in args
                  else '# Unlabelled pull request\nState: open\nReport body')
            return
        if path.startswith('repos/owner/repo/commits/'):
            assert 'Accept: application/vnd.github.patch' in args
            print('GitHub patch fixture')
            return
        if '/releases?' in path:
            assert '--paginate' in args and 'per_page=100' in path
            if os.environ.get('FAIL_RELEASES') == 'silent':
                sys.exit(1)
            if os.environ.get('FAIL_RELEASES'):
                sys.exit('403 Forbidden: cannot read releases')
            print('v1.2.0\treleased\n2.0\tdraft\n3.0-rc1\tprerelease')
            return
        assert path.startswith('repos/owner/repo/security-advisories')
        if '?' in path:
            suffix = '\t\t' + os.environ.get('PATCHED', '') + '\tparser: < 1.2.0'
            assert '.patched_versions' in args[-1] and '.vulnerable_version_range' in args[-1]
            print('GHSA-abcd-efgh-ijkl\tdraft\t-\thigh\tGitHub report\t\t' + suffix)
        elif method == 'POST':
            print('{}')
        elif os.environ.get('BATCH_FIXTURE') and method == 'GET' and args[-1].startswith('"# '):
            print('# GHSA-abcd-efgh-ijkl draft\nsummary: GitHub report\nseverity: high\n---\nOriginal finding.')
        elif '.cve_id' in args[-1]:
            print('')
        else:
            print('advisory: GHSA-abcd-efgh-ijkl\nstate: draft\ncve: unassigned\nurl: https://github.com/owner/repo')
        return
    assert client == 'glab'
    assert path.startswith('projects/group%2Fsub%2Frepo/'), path
    state_path = root / 'issues.json'
    issues = json.loads(state_path.read_text())
    endpoint = urlsplit(path).path.split('/', 2)[2]
    query = parse_qs(urlsplit(path).query)
    if method == 'POST' and endpoint.endswith('/notes'):
        assert set(payload) == {'body'} and payload['body'].strip()
        result = dict(id=99, body=payload['body'])
    elif method == 'POST':
        assert endpoint == 'issues' and payload['confidential'] is True
        iid = str(max(map(int, issues)) + 1)
        issues[iid] = dict(iid=int(iid), title=payload['title'], description=payload['description'],
                           confidential=True, state='opened', labels=payload['labels'].split(','),
                           web_url=f'https://{host}/group/sub/repo/-/issues/{iid}')
        result = issues[iid]
    elif method == 'PUT' and endpoint.startswith('issues/'):
        result = issues[endpoint.split('/')[1]]
        if 'state_event' in payload:
            assert set(payload) == {'state_event'}
            result['state'] = 'closed' if payload['state_event'] == 'close' else 'opened'
        else:
            assert payload and set(payload) <= {'title', 'description'}, payload
            result.update(payload)
    elif endpoint == 'releases':
        if os.environ.get('FAIL_RELEASES'):
            sys.exit('403 Forbidden: cannot read releases')
        result = [dict(tag_name='v2', released_at='2020-01-01T00:00:00Z'),
                  dict(tag_name='3', released_at='2999-01-01T00:00:00Z', upcoming_release=True)]
    elif endpoint == 'issues':
        result = [i for i in issues.values() if ('labels' not in query or query['labels'][0] in i['labels'])
                  and (query['state'][0] == 'all' or query['state'][0] == i['state'])]
    elif endpoint == 'merge_requests' or endpoint == 'merge_requests/42':
        mr = dict(iid=42, title='Fix parser', description='**Merge request report**', state='merged',
                  web_url=f'https://{host}/group/sub/repo/-/merge_requests/42',
                  author={'username': 'alice'}, merge_commit_sha='a'*40,
                  source_branch='fix', target_branch='main', user_notes_count=2,
                  updated_at='2026-12-01T10:00:00Z')
        mr_path = root / 'merge-request.json'
        if mr_path.exists():
            mr = json.loads(mr_path.read_text())
        if method == 'PUT':
            assert endpoint == 'merge_requests/42'
            if payload == {'state_event': 'close'}:
                assert mr['state'] == 'opened'
                mr['state'] = 'closed'
            else:
                assert set(payload) in ({'title'}, {'description'}), payload
                mr.update(payload)
            mr_path.write_text(json.dumps(mr))
        if endpoint == 'merge_requests':
            result = [mr] if (query['state'][0] in ['all', mr['state']]
                              and ('labels' not in query or query['labels'][0] == 'cve')) else []
        else:
            result = mr
    elif endpoint.endswith('/notes'):
        result = [dict(id=1, body='Reproduction evidence', author={'username': 'alice'},
                       created_at='2026-12-01T09:00:00.123Z'),
                  dict(id=2, body='*Follow-up evidence*', author={'username': 'bob'},
                       created_at='2026-12-01T12:05:07.456+02:00')]
    elif endpoint.endswith(('/diffs', '/diff')):
        result = [dict(old_path='parser.c', new_path='parser.c', diff='@@ -1 +1 @@\n-old\n+fixed'),
                  dict(old_path='large.c', new_path='large.c', diff='', too_large=True)]
    elif endpoint.startswith('repository/commits/'):
        result = dict(id='a'*40, message='Fix parser', author_name='Alice', web_url='https://gitlab.com/commit')
    elif endpoint.startswith('issues/'):
        result = issues[endpoint.split('/')[1]]
        if os.environ.get('SLOW_ADVISORY_READ'):
            time.sleep(0.15)
    else:
        raise AssertionError((method, endpoint))
    if method != 'GET':
        state_path.write_text(json.dumps(issues))
    if isinstance(result, list):
        assert '--paginate' in args or ('page' in query and endpoint in ['issues', 'merge_requests'])
        assert args[args.index('--output') + 1] == 'ndjson'
        for item in result:
            print(json.dumps(item))
    else:
        print(json.dumps(result))


def local_commit_checks(run, calls, root):
    checkout = root / 'local-only'
    scope = checkout / 'scope'
    scope.mkdir(parents=True)
    git_env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1')

    def git(*args):
        return subprocess.check_output(['git', *args], cwd=checkout, env=git_env, text=True).strip()

    git('init', '-q', '-b', 'main')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    git('commit', '--allow-empty', '-qm', 'Base')
    git('checkout', '-qb', 'side')
    (scope / 'inside.txt').write_text('Inside the working subdirectory\n')
    (checkout / 'outside.txt').write_text('Outside the working subdirectory\n')
    git('add', '.')
    git('commit', '-qm', 'Local edit')
    side = git('rev-parse', 'HEAD')
    git('checkout', '-q', 'main')
    git('merge', '-q', '--no-ff', '-m', 'Clean merge', 'side')
    git('config', 'diff.relative', 'true')
    merge = git('rev-parse', 'HEAD')
    assert git('remote') == ''
    count = len(calls())
    overrides = {key: git_env[key] for key in ['GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM']}
    for ref, sha in [('side', side), ('HEAD', merge)]:
        output = run('review', ref, cwd=scope, overrides=overrides)
        assert 'Review report saved' in output
        prompt = (root / 'prompt').read_text()
        assert f'Source: local commit {sha}' in prompt
        assert '+Inside the working subdirectory' in prompt and '+Outside the working subdirectory' in prompt
    recovery = re.search(r'Recovery files: (.+)', output).group(1)
    assert 'Review report saved' in run('resume', recovery, cwd=scope,
                                        stdin='y\n', overrides=dict(overrides, GSADV_AI='false'))

    git('config', 'core.warnAmbiguousRefs', 'true')
    git('branch', 'ambiguous', merge)
    git('tag', 'ambiguous', side)
    project = ('-r', 'https://github.com/owner/repo')
    run(*project, 'invalid', 'ambiguous', 'Resolved despite warning', cwd=scope, overrides=overrides)
    assert 'Resolved despite warning' in run(*project, 'invalid', side, cwd=scope, overrides=overrides)
    sha256 = 'A' * 64
    run(*project, 'invalid', sha256, 'Full SHA-256 mark', cwd=scope, overrides=overrides)
    assert 'Full SHA-256 mark' in run(*project, 'invalid', sha256.lower(), cwd=scope, overrides=overrides)
    assert len(calls()) == count


def main():
    binary = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix='gsadv-gitlab-smoke-') as directory:
        root = Path(directory)
        version = (Path(__file__).resolve().parents[1] / 'VERSION').read_text().strip()
        for option in ['--version', '-v', 'version']:
            # No Git checkout or provider CLI; invalid settings must not be consulted.
            result = subprocess.run([binary, option], cwd=root,
                                    env=dict(os.environ, PATH=str(root), GSADV_PROVIDER='invalid'),
                                    capture_output=True, text=True, timeout=5)
            assert result.returncode == 0 and result.stdout == f'gsadv {version}\n', result
            assert result.stderr == '', result.stderr
        bindir = root / 'bin'
        bindir.mkdir()
        for name in ['glab', 'gh', 'agent', 'codex']:
            script = bindir / name
            script.write_text(f'#!{sys.executable}\n' + Path(__file__).read_text().split('\n', 1)[1])
            script.chmod(0o755)
        env = {k: v for k, v in os.environ.items() if not k.startswith(('GSADV_', 'GHADV_')) and k not in ['GH_HOST', 'GITLAB_HOST']}
        env.update(PATH=str(bindir) + os.pathsep + env['PATH'], FORGE_FIXTURE=str(root),
                   XDG_STATE_HOME=str(root / 'state'), XDG_CACHE_HOME=str(root / 'cache'),
                   TMPDIR=str(root), EDITOR='true', PAGER='',
                   GSADV_AI=shlex.quote(str(bindir / 'agent')))
        subprocess.run(['git', 'init', '-q', str(root)], check=True)
        subprocess.run(['git', '-C', str(root), 'remote', 'add', 'origin', 'git@gitlab.com:group/sub/repo.git'], check=True)
        (root / 'issues.json').write_text(json.dumps({'42': dict(iid=42, title='Original report',
            description='Original details. CVE-2026-12345', confidential=True, state='opened',
            labels=['security-advisory', 'cve'], web_url='https://gitlab.com/group/sub/repo/-/issues/42',
            updated_at='2026-11-30T16:20:00Z', author={'username': 'reporter'})}))

        def run(*args, expected=0, stdin='', overrides=None, cwd=root):
            p = subprocess.run([binary, *args], cwd=cwd, env=dict(env, **(overrides or {})),
                               input=stdin, text=True, capture_output=True, timeout=30)
            assert (p.returncode == 0) == (expected == 0), (args, p.stdout, p.stderr)
            output = p.stdout + p.stderr
            for path in re.findall(r'^Recovery files: (.+)$', output, re.M):
                assert Path(path).parent.resolve() == root.resolve(), output
            return output

        def calls():
            return [json.loads(line) for line in (root / 'calls').read_text().splitlines()]

        listing = run('ls')
        assert 'GL-42' in listing and '[confidential]' in listing and 'CVE-2026-12345' in listing
        assert 'Usage: gsadv ' in run('--help')
        legacy = {'GHADV_PROVIDER': 'github', 'GHADV_REPO': 'https://github.com/owner/repo'}
        assert 'GitHub report' in run('ls', overrides=legacy)
        current = dict(legacy, GSADV_PROVIDER='gitlab', GSADV_REPO='https://gitlab.com/group/sub/repo')
        assert 'GL-42' in run('ls', overrides=current)
        assert 'GL-42' in run('ls', overrides=dict(legacy, GSADV_PROVIDER='', GSADV_REPO=''))
        assert 'GL-42' in run('--provider', 'gitlab', '-r', 'https://gitlab.com/group/sub/repo', 'ls', overrides=legacy)
        assert 'MR' in run('issues') and 'merged' in run('issues')
        for overrides in [{'GSADV_LABEL': ''}, {'GHADV_LABEL': ''}]:
            assert 'MR' in run('issues', overrides=overrides)
            assert all('labels=' not in c['path'] for c in calls()[-2:])
        run('--label', '', 'issues', overrides={'GSADV_LABEL': 'missing'})
        assert all('labels=' not in c['path'] for c in calls()[-2:])
        run('issues', '', overrides={'GSADV_LABEL': 'cve'})
        assert all('labels=' not in c['path'] for c in calls()[-2:])
        subprocess.run(['git', '-C', str(root), 'config', '--local', 'gsadv.label', 'custom label'], check=True)
        run('issues')
        assert all('labels=custom+label' in c['path'] for c in calls()[-2:])
        run('issues', overrides={'GHADV_LABEL': 'cve'})
        assert all('labels=cve' in c['path'] for c in calls()[-2:])
        run('--label', 'other', 'issues', overrides={'GSADV_LABEL': 'cve'})
        assert all('labels=other' in c['path'] for c in calls()[-2:])
        subprocess.run(['git', '-C', str(root), 'config', '--unset', 'gsadv.label'], check=True)
        for subject in ['Ordinary work', 'Fix parser', 'Prepare fixture release', 'Tagged fix ##security']:
            if subject == 'Fix parser':
                (root / 'preview-fixture.txt').write_text('Previous commit preview fixture\n')
                subprocess.run(['git', '-C', str(root), 'add', 'preview-fixture.txt'], check=True)
            if subject.startswith('Tagged fix'):
                (root / 'preview-fixture.txt').write_text('Local commit preview fixture\n')
                subprocess.run(['git', '-C', str(root), 'add', 'preview-fixture.txt'], check=True)
            # Keep the author distinct from the committer and outside the /fix filter.
            subprocess.run(['git', '-C', str(root), '-c', 'user.name=Fixture',
                            '-c', 'user.email=fixture@example.invalid', 'commit', '--allow-empty',
                            '--author', 'Ada Smith <ada@example.invalid>', '-qm', subject], check=True)
            if subject == 'Prepare fixture release':
                subprocess.run(['git', '-C', str(root), 'tag', 'fixture-latest'], check=True)
                subprocess.run(['git', '-C', str(root), '-c', 'user.name=Fixture',
                                '-c', 'user.email=fixture@example.invalid', '-c', 'tag.gpgSign=false',
                                'tag', '-am', 'Fixture release', 'fixture-v1'], check=True)
            if subject.startswith('Tagged fix'):
                subprocess.run(['git', '-C', str(root), 'tag', 'fixture-head'], check=True)
        assert all(subject in run('log') for subject in ['Ordinary work', 'Fix parser', 'Tagged fix'])
        output = run('--grep', '##(crash|security|vuln|sandbox)', 'log')
        assert 'Tagged fix' in output and 'Ordinary work' not in output and 'Fix parser' not in output
        assert 'fixture-latest' not in output and 'fixture-v1' not in output
        subprocess.run(['git', '-C', str(root), 'config', '--local', 'gsadv.grep', '^Fix'], check=True)
        output = run('log')
        assert 'Fix parser' in output and 'Ordinary work' not in output and 'Tagged fix' not in output
        output = run('--grep', '', 'log')
        assert all(subject in output for subject in ['Ordinary work', 'Fix parser', 'Tagged fix'])
        output = run('log', overrides={'GSADV_GREP': '', 'GHADV_GREP': '^Fix'})
        assert 'Ordinary work' in output
        subprocess.run(['git', '-C', str(root), 'config', '--unset', 'gsadv.grep'], check=True)
        run('-r', 'https://github.com/owner/repo', '--label', '', 'issues')
        assert 'labels=' not in calls()[-1]['path']
        assert calls()[-1]['client'] == 'gh'
        for url, client in [('https://github.com/owner/repo/pull/42', 'gh'),
                            ('https://gitlab.com/group/sub/repo/-/merge_requests/42', 'glab')]:
            count = len(calls())
            output = run('comment', url, 'Manual review with "quotes"\nand another line.', stdin='n\n')
            assert len(calls()) == count
            recovery = re.search(r'Recovery files: (.+)', output).group(1)
            assert 'Comment posted:' in run('resume', recovery, stdin='y\n', overrides={'GSADV_AI': 'false'})
            assert calls()[-1]['client'] == client and calls()[-1]['method'] == 'POST'
            assert calls()[-1]['payload'] == {'body': 'Manual review with "quotes"\nand another line.'}
            count = len(calls())
            assert 'already posted' in run('resume', recovery, overrides={'EDITOR': 'false'})
            assert len(calls()) == count
            output = run('review', url, 'Check bounds and tests', stdin='n\n')
            assert 'Comment saved' in output
            assert 'Extra context: Check bounds and tests' in (root / 'prompt').read_text()
            assert '+fixed' in (root / 'prompt').read_text()
            assert all(c['method'] == 'GET' for c in calls()[count:])
            assert all('security-advisories' not in c['path'] for c in calls()[count:])
            recovery = re.search(r'Recovery files: (.+)', output).group(1)
            run('resume', recovery, stdin='y\n', overrides={'GSADV_AI': 'false'})
            assert calls()[-1]['payload']['body'].startswith('## Review')
        count = len(calls())
        run('review', 'https://gitlab.com/group/sub/repo/-/merge_requests/42', expected=1, overrides={'FAIL_AI': '1'})
        assert all(c['method'] == 'GET' for c in calls()[count:])
        run('comment', 'https://github.com/owner/repo/pull/42', 'Never posted', expected=1, overrides={'EDITOR': 'false'})
        assert all(c['method'] == 'GET' for c in calls()[count:])
        run('comment', 'https://github.com/owner/repo/pull/42', stdin='y\n')
        assert all(c['method'] == 'GET' for c in calls()[count:])
        local_sha = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
        count = len(calls())
        for command in [('review', 'HEAD'), ('-r', 'https://github.com/owner/repo', 'review', local_sha[:12])]:
            assert 'Review report saved' in run(*command)
            prompt = (root / 'prompt').read_text()
            assert f'Source: local commit {local_sha}' in prompt and '+Local commit preview fixture' in prompt
            assert len(calls()) == count
        for command, result in [('new', 'No changes saved to the server'), ('similar', 'Findings report saved')]:
            assert result in run(command, local_sha[:12], overrides={'EDITOR': ': >'})
            prompt = (root / 'prompt').read_text()
            assert f'Source: local commit {local_sha}' in prompt and '+Local commit preview fixture' in prompt
            requests = calls()[count:]
            assert requests and all(c['method'] == 'GET' and c['path'].startswith(
                'projects/group%2Fsub%2Frepo/issues?') for c in requests), requests
            count = len(calls())
        local_commit_checks(run, calls, root)
        remote_url = f'https://github.com/owner/repo/commit/{local_sha}'
        assert 'Review report saved' in run('review', remote_url)
        assert calls()[-1]['path'] == f'repos/owner/repo/commits/{local_sha}'
        assert 'GitHub patch fixture' in (root / 'prompt').read_text()
        assert 'Review report saved' in run('review', 'a'*40)
        assert [c['path'] for c in calls()[count:]] == [f'repos/owner/repo/commits/{local_sha}',
            f'projects/group%2Fsub%2Frepo/repository/commits/{"a"*40}',
            f'projects/group%2Fsub%2Frepo/repository/commits/{"a"*40}/diff?per_page=100']
        issue_url = 'https://gitlab.com/group/sub/repo/-/issues/42'
        count = len(calls())
        output = run('issue-fix', issue_url, 'Keep the parser API')
        assert 'Implemented the issue locally.' in output
        assert (root / 'issue-implementation.txt').read_text() == 'Fixture implementation\n'
        assert 'Keep the parser API' in (root / 'prompt').read_text()
        assert all(c['method'] == 'GET' for c in calls()[count:])
        output = run('issue-review', '42', stdin='n\n')
        assert 'Keep the current parser API' in output and 'Comment saved' in output
        assert all(c['method'] == 'GET' for c in calls()[count:])
        drafts = json.loads(run('review-drafts'))
        assert len(drafts) == 1 and drafts[0]['url'] == issue_url, drafts
        assert 'Keep the current parser API' in drafts[0]['body'], drafts
        recovery = re.search(r'Recovery files: (.+)', output).group(1)
        assert 'Comment posted:' in run('resume', recovery, stdin='y\n', overrides={'GSADV_AI': 'false'})
        assert calls()[-1]['path'].endswith('/issues/42/notes')
        assert json.loads(run('review-drafts')) == []
        output = run('pr-review', '42', stdin='n\n')
        drafts = json.loads(run('review-drafts'))
        assert len(drafts) == 1 and drafts[0]['url'].endswith('/merge_requests/42'), drafts
        assert drafts[0]['body'] == 'Add a regression test for truncated parser input.', drafts
        recovery = re.search(r'Recovery files: (.+)', output).group(1)
        assert 'Cancelled' in run('resume', recovery, overrides={'EDITOR': ': >', 'GSADV_AI': 'false'})
        assert json.loads(run('review-drafts')) == []
        count = len(calls())
        rejected = run('issue-related', issue_url, expected=1, stdin='y\n',
                       overrides={'RELATED_OTHER_PROJECT': '1'})
        assert 'invalid comment target' in rejected and 'Post this comment' not in rejected
        assert all(call['method'] == 'GET' for call in calls()[count:])
        output = run('issue-related', issue_url, stdin='y\nn\n')
        assert 'Issue 43 concerns the same parser.' in output
        assert 'Comment posted:' in output and 'Comment saved' in output
        posts = [call for call in calls()[count:] if call['method'] == 'POST']
        assert len(posts) == 1 and posts[0]['path'].endswith('/issues/42/notes')
        recovery = re.search(r'Recovery files: (.+)', output).group(1)
        count = len(calls())
        output = run('resume', recovery, stdin='y\n', overrides={'GSADV_AI': 'false'})
        assert 'already posted' in output and 'Comment posted:' in output
        assert len(calls()) == count + 1 and calls()[-1]['path'].endswith('/issues/43/notes')
        assert 'visibility: confidential' in run('status', 'GL-42')
        count = len(calls())
        run('invalid', 'GL-42', 'No released version affected')
        assert 'No released version' in run('invalid', 'https://gitlab.com/group/sub/repo/-/issues/42')
        assert len(calls()) == count

        def marked_listing():
            output = run('ls')
            assert '[invalid]' not in output
            return next(line for line in output.splitlines() if 'GL-42' in line)

        marked = marked_listing()
        assert marked.startswith('! '), marked
        run('unmark', 'https://gitlab.com/group/sub/repo/-/issues/42')
        unmarked = marked_listing()
        assert unmarked.startswith('  '), unmarked
        assert marked[2:] == unmarked[2:]
        count = len(calls())
        run('publish', 'GL-42', expected=1)
        run('draft', 'GL-42', expected=1)
        run('ls', 'draft', expected=1)
        run('close', 'GL-42', stdin='n\n')
        assert len(calls()) == count
        assert 'No CVE request was submitted' in run('cve', 'GL-42')
        assert calls()[-1]['method'] == 'GET'
        run('close', 'GL-42', stdin='y\n')
        assert 'closed' in run('ls', 'closed')
        run('reopen', 'GL-42', stdin='y\n')
        assert json.loads((root / 'issues.json').read_text())['42']['confidential'] is True
        output = run('new', 'https://gitlab.com/group/sub/repo/-/merge_requests/42')
        assert 'GL-43' in output
        prompt = (root / 'prompt').read_text()
        assert 'Use glab' in prompt and 'Merged: true' in prompt
        assert 'Follow-up evidence' in prompt and '+fixed' in prompt and 'GitLab omitted' in prompt
        assert 'Reviewed report' in run('show', 'GL-43')
        run('review', 'GL-42')
        assert 'Reviewed report' in run('show', 'GL-42')
        assert json.loads((root / 'issues.json').read_text())['42']['labels'] == ['security-advisory', 'cve']
        output = run('new', 'a'*40, expected=1, overrides={'FAIL_AI': '1'})
        recovery = re.search(r'Recovery files: (.+)', output).group(1)
        assert json.loads((Path(recovery) / 'session.json').read_text())['provider'] == 'gitlab'
        run('resume', recovery, overrides={'GSADV_PROVIDER': 'github', 'GSADV_REPO': 'wrong/repo', 'FAIL_AI': '1'})
        assert calls()[-1]['client'] == 'glab' and calls()[-1]['host'] == 'gitlab.com'
        # A manual draft can be pasted and saved without fetching a source or running AI.
        manual = root / 'manual.md'
        manual.write_text('summary: Manual disclosure\nseverity: low\ncwe: CWE-125\ncredits:\n'
                          'package: parser\necosystem: other\naffected: < 2\npatched: 2\n---\n'
                          'Written by hand.\n')
        count = len(calls())
        editor = f'cp {shlex.quote(str(manual))}'
        output = run('new', overrides={'EDITOR': editor, 'GSADV_AI': 'false'})
        assert 'Opening edit.md' in output
        written = calls()[count:]
        assert len(written) == 1 and written[0]['method'] == 'POST', written
        assert written[0]['payload']['confidential'] is True
        created = next(i for i in json.loads((root / 'issues.json').read_text()).values()
                       if i['title'] == 'Manual disclosure')
        assert created['confidential'] is True and 'Written by hand.' in created['description']
        assert '403' in run('ls', expected=1, overrides={'FAIL_API': '1'})
        assert 'not this host' in run('--provider', 'gitlab', '-r', 'https://code.example/group/sub/repo', 'cve', 'GL-42')
        assert calls()[-1]['host'] == 'code.example'
        assert 'GitHub report' in run('-r', 'https://github.com/owner/repo', 'ls')
        for patched, status in [('1.2.0', '🟢'), ('2.0', '🔵'), ('3.0-rc1', '🟡'),
                                ('4.0', '🔴'), ('>= 1.2.0', '⚪'),
                                ('1.2.0; 2.0', '🟣')]:
            output = run('-r', 'https://github.com/owner/repo', 'ls', overrides={'PATCHED': patched})
            assert 'FIXED IN' in output and 'RELEASE' in output
            assert patched in output and status in output, output
            assert calls()[-1]['path'] == 'repos/owner/repo/releases?per_page=100'
        output = run('-r', 'https://github.com/owner/repo', 'ls',
                     overrides={'PATCHED': '1.2.0', 'FAIL_RELEASES': '1'})
        assert 'GitHub report' in output and '⚪' in output and '🔴' not in output
        output = run('-r', 'https://github.com/owner/repo', 'ls',
                     overrides={'PATCHED': '1.2.0', 'FAIL_RELEASES': 'silent'})
        assert 'GitHub report' in output and '⚪' in output and '🔴' not in output
        output = run('ls')
        assert '🟢' in output and '[confidential]' in output
        output = run('ls', overrides={'FAIL_RELEASES': '1'})
        assert '⚪' in output and '[confidential]' in output and '🔴' not in output
        run('-r', 'https://github.com/owner/repo', 'cve', 'GHSA-abcd-efgh-ijkl')
        assert 'requested*' in run('-r', 'https://github.com/owner/repo', 'ls')
        run('ls', overrides={'GSADV_REPO': 'owner/repo', 'GH_HOST': 'code.example'})
        assert calls()[-1]['client'] == 'gh' and calls()[-1]['host'] == 'code.example'
        assert 'https://code[.]example/' in calls()[-1]['args'][-1]
        report = root / 'save-test' / 'REPORT.md'
        report.parent.mkdir()
        report.write_text('```\nANT-2026-QUICKFIX  [high]  CWE-476  dos\nFixture report\n```\n')
        for command, name, expected in [('fix', 'RESULT.md', 'Verdict: inconclusive'),
                                        ('similar', 'SIMILAR.md', '## Similar bugs')]:
            target = report.with_name(name)
            output = run(command, str(report))
            recovery = Path(re.search(r'Recovery files: (.+)', output).group(1))
            assert expected in target.read_text() and not recovery.exists(), output

            target.unlink()
            target.mkdir()
            output = run(command, str(report))
            recovery = Path(re.search(r'Recovery files: (.+)', output).group(1))
            assert f'Could not save {target.resolve()}' in output, output
            assert expected in (recovery / 'reply.txt').read_text()
            if command == 'fix':
                assert report.with_name('WIP.txt').is_file()
        if os.name == 'posix':
            tui_smoke(binary, root, env)
        batch_checks(binary, root, env, calls)
        print('Passed offline GitLab/GitHub CLI and TUI checks, including batch polling and review.')


def batch_checks(binary, root, env, calls):
    github = ('-r', 'https://github.com/owner/repo')
    fixture = dict(env, GSADV_LABEL='', BATCH_FIXTURE='1', EDITOR='exit 97')

    def batch(*args, expected=0, stdin='', overrides=None, output=subprocess.PIPE):
        result = subprocess.run([binary, *args], cwd=root, env=dict(fixture, **(overrides or {})),
                                input=stdin, text=True, stdout=output, stderr=subprocess.PIPE, timeout=30)
        if expected is not None:
            assert (result.returncode == 0) == (expected == 0), result
        return result

    def js(*args, **kwargs):
        return json.loads(batch(*args, '--json', **kwargs).stdout)

    snapshot = root / 'watch.json'
    when = '2026-12-05T12:00:00Z'
    initial = [[17, 'issue', 'open', 'First issue', 1, when], [42, 'PR', 'open', 'First pull', 0, when]]
    snapshot.write_text(json.dumps(initial))
    pull = 'https://github.com/owner/repo/pull/42'
    issue = js(*github, 'issues', '--kind', 'issue', '--state', 'open')[0]
    assert issue['number'] == 17 and issue['updated_at'] == when and issue['author'] == 'github-dev'
    assert [r['url'] for r in js(*github, 'prs')] == [pull]
    assert 'Discussion evidence' in js(*github, 'pr', '42')['text']
    assert 'diff --git' in batch(*github, 'pr', '42', '--diff').stdout
    discussion = js('issue', '42')['text']
    assert 'Follow-up evidence' in discussion
    assert '### 2026-12-01 10:05:07 @bob' in discussion
    merge_request = js('prs', '--state', 'merged')[0]
    assert merge_request['kind'] == 'mr' and merge_request['author'] == 'alice'

    i = len(calls())
    assert js('mark', pull, 'pinned')['kind'] == 'pin'
    assert all('github.com' not in mark['target'] for mark in js('marks'))
    assert js(*github, 'mark', pull, 'resolved', 'Handled locally')['reason'] == 'Handled locally'
    assert js(*github, 'mark', pull)['kind'] == 'fixed'
    assert any(mark['target'] == pull for mark in js(*github, 'marks'))
    assert js(*github, 'unmark', pull) is None
    assert js(*github, 'mark', pull) is None
    assert calls()[i:] == []
    assert js('mark', 'GL-42', 'important')['kind'] == 'important'
    marks = [m for m in js('marks') if m['kind'] == 'important']
    assert len(marks) == 1 and marks[0]['target'].endswith('/issues/42'), marks
    assert js('issues', '--kind', 'issue', '--mark', 'important')[0]['mark']['kind'] == 'important'
    js('unmark', 'GL-42')

    watch = (*github, 'watch', '--name', 'reminders')
    assert js(*watch) == []
    assert batch(*watch).stdout == ''
    assert len(js(*github, 'watch', '--name', 'catchup', '--include-existing')) == 2
    new = [43, 'PR', 'closed', 'Closed between polls', 0, when]
    update = [17, 'issue', 'open', 'First issue', 2, when]
    snapshot.write_text(json.dumps([update, initial[1], new]))
    failure = batch(*watch, '--json', expected=1, overrides={'FAIL_WATCH': '1'})
    assert failure.stdout == '' and 'page two unavailable' in failure.stderr
    if Path('/dev/full').exists():
        with open('/dev/full', 'w') as full:
            batch(*watch, '--json', expected=1, output=full)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda _: js(*watch), range(2)))
    assert sorted(map(len, results)) == [0, 2], results
    assert {(e['event'], e['item']['number']) for e in results[0] + results[1]} == {('updated', 17), ('new', 43)}
    assert js(*watch, '--kind', 'pr') == []
    assert js(*watch, '--kind', 'issue') == []
    snapshot.write_text(json.dumps([initial[0], new]))
    assert js(*watch, '--new-only') == []
    snapshot.write_text(json.dumps([initial[0], initial[1], new]))
    assert js(*watch) == []
    assert js('watch', '--name', 'reminders', '--kind', 'pr') == []
    # GitLab watches a combined paginated snapshot as well.
    events = js('watch', '--name', 'gitlab', '--include-existing')
    assert {'issue', 'mr'} <= {e['item']['kind'] for e in events}
    assert js('watch', '--name', 'gitlab') == []

    advisory = 'summary: Batch import\nseverity: low\n---\nReviewed change notes.\n'
    created = js('new', '--file', '-', stdin=advisory)['id']
    assert js('show', created)['text'].endswith('Reviewed change notes.')
    assert next(item for item in js('ls') if item['id'] == created)['visibility'] == 'confidential'
    i = len(calls())
    result = js('review', created, '--batch', 'check affected versions')
    assert all(call['method'] == 'GET' for call in calls()[i:])
    assert 'check affected versions' in (root / 'prompt').read_text()
    assert result['changed_fields'] and Path(result['diff']).is_file(), result
    assert 'Verified bounds check' in Path(result['file']).read_text()
    assert js('resume', result['session'], '--batch', overrides={'GSADV_AI': 'false'}) == result
    assert js('edit', created, '--file', '-', stdin=advisory.replace('Batch import', 'Concurrent edit'))['result'] == 'saved'
    i = len(calls())
    assert 'changed since review' in batch('apply-review', result['session'], expected=1).stderr
    assert all(call['method'] == 'GET' for call in calls()[i:])
    js('edit', created, '--file', '-', stdin=advisory)
    alternate = js('review', created, '--batch')
    proposal = Path(alternate['file'])
    proposal.write_text(proposal.read_text().replace('Verified bounds check.', 'Revised release notes.'))
    sessions = [result['session'], alternate['session']]
    with ThreadPoolExecutor(max_workers=2) as pool:
        applied = list(pool.map(lambda session: batch('apply-review', session, '--json', expected=None,
                                                      overrides={'SLOW_ADVISORY_READ': '1'}), sessions))
    assert sorted(p.returncode for p in applied) == [0, 1], applied
    for session, process in zip(sessions, applied):
        if process.returncode == 0:
            assert json.loads(process.stdout)['result'] == 'saved'
            saved_session = session
        else:
            assert 'changed since review' in process.stderr
    i = len(calls())
    assert js('apply-review', saved_session)['result'] == 'unchanged'
    assert all(call['method'] == 'GET' for call in calls()[i:])
    assert js('close', created, '--yes')['state'] == 'closed'
    assert js('reopen', created, '--yes')['state'] == 'opened'
    assert next(item for item in js('ls') if item['id'] == created)['visibility'] == 'confidential'
    i = len(calls())
    batch('publish', created, '--yes', expected=1)
    ghsa = 'GHSA-abcd-efgh-ijkl'
    github_review = js(*github, 'review', ghsa, '--batch')
    assert github_review['id'] == ghsa and github_review['changed_fields']
    assert [call['method'] for call in calls()[i:]] == ['GET']
    i = len(calls())
    batch(*github, 'publish', ghsa, '--batch', expected=1, stdin='y\n')
    batch(*github, 'publish', ghsa, stdin='n\n')
    assert calls()[i:] == []
    assert js(*github, 'publish', ghsa, '--yes')['state'] == 'published'
    assert calls()[-1]['method'] == 'PATCH' and 'state=published' in calls()[-1]['args']

    for command, path in [('issue-review', '/issues/42'), ('pr-review', '/merge_requests/42')]:
        count = len(js('review-drafts'))
        i = len(calls())
        review = js(command, '42', '--batch')
        assert review['id'].endswith(path)
        assert Path(review['file']).read_text().strip()
        revised = f'Manually updated {command}.'
        Path(review['file']).write_text(revised)
        assert js('resume', review['session'], overrides={'GSADV_AI': 'false'}) == review
        drafts = js('review-drafts')
        assert len(drafts) == count + 1 and any(d['body'] == revised for d in drafts)
        assert all(call['method'] == 'GET' for call in calls()[i:])
        batch('post-review', review['session'], expected=1)
        receipt = js('post-review', review['session'], '--yes')['url']
        assert receipt.endswith(path + '#note_99')
        assert calls()[-1]['payload'] == {'body': revised}
        i = len(calls())
        Path(review['file']).unlink()
        assert 'already posted' in batch('resume', review['session'], '--batch', expected=1).stderr
        assert js('post-review', review['session'], '--yes')['url'] == receipt
        assert calls()[i:] == [] and len(js('review-drafts')) == count
    assert 'url' in js('comment', pull, '--file', '-', '--yes', stdin='Standalone comment\n')
    assert calls()[-1]['payload'] == {'body': 'Standalone comment'}

    i = len(calls())
    text = 'Thanks for the "fix".\nAlready resolved in #12.'
    preview = batch('close', pull, text, stdin='n\n')
    assert pull in preview.stdout and text in preview.stdout
    batch('close', pull, '--batch', expected=1)
    batch('close', pull, '--json', expected=1)
    batch('close', pull, '--kind', 'issue', '--yes', expected=1)
    batch('close', 'GL-42', text, '--yes', expected=1)
    batch('close', 'https://github.com/owner/repo/commit/abcd', '--yes', expected=1)
    batch('-r', 'https://github.com/other/repo', 'close', pull, '--yes', expected=1)
    assert calls()[i:] == []
    wrong = batch(*github, 'close', '--kind', 'pr', '17', text, '--yes', expected=1)
    assert issue['url'] in wrong.stderr
    wrong = batch('close', pull.replace('/pull/', '/issues/'), '--yes', expected=1)
    assert pull in wrong.stderr
    for url in ['', 'https://github.com/owner/repo/pull/43', 'https://github.com/other/repo/pull/42']:
        batch('close', pull, text, '--yes', overrides={'CLOSE_TARGET': url}, expected=1)
    batch('close', pull, text, '--yes', overrides={'FAIL_API': '1'}, expected=1)
    assert [c['method'] for c in calls()[i:]] == ['GET'] * 6
    i = len(calls())
    batch('close', pull, text, '--yes', overrides={'FAIL_CLOSE_COMMENT': '1'}, expected=1)
    assert [c['method'] for c in calls()[i:]] == ['GET', 'POST']
    failed = batch('close', pull, text, '--yes', overrides={'FAIL_CLOSE': '1'}, expected=1)
    assert 'Comment posted' in failed.stderr and 'fixture refused to close' in failed.stderr
    i = len(calls())
    assert js('close', pull, text, '--yes') == {'url': pull, 'state': 'closed'}
    assert issue['url'] in batch(*github, 'close', '--kind', 'issue', '17', '  ', stdin='y\n').stdout
    assert [(c['method'], c['path'], c['payload']) for c in calls()[i:]] == [
        ('GET', 'repos/owner/repo/issues/42', {}),
        ('POST', 'repos/owner/repo/issues/42/comments', {'body': text}),
        ('PATCH', 'repos/owner/repo/pulls/42', {'state': 'closed'}),
        ('GET', 'repos/owner/repo/issues/17', {}),
        ('PATCH', 'repos/owner/repo/issues/17', {'state': 'closed'})]

    mr_path = root / 'merge-request.json'
    mr_path.write_text(json.dumps(dict(iid=42, state='opened', web_url=merge_request['url'])))
    i = len(calls())
    assert js('close', '--kind', 'pr', '42', '--yes')['url'] == merge_request['url']
    url = 'https://gitlab.com/group/sub/repo/-/issues/42'
    assert js('close', url, text, '--yes')['state'] == 'closed'
    assert [(c['method'], c['path'].split('/', 2)[2], c['payload']) for c in calls()[i:]] == [
        ('PUT', 'merge_requests/42', {'state_event': 'close'}),
        ('POST', 'issues/42/notes', {'body': text}),
        ('PUT', 'issues/42', {'state_event': 'close'})]
    assert json.loads((root / 'issues.json').read_text())['42']['confidential'] is True


def tui_smoke(binary, root, env):
    import fcntl
    import pty
    import select
    import struct
    import termios

    finding = root / FINDING
    finding.mkdir(parents=True)
    report = ('```\nANT-2026-QUICKFIX  [high]  CWE-476  dos\nFixture report\n```\n\n'
              '# Viewer heading\n\n**Bold text** and `inline code`\n\n'
              + ''.join(f'Scroll line {i:02}\n' for i in range(60))
              + '\n**' + '界' * 43 + 'wrap tail**\n')
    (finding / 'REPORT.md').write_text(report)
    (finding / 'suggested.patch').write_text('Fixture patch\n')
    result_path = root / 'ANTFIND' / 'ANT-2026-FOLLOWUP' / 'RESULT.md'
    result_path.parent.mkdir()
    follow_up_result = ('**Left unfixed:** Preserve the original label.\n\n'
                        '## Left unfixed (separate issues)\n- Keep the saved settings.\n'
                        '- Keep empty rows.\n\n## Commit\nFixture result marker.\n')
    result_path.write_text(follow_up_result)
    edited_report = report.replace('# Viewer heading', '# Edited viewer heading')
    editor = root / 'bin' / 'viewer editor'
    editor.write_text(f'#!{sys.executable}\n' + '''\
import json
import os
from pathlib import Path
import sys
import termios

flag, filename = sys.argv[1:]
assert flag == '--fixture'
path = Path(filename)
if path.name == 'view.md':
    flags = termios.tcgetattr(0)[3]
    cooked = termios.ICANON | termios.ECHO | termios.ISIG
    assert flags & cooked == cooked
    assert path.parent.stat().st_mode & 0o777 == 0o700
    source_edit = Path('source-edit.json')
    if source_edit.exists():
        edit = json.loads(source_edit.read_text())
        assert path.read_text() == edit['original']
        path.write_text(edit['updated'])
        sys.exit(0)
    path.write_text(path.read_text().replace('# Viewer heading', '# Edited viewer heading'))
    if Path('fail-viewer-editor').exists():
        sys.exit(7)
''')
    editor.chmod(0o700)

    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 140, 0, 0))
    tui_env = dict(env, TERM='xterm-256color', NO_COLOR='', VCOLORS='', GSADV_ICONS='',
                   EDITOR=f'{shlex.quote(str(editor))} --fixture',
                   GSADV_GREP='^(Ordinary work|Fix parser|Tagged fix)', GSADV_LABEL='cve', GSADV_SMOKE_HOLD_REQUESTS='1')
    calls_path = root / 'calls'
    first_tui_call = len(calls_path.read_text().splitlines())
    release_requests = root / 'release-tui-requests'
    process = subprocess.Popen([binary], cwd=root, env=tui_env,
                               stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
    os.close(slave)

    def until(needle):
        output = b''
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if select.select([master], [], [], 0.1)[0]:
                output += os.read(master, 65536)
                # A PTY read may split a redraw between its tab header and footer.
                # Wait for autowrap to be restored before inspecting that frame.
                if (needle.encode() in output
                        and output.rfind(b'\x1b[?7l') <= output.rfind(b'\x1b[?7h')):
                    return output.decode(errors='replace')
        raise AssertionError((needle, output.decode(errors='replace')))

    try:
        reports = until('[Reports 1 (all)]')
        assert 'Fixture report' in reports, reports
        os.write(master, b'\r')
        preview = until('Viewer heading')
        assert 'Preview ANT-2026-QUICKFIX' in preview, preview
        os.write(master, b'\t')
        until('Preview ANT-2026-FOLLOWUP')
        os.write(master, b'\t')
        until('[Unstaged ')
        os.write(master, b'\t')
        until('[Agents ')
        os.write(master, b'\t')
        until('[Failed ')
        os.write(master, b'\t')
        until('+Local commit preview fixture')
        os.write(master, b'\t')
        waiting = until('Waiting for items...')
        assert '[issues ' in waiting, waiting
        os.write(master, b'\x1b[Z')
        until('+Local commit preview fixture')
        os.write(master, b'\x1b[Z')
        until('[Failed ')
        os.write(master, b'\x1b[Z')
        until('[Agents ')
        os.write(master, b'\x1b[Z')
        until('[Unstaged ')
        os.write(master, b'\x1b[Z')
        until('Preview ANT-2026-FOLLOWUP')
        os.write(master, b'\x1b[Z')
        until('Viewer heading')
        os.write(master, b'q')
        until('local git:')
        os.write(master, b'H')
        commits = until('[commits 3]')
        assert re.search(r'DATE +AUTHOR +ADVISORY +SUBJECT', commits), commits
        assert commits.count('Ada Smith') >= 3, commits
        assert re.search(r'\[commits 3\].*\| 🐛 issues\b.*\| 🔀 MRs\b.*\| 🛡️ disclosures\b.*\| 📋 Reports\b.*\| 📌 Follow-ups\b', commits), commits
        separator = '── fixture-latest, fixture-v1 ─'
        assert '── fixture-head ─' in commits, commits
        assert 'Prepare fixture release' not in commits, commits
        assert re.search(r'Tagged fix ##security[^\r\n]*' + separator + r'[^\r\n]*Fix parser', commits), commits
        os.write(master, b'j')
        assert re.search(r'\x1b\[7m(?:[^\x1b]|\x1b\[(?!27m)[0-9;]*m)*Fix parser', until('Fix parser'))
        os.write(master, b'k')
        assert re.search(r'\x1b\[7m(?:[^\x1b]|\x1b\[(?!27m)[0-9;]*m)*Tagged fix', until('Tagged fix'))
        os.write(master, b'Lhhhhh')
        disclosures_loading = until('[disclosures 0 (all) loading...]')
        assert 'FIXED IN' in disclosures_loading and 'RELEASE' in disclosures_loading, disclosures_loading

        # All three GitLab tabs must start their first request before any can finish.
        expected = {('issues', 'all', False), ('issues', 'opened', True), ('merge_requests', 'opened', True)}
        deadline = time.monotonic() + 5
        started = set()
        while time.monotonic() < deadline:
            for line in calls_path.read_text().splitlines()[first_tui_call:]:
                url = urlsplit(json.loads(line)['path'])
                query = parse_qs(url.query)
                started.add((url.path.rsplit('/', 1)[-1], query['state'][0], 'page' in query))
            if expected <= started:
                break
            time.sleep(0.01)
        assert expected <= started, started
        release_requests.touch()

        opening = until('[confidential]')
        assert '🟢' in opening, opening
        os.write(master, b'\r')
        disclosure = until('Verified bounds check.')
        assert 'Preview GL-42' in disclosure and '[disclosures ' in disclosure, disclosure
        os.write(master, b'q')
        until('local git:')
        os.write(master, b'/')
        until('Filter text:')
        os.write(master, b'released\r')
        until('/released')
        os.write(master, b's')
        details = until('Affected:')
        assert 'Fixed in: 2 (released)' in details and 'parser: < 2' in details
        os.write(master, b'\x1b')
        until('disclosures')
        os.write(master, b'a')
        menu = until('Choose a key')
        assert 'CVE request instructions' in menu and 'p publish' not in menu
        os.write(master, b'c')
        until('No CVE request was submitted')
        os.write(master, b'\x1b')
        until('disclosures')
        os.write(master, b'i')
        until('Reason:')
        local_reason = ('Not shipped; introduced after the previous release and fixed before '
                        'the next release. ' * 3 + 'END OF SAVED REASON')
        os.write(master, (local_reason + '\r').encode())
        tagged = until('Marked GL-42 invalid locally')
        assert 'Not shipped' in tagged and '[invalid]' not in tagged
        assert re.search(r'! .*GL-42', tagged), tagged
        os.write(master, b'i')
        saved = until('e: edit reason; Enter/Esc: back')
        assert 'Saved local invalid tag for GL-42' in saved and 'Not shipped' in saved
        assert 'END OF SAVED REASON' in saved
        os.write(master, b'e')
        until('Reason:')
        os.write(master, b'\x1b')
        until('! invalid')
        os.write(master, b'I')
        until('Removed local invalid tag')
        os.write(master, b'H')
        until('[commits 3]')
        os.write(master, b'/')
        until('Filter text:')
        os.write(master, b'fix\r')
        until('[commits 2]')
        os.write(master, b'\r')
        commit = until('+Local commit preview fixture')
        assert 'Preview ' in commit, commit
        assert 'diff --git a/preview-fixture.txt b/preview-fixture.txt' in commit, commit
        assert '\x1b[31m-Previous commit preview fixture\x1b[0m' in commit, commit
        assert '\x1b[32m+Local commit preview fixture\x1b[0m' in commit, commit
        older = subprocess.check_output(['git', 'rev-parse', 'HEAD~2'], cwd=root, text=True).strip()
        os.write(master, b'j')
        next_commit = until(f'commit {older}')
        assert f'Preview {older}' in next_commit, next_commit
        assert re.search(r'\x1b\[7m(?:[^\x1b]|\x1b\[(?!27m)[0-9;]*m)*Fix parser', next_commit), next_commit
        # At the end of the filtered list, keep the preview and accept filenames with n/p.
        os.write(master, b'\x1b[B:w next preview.txt\r')
        until('Saved next preview.txt')
        assert (root / 'next preview.txt').read_text().startswith(f'commit {older}\n')
        os.write(master, b'\x1b[A')
        until('+Local commit preview fixture')
        os.write(master, b'\x1b[B')
        until(f'commit {older}')
        os.write(master, b'k')
        until('+Local commit preview fixture')
        os.write(master, b'\t')
        issue_preview = until('Confidential: true')
        assert 'Preview https://gitlab.com/group/sub/repo/-/issues/42' in issue_preview, issue_preview
        os.write(master, b'\x1b[Z')
        until('+Local commit preview fixture')
        os.write(master, b'q')
        until('local git:')
        os.write(master, b'v')
        commit = until('+Local commit preview fixture')
        assert '\x1b[31m-Previous commit preview fixture\x1b[0m' in commit, commit
        assert '\x1b[32m+Local commit preview fixture\x1b[0m' in commit, commit
        os.write(master, b':w commit discarded\x17copy.patch\r')
        until('Saved commit copy.patch')
        saved_patch = (root / 'commit copy.patch').read_text()
        assert '-Previous commit preview fixture\n+Local commit preview fixture\n' in saved_patch
        assert '\x1b' not in saved_patch
        os.write(master, b'q')
        until('[commits 2]')
        os.write(master, b'r')
        until('AI run [Review with AI]')
        os.write(master, b'e')
        until('Extra context:')
        os.write(master, b'Check local commit\r')
        until('AI run [')
        os.write(master, b'\r')
        review = until('<path> save')
        assert 'Verified the supplied diff.' in review, review
        assert '+Local commit preview fixture' in (root / 'prompt').read_text()
        os.write(master, b'q')
        until('review done.')
        os.write(master, b'\r')
        until('[commits 2]')
        os.write(master, b'\t')
        issues = until('[issues 1 (opened)]')
        assert 'Reviewed report' in issues and 'Fix parser' not in issues
        assert '2026-11-30' in issues and '@reporter' in issues
        os.write(master, b'a')
        menu = until('Choose a key')
        assert 'D write a discussion comment' in menu and 'f implement the issue locally' in menu
        assert 'R investigate requirements' in menu and 'B find related issues' in menu
        os.write(master, b'R')
        until('AI run [Investigate this issue and draft a comment]')
        os.write(master, b'e')
        until('Extra context:')
        os.write(master, b'Keep the parser API\r')
        until('AI run [')
        os.write(master, b'\r')
        comment = until('Post this comment to https://gitlab.com/group/sub/repo/-/issues/42?')
        assert 'Keep the current parser API' in comment, comment
        os.write(master, b'n\r')
        until('issue-review done.')
        os.write(master, b'\r')
        until('[issues 1 (opened)]')
        os.write(master, b'u')
        until('[Unstaged 1]')
        os.write(master, b'\r')
        until('Keep the current parser API')
        os.write(master, b'q')
        until('local git:')
        os.write(master, b'H')
        until('[commits 2]')
        os.write(master, b'\t')
        until('[issues 1 (opened)]')
        os.write(master, b'\t')
        mrs = until('[MRs 0 (opened)]')
        assert 'Fix parser' not in mrs and 'Reviewed report' not in mrs
        os.write(master, b'>')
        until('[MRs 0 (closed)]')
        os.write(master, b'>')
        mrs = until('[MRs 1 (merged)]')
        assert '2026-12-01' in mrs and '@alice' in mrs
        os.write(master, b'\x1b[Z')
        issues = until('[issues ')
        assert '(opened)]' in issues and 'Reviewed report' in issues
        os.write(master, b'<')
        until('(all)]')
        os.write(master, b'\t')
        until('[MRs 1 (merged)]')
        os.write(master, b'>')
        until('[MRs 1 (all)]')
        os.write(master, b'v')
        diff = until('+fixed')
        assert 'diff --git a/parser.c b/parser.c' in diff, diff
        assert '\x1b[32m+fixed\x1b[0m' in diff and 'Merge request report' not in diff, diff
        seen_dir = root / 'cache' / 'gsadv' / 'seen-v1'
        assert not list(seen_dir.glob('*.json'))
        os.write(master, b'q')
        until('[MRs 1 (all)]')
        os.write(master, b'\r')
        preview = until('Merge request report')
        assert '[Description]' in preview and '+fixed' not in preview and 'Follow-up evidence' not in preview, preview
        assert '\x1b[2mfilter' in preview and 'quit' not in preview, preview
        assert '\x1b[0;1mMerge request report\x1b[0m' in preview, preview
        os.write(master, b'\t')
        comments = until('Follow-up evidence')
        assert '[Comments]' in comments and '\x1b[0;3mFollow-up evidence\x1b[0m' in comments, comments
        assert '2026-12-01 09:00:00 @alice' in comments and '2026-12-01 10:05:07 @bob' in comments, comments
        os.write(master, b'o')
        fullscreen = until('Follow-up evidence')
        assert 'Preview https://' not in fullscreen and '<path> save' in fullscreen, fullscreen
        os.write(master, b'q')
        until('[Comments]')
        os.write(master, b'/')
        until('Filter text:')
        os.write(master, b'\x1b')
        until('[Comments]')
        os.write(master, b'\t')
        diff = until('+fixed')
        assert '[Diff]' in diff, diff
        os.write(master, b'\x1b[Z')
        until('Follow-up evidence')
        seen, = [item for path in seen_dir.glob('*.json') for item in json.loads(path.read_text())]
        assert seen['url'].endswith('/-/merge_requests/42') and seen['comments'] == 2, seen
        os.write(master, b'v')
        until('+fixed')
        os.write(master, b'q')
        until('Follow-up evidence')
        os.write(master, b'q')
        until('[MRs 1 (all)]')
        os.write(master, b'=')
        until('State for MRs')
        os.write(master, b'k\r')
        until('[MRs 1 (merged)]')
        os.write(master, b'>')
        until('[MRs 1 (all)]')
        os.write(master, b'r')
        until('AI run [Review with AI]')
        os.write(master, b'\x1b')
        until('[MRs ')
        os.write(master, b'a')
        menu = until('Choose a key')
        assert 'M squash and commit locally' in menu and 'Q quick review' in menu and 'D write a discussion comment' in menu
        os.write(master, b'\x1b')
        until('[MRs ')
        os.write(master, b'/')
        until('Filter text:')
        os.write(master, b'Fix parser\r')
        until('/Fix parser')
        os.write(master, b'Lhhh')
        until('[Follow-ups 3 (all)]')
        os.write(master, b'\r')
        preview = until('<path> save')
        assert 'Preview ANT-2026-FOLLOWUP · Follow-up 1' in preview, preview
        assert 'Preserve the original label.' in preview, preview
        os.write(master, b'q')
        until('[Follow-ups 3 (all)]')
        os.write(master, b'o')
        until('Fixture result marker.')
        os.write(master, b'q')
        until('[Follow-ups 3 (all)]')
        os.write(master, b'a')
        menu = until('Choose a key')
        assert 'f fix locally with AI' in menu and 'o view its RESULT.md' in menu, menu
        os.write(master, b'f')
        until('AI run [')
        os.write(master, b'e')
        until('Extra context:')
        os.write(master, b'Check empty labels\r')
        until('AI run [')
        os.write(master, b'\r')
        until('<path> save')
        os.write(master, b'q')
        until('Press Enter to return')
        assert (root / 'follow-up-implementation.txt').is_file()
        assert result_path.read_text() == follow_up_result
        os.write(master, b'\r')
        until('[Follow-ups 3 (all)]')
        os.write(master, b'm')
        until('Choose a key')
        os.write(master, b'f')
        until('Note (optional):')
        os.write(master, b'Reviewed\r')
        until('fixed: Reviewed')
        os.write(master, b'>')
        until('[Follow-ups 2 (open)]')
        os.write(master, b'>')
        until('[Follow-ups 1 (fixed)]')
        os.write(master, b'h')
        until('[Reports 1 (all)]')
        os.write(master, b'a')
        until('= choose state (< previous, > next)')
        os.write(master, b'>')
        until('[Reports 0 (critical)]')
        os.write(master, b'P')
        until('No reports match the current filters.')
        os.write(master, b'q')
        until('[Reports 0 (critical)]')
        os.write(master, b'<')
        until('[Reports 1 (all)]')
        os.write(master, b'a')
        until('P progress by report type')
        os.write(master, b'P')
        progress = re.sub(r'\x1b\[[0-9;]*m', '', until('0/1 solved'))
        assert re.search(r'NULL-DEREF\s+1\s+0\s+1\s+\[-+\]\s+0%', progress), progress
        # A verdict arriving from another terminal updates the open summary.
        (finding / 'RESULT.md').write_text('Verdict: already fixed\n')
        progress = re.sub(r'\x1b\[[0-9;]*m', '', until('1/1 solved'))
        assert re.search(r'NULL-DEREF\s+1\s+1\s+0\s+\[#+\]\s+100%', progress), progress
        (finding / 'RESULT.md').unlink()
        until('0/1 solved')
        os.write(master, b'\r')
        until('/NULL-DEREF')
        os.write(master, b'/')
        until('Current: NULL-DEREF')
        os.write(master, b'\r')
        until('[Reports 1 (all)]')
        os.write(master, b'\r')
        split = until('<path> save')
        assert '[Reports 1 (all)]' in split and 'Preview ANT-2026-QUICKFIX' in split, split
        assert '\x1b[1;36mViewer heading' in split, split
        os.write(master, b'f')
        until('AI run [Fix report with AI]')
        os.write(master, b'q')
        until('Viewer heading')
        os.write(master, b'\x1b[6~')
        moved = until('<path> save')
        pos = re.search(r'\x1b\[12;1H\x1b\[0mScroll line (\d+)', moved)
        assert pos, moved
        line = int(pos.group(1))
        os.write(master, b'\r')
        until(f'\x1b[12;1H\x1b[0mScroll line {line + 1:02}')
        os.write(master, b'n')
        until(f'\x1b[12;1H\x1b[0mScroll line {line + 2:02}')
        os.write(master, b'p')
        until(f'\x1b[12;1H\x1b[0mScroll line {line + 1:02}')
        os.write(master, b'p')
        until(f'\x1b[12;1H\x1b[0mScroll line {line:02}')
        os.write(master, b'\x1b[<65;2;12M')
        until(f'\x1b[12;1H\x1b[0mScroll line {line + 1:02}')
        os.write(master, b'\x1b[<64;2;12M')
        until(f'\x1b[12;1H\x1b[0mScroll line {line:02}')
        os.write(master, b'l')
        until(f'\x1b[12;1H\x1b[0mScroll line {line + 18:02}')
        os.write(master, b'h')
        until(f'\x1b[12;1H\x1b[0mScroll line {line:02}')
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 33, 55, 0, 0))
        moved = until('<path> save')
        assert f'\x1b[13;1H\x1b[0mScroll line {line:02}' in moved, moved
        tab_bar = re.search(r'\x1b\[1;1H[^\r\n]*?\x1b\[K', moved).group()
        assert '[Reports 1 (all)]' in tab_bar and all(icon in tab_bar for icon in '📜🐛🔀🛡📋📌✏🤖'), tab_bar
        os.write(master, b':w split copy.md\r')
        until('Saved split copy.md')
        assert (root / 'split copy.md').read_bytes() == report.encode()
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 140, 0, 0))
        os.write(master, b':e\r')
        edited = until('Edited document')
        assert 'Preview ANT-2026-QUICKFIX' in edited and f'Scroll line {line:02}' in edited, edited
        os.write(master, b'g')
        until('Edited viewer heading')
        os.write(master, b':w edited split.md\r')
        until('Saved edited split.md')
        assert (root / 'edited split.md').read_text() == edited_report
        os.write(master, b'q')
        until('[Reports 1 (all)]')
        os.write(master, b'v')
        rendered = until('<path> save')
        assert '\x1b[1;36mViewer heading' in rendered and '\x1b[0;33m`inline code`' in rendered, rendered
        assert ':e' in rendered, rendered
        os.write(master, b'\x1b[6~')
        scrolled = until('<path> save')
        position = re.search(r'\x1b\[1;1H\x1b\[0m(Scroll line \d+)', scrolled)
        assert position, scrolled
        next_line = int(position.group(1).rsplit(' ', 1)[-1]) + 1
        anchor = f'Scroll line {next_line:02}'
        os.write(master, b'\n')
        until(f'\x1b[1;1H\x1b[0m{anchor}')
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 32, 55, 0, 0))
        resized = until('\x1b[32;1H')
        assert f'\x1b[1;1H\x1b[0m{anchor}' in resized, resized
        os.write(master, b'G')
        wrapped = until('界' * 16 + 'wrap tail')
        assert '\x1b[0;1m' + '界' * 27 in wrapped, wrapped
        assert '\x1b[0;1m' + '界' * 16 + 'wrap tail' in wrapped, wrapped
        os.write(master, b':w viewer copy.md\r')
        until('Saved viewer copy.md')
        exported = root / 'viewer copy.md'
        assert exported.read_bytes() == report.encode()
        os.write(master, b':w viewer copy.md\r')
        until('Save failed:')
        assert exported.read_bytes() == report.encode()
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', 30, 140, 0, 0))
        fail_editor = root / 'fail-viewer-editor'
        fail_editor.touch()
        os.write(master, b':e\r')
        until('Edit failed: editor exited with status 7')
        fail_editor.unlink()
        os.write(master, b'g')
        until('Viewer heading')
        os.write(master, b':e\r')
        edited = until('Edited document')
        assert 'Edited viewer heading' in edited, edited
        os.write(master, b':w edited viewer.md\r')
        until('Saved edited viewer.md')
        assert (root / 'edited viewer.md').read_text() == edited_report
        assert (finding / 'REPORT.md').read_text() == report
        assert not list(root.glob('gsadv-view-*'))
        os.write(master, b':q\r')
        until('[Reports 1 (all)]')
        os.write(master, b'a')
        menu = until('Choose a key')
        assert 'f fix with AI and choose commit options' in menu and 'F quickfix with AI' in menu and 'x confirm' not in menu, menu
        os.write(master, b'f')
        launch = until('Commit, push and open a PR/MR')
        default_agent = f'a  Agent        {tui_env["GSADV_AI"]}'
        assert default_agent in launch, launch
        assert 'p  Select box' in launch, launch
        os.write(master, b'o')
        until('Commit locally only')
        os.write(master, b'o')
        until('Leave changes uncommitted')
        os.write(master, b'A')
        until('Choose agent for this run')
        os.write(master, b'\x1b')
        launch = until(default_agent)
        assert 'Leave changes uncommitted' in launch, launch
        os.write(master, b'ss')
        launch = until('p  Pmai box')
        assert 'Agent        Pmai (box)' in launch, launch
        os.write(master, b'p')
        until('Pmai project path or box ID')
        os.write(master, b'\x1b')
        until('p  Pmai box')
        os.write(master, b's')
        until(default_agent)
        os.write(master, b'a')
        until('2 codex exec -')
        os.write(master, b'j\r')
        launch = until('a  Agent        codex exec -')
        assert 'Leave changes uncommitted' in launch, launch
        os.write(master, b'f')
        until('Background')
        os.write(master, b'f')
        until('Foreground')
        os.write(master, b'\r')
        until('<path> save')
        os.write(master, b'q')
        until('Press Enter to return')
        assert (root / 'codex-ran').exists()
        assert not (root / '.gsadv.ini').exists()
        assert 'Build and run the relevant tests against the fixed code' in (root / 'prompt').read_text()
        assert 'Do not stage, commit, push' in (root / 'prompt').read_text()
        assert 'run git commit' not in (root / 'prompt').read_text()
        assert (finding / 'RESULT.md').read_text().startswith('Verdict: inconclusive')
        os.write(master, b'\r')
        until('[Reports 1 (all)]')
        os.write(master, b'a')
        until('Choose a key')
        (root / 'fail-agent').touch()
        os.write(master, b'F')
        launch = until('Commit locally only')
        assert default_agent in launch, launch
        os.write(master, b'o')
        until('Leave changes uncommitted')
        os.write(master, b'o')
        until('Commit locally only')
        os.write(master, b'e')
        until('Extra context:')
        os.write(master, b'Check the guard\r')
        until('AI run [')
        os.write(master, b'\r')
        failure = re.sub(r'\x1b\[[0-9;]*m', '', until('\r\n> '))
        assert '✗ quickfix failed' in failure and 'r retry' in failure and 'u resume without AI' in failure, failure
        assert 'e edit context' in failure and 'a change agent' in failure and 'T retry options' in failure, failure
        os.write(master, b'T')
        retry = until('Check the guard')
        assert 'Commit locally only' in retry and default_agent in retry, retry
        os.write(master, b'\x1b')
        until('Enter return')
        os.write(master, b'r')
        until('<path> save')
        os.write(master, b'q')
        until('Press Enter to return')
        prompt = (root / 'prompt').read_text()
        assert prompt.startswith('Quickfix report ANT-2026-QUICKFIX')
        assert 'Use static inspection only' in prompt and 'run tests or reproducers' in prompt
        assert 'Report directory files: suggested.patch' in prompt and report.strip() in prompt
        assert f'write a draft advisory to {finding.resolve() / "ADVISORY.md"}' in prompt
        assert 'Extra context: Check the guard' in prompt and '{{' not in prompt
        assert (finding / 'RESULT.md').read_text().startswith('Verdict: confirmed')
        assert (finding / 'ADVISORY.md').is_file() and not (finding / 'WIP.txt').exists()
        os.write(master, b'\r')
        until('[Reports 1 (all)]')
        os.write(master, b'a')
        until('V view ADVISORY.md')
        os.write(master, b'V')
        until('Fixture advisory from static inspection')
        os.write(master, b'q')
        until('[Reports 1 (all)]')
        os.write(master, b'\x1b[Z')
        disclosures = until('[disclosures ')
        assert '/released' in disclosures and '/Fix parser' not in disclosures
        os.write(master, b'\t')
        until('[Reports ')
        os.write(master, b'\x1b[Z\x1b[Z')
        mrs = until('[MRs ')
        assert '/Fix parser' in mrs
        os.write(master, b'\x1b[Z')
        issues = until('[issues ')
        assert 'Reviewed report' in issues and 'Fix parser' not in issues
        # h/l are aliases for shift-tab/tab.
        os.write(master, b'l')
        until('[MRs ')
        os.write(master, b'h')
        until('[issues ')
        os.write(master, b',')
        until('label=cve')
        os.write(master, b'j\r')
        until('Set label in')
        os.write(master, b'\x15custom label\r')
        until('Saved label.')
        assert (root / '.gsadv.ini').read_text() == 'label=custom label\n'
        os.write(master, b'q')
        until('[issues 0 (all)]')
        os.write(master, b'\t')
        until('[MRs 0 (all)]')
        calls = [json.loads(line) for line in (root / 'calls').read_text().splitlines()]
        assert all('labels=custom+label' in c['path'] for c in calls[-2:])
        os.write(master, b',')
        until('label=custom label')
        os.write(master, b'j\r')
        until('Set label in')
        os.write(master, b'\x15\r')
        until('Saved label.')
        os.write(master, b'q')
        mrs = until('[MRs 1 (all)]')
        assert '/Fix parser' in mrs
        calls = [json.loads(line) for line in (root / 'calls').read_text().splitlines()]
        assert all('labels=' not in c['path'] for c in calls[-2:])
        count = len(calls)
        os.write(master, b',')
        until('Settings |')
        os.write(master, b'j\r')
        until('Set label in')
        os.write(master, b'cancelled\x1b')
        until('Settings |')
        os.write(master, b'q')
        mrs = until('[MRs ')
        assert '/Fix parser' in mrs
        assert (root / '.gsadv.ini').read_text() == 'label=\n'
        assert len((root / 'calls').read_text().splitlines()) == count
        os.write(master, b'\x1b[Z')
        issues = until('[issues ')
        assert 'Reviewed report' in issues and 'Fix parser' not in issues
        original_issue = json.loads((root / 'issues.json').read_text())['42']
        description = original_issue['description'] + '\n\nUpdated with "quotes" and café.\n'
        (root / 'source-edit.json').write_text(json.dumps(dict(original=original_issue['description'], updated=description)))
        os.write(master, b'a')
        menu = until('Choose a key')
        assert 't change title' in menu and 'E edit description in $EDITOR' in menu
        os.write(master, b'E')
        until('Save description for https://gitlab.com/group/sub/repo/-/issues/42?')
        os.write(master, b'n')
        until('Edit cancelled.')
        assert json.loads((root / 'issues.json').read_text())['42'] == original_issue
        os.write(master, b'E')
        until('Save description for https://gitlab.com/group/sub/repo/-/issues/42?')
        os.write(master, b'y')
        until('Updated description.')
        assert json.loads((root / 'issues.json').read_text())['42'] == dict(original_issue, description=description)
        os.write(master, b'\t')
        until('[MRs 1 (all)]')
        os.write(master, b'a')
        until('Choose a key')
        os.write(master, b't')
        until('Title: Fix parser')
        os.write(master, b'\x15Fix parser on empty input\r')
        until('Save title for https://gitlab.com/group/sub/repo/-/merge_requests/42?')
        os.write(master, b'y')
        until('Fix parser on empty input')
        mutations = [json.loads(line) for line in calls_path.read_text().splitlines()]
        assert [c['payload'] for c in mutations[count:] if c['method'] == 'PUT'] == [
            {'description': description}, {'title': 'Fix parser on empty input'}]
        mr = json.loads((root / 'merge-request.json').read_text())
        assert mr['description'] == '**Merge request report**' and mr['state'] == 'merged', mr
        os.write(master, b'\x1b[Z')
        until('[issues ')
        os.write(master, b'X')
        until('Comment (optional)')
        os.write(master, b'Fixed in #43\r')
        confirmation = until('Post this comment and close https://gitlab.com/group/sub/repo/-/issues/42?')
        assert 'Fixed in #43' in confirmation
        os.write(master, b'y')
        until('Closed https://gitlab.com/group/sub/repo/-/issues/42')
        writes = [json.loads(line) for line in calls_path.read_text().splitlines()[len(mutations):]]
        assert [c['payload'] for c in writes if c['method'] != 'GET'] == [
            {'body': 'Fixed in #43'}, {'state_event': 'close'}]
        assert json.loads((root / 'issues.json').read_text())['42'] == dict(original_issue, description=description, state='closed')
        os.write(master, b'q')
        assert process.wait(timeout=10) == 0
    finally:
        release_requests.touch()
        if process.poll() is None:
            process.kill()
            process.wait()
        os.close(master)


if __name__ == '__main__':
    if Path(sys.argv[0]).name in ['glab', 'gh', 'agent', 'codex']:
        stub()
    else:
        main()
