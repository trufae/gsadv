#!/usr/bin/env python3
"""Verify TUI PR caching and review badges with a stub GitHub API."""

import json
import os
from pathlib import Path
import shlex
import sys
import tempfile

from credits import Terminal


PR = 'https://github.com/owner/repo/pull/42'
OTHER = 'https://github.com/owner/repo/pull/43'


def forge():
    root = Path(os.environ['TEST_ROOT'])
    generation = int((root / 'generation').read_text())
    updated = f'2026-01-0{generation + 1}T00:00:00Z'
    args = sys.argv[2:]
    if 'graphql' in args:
        query = next(arg for arg in args if arg.startswith('query='))
        assert 'p42: pullRequest(number: 42)' in query, query
        reviewer = {'login': 'maintainer', 'kind': 'User'}
        comments = [{
            'author': reviewer, 'authorAssociation': 'MEMBER', 'isMinimized': False,
            'body': 'Looks good. Can you add a test?', 'createdAt': '2026-01-02T00:00:00Z',
        }]
        if generation > 1:
            comments.append({'author': {'login': 'alice', 'kind': 'User'},
                             'body': 'Added the test.', 'createdAt': updated})
        details = {'number': 42, 'state': 'OPEN', 'headRefOid': 'head',
                   'author': {'login': 'alice'}, 'commits': {
                       'nodes': [{'commit': {'committedDate': '2026-01-01T00:00:00Z'}}]},
                   'comments': {'nodes': comments}, 'reviews': {'nodes': []},
                   'reviewThreads': {'nodes': []}}
        repository = {'p42': details}
        if 'p43:' in query:
            repository['p43'] = {'number': 43, 'state': 'OPEN', 'isDraft': True}
        record(root, 'reviews')
        print(json.dumps({'data': {'repository': repository}}))
        return
    endpoint = next(arg for arg in args if arg.startswith('repos/'))
    if '/issues?' in endpoint:
        print(f'{PR}\t42\tPR\topen\tImprove parser\t{generation}\t{updated}\talice')
        print(f'{OTHER}\t43\tPR\topen\tDraft parser\t0\t2026-01-01T00:00:00Z\tbob')
    elif endpoint == 'repos/owner/repo/pulls/42':
        if 'Accept: application/vnd.github.diff' in args:
            record(root, 'diff')
            print(f'diff --git a/parser b/parser\n@@ -1 +1 @@\n-old\n+patch-generation-{generation}')
        else:
            record(root, 'conversation')
            if (root / 'offline').exists():
                sys.exit('fixture offline')
            print(f'# Conversation generation {generation}')
    elif '/issues/42/comments?' in endpoint:
        print('Fixture discussion')
    else:
        assert endpoint.endswith('/security-advisories'), args


def record(root, name):
    with (root / 'reads').open('a') as log:
        print(name, file=log)


def counts(root):
    calls = (root / 'reads').read_text().splitlines()
    return tuple(calls.count(name) for name in ['conversation', 'diff', 'reviews'])


def open_pr(ui):
    ui.expect('Reports')
    ui.send('H\t\t')
    ui.expect('[PRs 2 (open)]')


def checks(binary, root):
    gh = root / 'gh'
    gh.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} '
                  f'{shlex.quote(__file__)} --forge "$@"\n')
    gh.chmod(0o700)
    generation = root / 'generation'
    generation.write_text('1')
    env = {'GSADV_ICONS': 'text', 'PAGER': '', 'XDG_STATE_HOME': str(root / 'state')}
    with Terminal(binary, root, 'tui', env, size=(140, 30)) as ui:
        open_pr(ui)
        ui.expect('[reply] Improve parser')
        ui.expect('[draft] Draft parser')
        ui.send('\n')
        ui.expect('Conversation generation 1')
        ui.send('v')
        ui.expect('patch-generation-1')
        ui.send('q')
        ui.expect('Conversation generation 1')
        ui.send('qq')
        ui.finish()
    assert counts(root) == (1, 1, 1), counts(root)

    with Terminal(binary, root, 'tui', env, size=(140, 30)) as ui:
        open_pr(ui)
        ui.expect('[reply] Improve parser')
        ui.send('\n')
        ui.expect('Conversation generation 1')
        ui.send('v')
        ui.expect('patch-generation-1')
        ui.send('q')
        ui.expect('Conversation generation 1')
        assert counts(root) == (1, 1, 1), counts(root)

        generation.write_text('2')
        ui.send('\x12')
        ui.expect('Conversation generation 2')
        ui.expect('[recheck] Improve parser')
        ui.send('v')
        ui.expect('patch-generation-2')
        ui.send('q')
        ui.expect('Conversation generation 2')
        assert counts(root) == (2, 2, 2), counts(root)

        (root / 'offline').touch()
        generation.write_text('3')
        ui.send('\x12')
        ui.expect('Preview refresh failed')
        saved = root / 'cached-conversation.md'
        ui.send(f':w {saved}\n')
        ui.expect('Saved ')
        assert 'Conversation generation 2' in saved.read_text()
        ui.send('qq')
        ui.finish()


if __name__ == '__main__':
    if sys.argv[1] == '--forge':
        forge()
    else:
        binary = str(Path(sys.argv[1]).resolve())
        with tempfile.TemporaryDirectory(prefix='gsadv-pr-views-') as tmp:
            checks(binary, Path(tmp))
        print('PR view checks passed')
