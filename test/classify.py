#!/usr/bin/env python3
"""Exercise label proposals and GitHub writes through the CLI and TUI offline."""

import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

from credits import Terminal


PROJECT = 'https://github.com/owner/repo'
ISSUE = PROJECT + '/issues/17'
PR = PROJECT + '/pull/42'


def github_fixture():
    args = sys.argv[2:]
    endpoint = next(arg for arg in args if arg.startswith('repos/owner/repo/'))
    path = endpoint.split('?', 1)[0].removeprefix('repos/owner/repo/')
    root = Path(os.environ['CLASSIFY_FIXTURE'])
    catalog = json.loads((root / 'catalog.json').read_text())
    assigned = json.loads((root / 'assigned.json').read_text())
    if '--method' in args:
        assert args[args.index('--method') + 1] == 'POST'
        payload = json.loads(Path(args[args.index('--input') + 1]).read_text())
        with (root / 'writes').open('a') as log:
            print(json.dumps([path, payload]), file=log)
        if path == 'labels':
            assert payload['name'] not in catalog
            catalog[payload['name']] = payload['description']
            (root / 'catalog.json').write_text(json.dumps(catalog))
            print(payload['name'])
        else:
            assert path in ['issues/17/labels', 'issues/42/labels']
            number = path.split('/')[1]
            assert all(name in catalog for name in payload['labels'])
            assigned[number] += [name for name in payload['labels'] if name not in assigned[number]]
            (root / 'assigned.json').write_text(json.dumps(assigned))
            print('\n'.join(assigned[number]))
    elif path == 'labels':
        assert '--paginate' in args and '@json' in args[args.index('--jq') + 1]
        for name, description in catalog.items():
            print(json.dumps({'name': name, 'description': description}))
    elif path in ['issues/17/labels', 'issues/42/labels']:
        assert '--paginate' in args
        print('\n'.join(assigned[path.split('/')[1]]))
    elif path == 'issues':
        print(f'{ISSUE}\t17\tissue\topen\tFixture issue\t0')
        print(f'{PR}\t42\tPR\topen\tFixture PR\t0')
    elif path == 'issues/17':
        print('Fixture issue about the parser')
    elif path == 'pulls/42':
        print('Fixture parser diff' if '-H' in args else 'Fixture PR about the parser')
    elif path.endswith('/comments'):
        print(json.dumps(dict(author='alice', created_at='2026-01-01T00:00:00Z', body='Fixture discussion')))
    else:
        assert path == 'security-advisories', args


def agent_fixture():
    prompt = sys.stdin.read()
    assert 'Available repository labels:' in prompt
    assert 'Existing parser issues' in prompt and 'Fixture discussion' in prompt
    assert 'Currently assigned labels:' in prompt and 'needs-info' in prompt
    if os.environ.get('CLASSIFY_INVALID'):
        print(json.dumps({'summary': 'Unknown label', 'labels': ['unknown']}))
    elif f'at {PR}' in prompt:
        assert 'Fixture parser diff' in prompt
        print(json.dumps({'summary': 'Reuse the parser classification.', 'labels': ['BUG', 'area/parser']}))
    else:
        assert ISSUE in prompt and 'Fixture issue about the parser' in prompt
        print(json.dumps({'summary': 'A parser issue merits a reusable fixture label.', 'labels': ['BUG', 'needs-info'],
                          'new_labels': [{'name': 'area/fixtures', 'description': 'Parser fixture coverage', 'color': 'c5def5'}]}))


def check(binary, root):
    script = shlex.join([sys.executable, str(Path(__file__).resolve())])
    (root / 'gh').write_text(f'#!/bin/sh\nexec {script} forge "$@"\n')
    (root / 'gh').chmod(0o700)
    (root / 'catalog.json').write_text(json.dumps({'bug': 'Existing parser issues', 'needs-info': '', 'area/parser': 'Parser changes'}))
    (root / 'assigned.json').write_text(json.dumps({'17': ['needs-info'], '42': ['needs-info']}))
    env = {k: v for k, v in os.environ.items() if not k.startswith(('GSADV_', 'GHADV_'))}
    env.update(PATH=str(root) + os.pathsep + env['PATH'], CLASSIFY_FIXTURE=str(root), GSADV_AI=script + ' agent',
               TMPDIR=str(root), XDG_CACHE_HOME=str(root / 'cache'), XDG_STATE_HOME=str(root / 'state'))

    def run(*args, answer='', expected=0, **extra):
        result = subprocess.run([binary, *args], cwd=root, env=env | extra, input=answer,
                                text=True, capture_output=True, timeout=15)
        assert result.returncode == expected, (args, result.stdout, result.stderr)
        return result.stdout + result.stderr if expected else result.stdout

    assert 'Create and add: area/fixtures' in run('classify', ISSUE, answer='n\n')
    assert 'Unknown repository label' in run('classify', ISSUE, expected=1, CLASSIFY_INVALID='1')
    assert not (root / 'writes').exists()

    with Terminal(binary, root, 'tui', env, size=(140, 30), controlling=True) as ui:
        ui.expect('Reports')
        ui.send('H\t')
        ui.expect('Fixture issue')
        ui.send('a')
        ui.expect('T classify with AI and apply labels')
        ui.send('T')
        ui.expect('AI run [Classify with AI using GitHub labels]')
        ui.send('\n')
        ui.expect('Apply these label changes to ' + ISSUE)
        ui.send('y\n')
        ui.expect('Applied labels: bug, area/fixtures')
        ui.expect('classify done.')
        ui.send('\n')
        ui.expect('[issues 1 (open)]')
        ui.send('q')
        ui.finish()

    writes = [json.loads(line) for line in (root / 'writes').read_text().splitlines()]
    assert [path for path, _ in writes] == ['labels', 'issues/17/labels'], writes
    assert json.loads((root / 'assigned.json').read_text())['17'] == ['needs-info', 'bug', 'area/fixtures']

    job = json.loads(run('classify', PR, '--detach', '--json'))
    assert 'Label proposal ready' in run('agent-log', job['id'], '--follow')
    assert len((root / 'writes').read_text().splitlines()) == 2
    assert 'Applied labels: bug, area/parser' in run('resume', job['recovery'], answer='y\n')
    assert 'already has the proposed labels' in run('resume', job['recovery'])
    assert json.loads((root / 'assigned.json').read_text())['42'] == ['needs-info', 'bug', 'area/parser']
    assert len((root / 'writes').read_text().splitlines()) == 3


if __name__ == '__main__':
    if sys.argv[1] == 'forge':
        github_fixture()
    elif sys.argv[1] == 'agent':
        agent_fixture()
    else:
        with tempfile.TemporaryDirectory(prefix='gsadv-classify-test-') as tmp:
            check(str(Path(sys.argv[1]).resolve()), Path(tmp))
        print('GitHub label classification checks passed')
