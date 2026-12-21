#!/usr/bin/env python3
"""Verify TUI PR tabs, comments, caching, and review badges with a stub GitHub API."""

import hashlib
import json
import os
from pathlib import Path
import shlex
import sys
import tempfile

from credits import ANSI, Terminal


PR = 'https://github.com/owner/repo/pull/42'
OTHER = 'https://github.com/owner/repo/pull/43'
ISSUE = 'https://github.com/owner/repo/issues/44'
REPO = 'https://github.com/owner/repo'
COMMENT = 'Thanks for the update.'
INLINE_URL = PR + '#discussion_r4822956546'


def comment_path(number):
    return f'repos/owner/repo/issues/{number}/comments'


def posted(root, number):
    calls = root / 'reads'
    return calls.exists() and comment_path(number) in calls.read_text().splitlines()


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
        comments = generation + posted(root, 42)
        if not (root / 'closed').exists():
            print(f'{PR}\t42\tPR\topen\tImprove parser\t{comments}\t{updated}\talice')
        print(f'{OTHER}\t43\tPR\topen\tDraft parser\t0\t2026-01-01T00:00:00Z\tbob')
        print(f'{ISSUE}\t44\tissue\topen\tParser follow-up\t0\t{updated}\talice')
    elif endpoint == 'repos/owner/repo/issues/42':
        assert '--method' not in args and '.pull_request.html_url' in args[-1]
        print(PR)
    elif endpoint == 'repos/owner/repo/pulls/42':
        if 'PATCH' in args:
            assert json.loads(Path(args[args.index('--input') + 1]).read_text()) == {'state': 'closed'}
            (root / 'closed').touch()
            print('42')
        elif 'Accept: application/vnd.github.diff' in args:
            record(root, 'diff')
            if (root / 'fail-diff').exists():
                sys.exit('fixture diff unavailable')
            print(f'diff --git a/parser b/parser\n@@ -1 +1 @@\n-old\n+patch-generation-{generation}')
        else:
            if '--jq' not in args:
                print(json.dumps({'head': {'sha': 'abc123', 'ref': 'fix'}, 'base': {'sha': 'def456', 'ref': 'main'}}))
                return
            record(root, 'description')
            if (root / 'offline').exists():
                sys.exit('fixture offline')
            print(f'# Description generation {generation}\n\n**Rendering** a [guide](https://example.test/guide).')
    elif endpoint == 'repos/owner/repo/pulls/42/merge':
        assert args[args.index('--method') + 1] == 'PUT', args
        record(root, 'merge ' + Path(args[args.index('--input') + 1]).read_text())
        if (root / 'stale').exists():
            sys.exit('Head branch was modified')
        (root / 'closed').touch()
        print('true')
    elif '--method' in args and args[args.index('--method') + 1] == 'POST':
        assert endpoint in (comment_path(42), comment_path(44))
        payload = json.loads(Path(args[args.index('--input') + 1]).read_text())
        assert payload == {'body': COMMENT}, payload
        record(root, endpoint)
        print((PR if '/42/' in endpoint else ISSUE) + '#issuecomment-99')
    elif endpoint == 'repos/owner/repo/issues/44':
        print('# Parser follow-up description\n\n**Issue details** and a [guide](https://example.test/guide).')
    elif endpoint == 'repos/owner/repo/pulls/42/comments?per_page=100':
        assert '--paginate' in args and '| @json' in args[-1]
        record(root, 'inline')
        print(json.dumps(dict(author='maintainer', html_url=INLINE_URL, path='libr/arch/p/s390/plugin.c',
                              line=301, original_line=301, created_at='2026-01-02T12:00:00Z',
                              body='**Inline review evidence**\n\nA second paragraph.')))
    elif endpoint == comment_path(42) + '?per_page=100':
        assert '--paginate' in args and '| @json' in args[-1]
        record(root, 'comments')
        body = f'Fixture discussion generation {generation}\n\n*Reply* with a [reference](https://example.test/reference).'
        print(json.dumps(dict(author='alice', html_url=PR + '#issuecomment-1', body=body,
                              created_at=updated, path=None, line=None, original_line=None)))
        if posted(root, 42):
            print(json.dumps(dict(author='alice', html_url=PR + '#issuecomment-99', body=COMMENT,
                                  created_at='2026-01-05T00:00:00Z')))
    elif endpoint == comment_path(44) + '?per_page=100':
        assert '--paginate' in args and '| @json' in args[-1]
        print(json.dumps(dict(author='alice', html_url=ISSUE + '#issuecomment-1',
                              created_at='2026-01-02T09:08:07Z',
                              body='**Issue discussion** with a [reference](https://example.test/reference).')))
        if posted(root, 44):
            print(json.dumps(dict(author='alice', html_url=ISSUE + '#issuecomment-99',
                                  created_at='2026-01-05T00:00:00Z', body=COMMENT)))
    else:
        assert endpoint.endswith('/security-advisories'), args


def record(root, name):
    with (root / 'reads').open('a') as log:
        print(name, file=log)


def counts(root):
    calls = (root / 'reads').read_text().splitlines()
    return tuple(calls.count(name) for name in ['description', 'comments', 'inline', 'diff', 'reviews'])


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
    legacy_cache = root / 'cache' / 'gsadv' / 'pr-documents-v2'
    legacy_cache.mkdir(parents=True)
    legacy_key = hashlib.sha256(json.dumps([PR, 'comments'], separators=(',', ':')).encode()).hexdigest()
    (legacy_cache / f'{legacy_key}.json').write_text(json.dumps({
        'version': '2026-01-02T00:00:00Z:1:open', 'text': 'Old undated discussion',
        'updated_at': '2026-01-02T00:00:00Z',
    }))
    env = {'GSADV_ICONS': 'text', 'PAGER': '', 'NO_COLOR': '', 'VCOLORS': '',
           'XDG_STATE_HOME': str(root / 'state')}
    with Terminal(binary, root, 'tui', env, size=(140, 30), repo=REPO) as ui:
        open_pr(ui)
        ui.expect('[reply]')
        ui.expect('[draft]')
        ui.send('\n')
        description = ui.expect('Rendering a guide (https://example.test/guide).')
        assert '[Description]  Comments  Diff  Agent' in description and 'Fixture discussion' not in description
        ui.send('\t')
        comments = ui.expect('A second paragraph.')
        assert 'Description  [Comments]  Diff' in comments and 'Description generation' not in comments
        assert 'libr/arch/p/s390/plugin.c:301' in comments and 'Old undated discussion' not in comments
        assert comments.index('2026-01-02 00:00:00 @alice') < comments.index('2026-01-02 12:00:00 @maintainer')
        assert comments.index('Reply with a reference (https://example.test/reference).') < comments.index(INLINE_URL)
        assert '\x1b[0;1mInline review evidence\x1b[0m' in ui.buffer
        ui.send('\t')
        assert 'Description  Comments  [Diff]' in ui.expect('patch-generation-1')
        ui.send('\t')
        assert 'Description  Comments  Diff  [Agent]' in ui.expect('No saved agent document for this PR/MR.')
        ui.send('\t')
        ui.expect('Description generation 1')
        ui.send('\x1b[Z')
        ui.expect('No saved agent document for this PR/MR.')
        ui.send('\x1b[Z')
        ui.expect('patch-generation-1')
        ui.send('v')
        ui.expect('patch-generation-1')
        ui.send('q')
        ui.expect('patch-generation-1')
        ui.send('qq')
        ui.finish()
    assert counts(root) == (1, 1, 1, 1, 1), counts(root)

    with Terminal(binary, root, 'tui', env | {'NO_COLOR': '1'}, size=(140, 30), repo=REPO) as ui:
        open_pr(ui)
        ui.expect('[reply]')
        ui.send('\n')
        ui.expect('Rendering a guide (https://example.test/guide).')
        ui.send('\t')
        ui.expect('Inline review evidence')
        ui.send('v')
        ui.expect('patch-generation-1')
        ui.send('q')
        ui.expect('Fixture discussion generation 1')
        assert counts(root) == (1, 1, 1, 1, 1), counts(root)

        generation.write_text('2')
        ui.send('\x12')
        comments = ui.expect('Fixture discussion generation 2')
        assert comments.index(INLINE_URL) < comments.index('Fixture discussion generation 2')
        ui.expect('[recheck]')
        ui.send('v')
        ui.expect('patch-generation-2')
        ui.send('q')
        ui.expect('Fixture discussion generation 2')
        ui.send('\x1b[Z')
        ui.expect('Description generation 2')
        assert counts(root) == (2, 2, 2, 2, 2), counts(root)

        (root / 'offline').touch()
        generation.write_text('3')
        ui.send('\x12')
        ui.expect('Preview refresh failed')
        saved = root / 'cached-description.md'
        ui.send(f':w {saved}\n')
        ui.expect('Saved ')
        assert '# Description generation 2\n\n**Rendering** a [guide]' in saved.read_text()
        ui.send('qq')
        ui.finish()

    (root / 'offline').unlink()
    with Terminal(binary, root, 'tui', env | {'LESS': '-F'}, size=(140, 30), controlling=True, repo=REPO) as ui:
        open_pr(ui)
        ui.send('R')
        ui.expect('v  View diff')
        ui.send('ce')
        ui.expect('Extra context:')
        ui.send('Check parser compatibility\n')
        ui.expect('Check parser compatibility')
        (root / 'fail-diff').touch()
        ui.send('v')
        ui.expect('fixture diff unavailable')
        ui.send('q')
        ui.expect('v  View diff')
        (root / 'fail-diff').unlink()
        previous = counts(root)[3]
        for _ in range(2):
            ui.send('v')
            ui.expect('patch-generation-3')
            ui.send('q')
            screen = ui.expect('v  View diff')
            assert 'Check parser compatibility' in screen and 'New worktree' in screen
        assert counts(root)[3] == previous + 1
        assert not list(root.glob('gsadv-view-*'))
        ui.send('e')
        ui.expect('Extra context: Check parser compatibility')
        ui.send(' and tests\n')
        ui.expect('Check parser compatibility and tests')
        ui.send('q')
        ui.expect('[PRs 2 (open)]')
        ui.send('q')
        ui.finish()

    editor = f"printf '%s\\n' {shlex.quote(COMMENT)} >"
    with Terminal(binary, root, 'tui', env | {'EDITOR': editor}, size=(140, 42), repo=REPO) as ui:
        open_pr(ui)
        ui.send('\n\t')
        ui.expect('Fixture discussion generation 3')
        ui.send('D')
        ui.expect(f'Post this comment to {PR}?')
        ui.send('y\n')
        ui.expect(f'Comment posted: {PR}#issuecomment-99')
        ui.expect('Press Enter to return')
        ui.send('\n')
        ui.expect('Description  [Comments]  Diff')
        ui.expect(COMMENT)
        ui.send('q')
        ui.expect('[PRs 2 (open)]')
        ui.send('\x1b[Z')
        ui.expect('[issues 1 (open)]')
        ui.send('\n')
        ui.expect('Issue details and a guide (https://example.test/guide).')
        preview = ui.expect('Issue discussion with a reference (https://example.test/reference).')
        assert '2026-01-02 09:08:07 @alice' in preview, preview
        ui.send('v')
        ui.expect('Issue discussion with a reference (https://example.test/reference).')
        ui.send('q')
        ui.expect('Issue details and a guide (https://example.test/guide).')
        ui.send('D')
        ui.expect(f'Post this comment to {ISSUE}?')
        ui.send('y\n')
        ui.expect(f'Comment posted: {ISSUE}#issuecomment-99')
        ui.expect('Press Enter to return')
        ui.send('\n')
        ui.expect(COMMENT)
        ui.send('qq')
        ui.finish()
    with Terminal(binary, root, 'tui', env, size=(140, 30), repo=REPO) as ui:
        open_pr(ui)
        ui.send('\n')
        ui.expect('Description generation 3')
        ui.send('a')
        ui.expect('X close PR with optional comment')
        ui.send('X')
        ui.expect('Comment (optional)')
        ui.send('Never posted\n')
        ui.expect(f'Post this comment and close {PR}?')
        ui.send('n')
        ui.expect('Description generation 3')
        ui.send('X\n')
        ui.expect(f'Close {PR} without a comment?')
        ui.send('y')
        ui.expect(f'Closed {PR}')
        ui.expect('[PRs 1 (open)]')
        ui.send('q')
        ui.finish()
    assert (root / 'closed').exists()
    for key, method, title in [('S', 'squash', 'Squash'), ('B', 'rebase', 'Rebase')]:
        (root / 'closed').unlink()
        (root / 'stale').touch()
        with Terminal(binary, root, 'tui', env, size=(140, 30), repo=REPO) as ui:
            open_pr(ui)
            ui.send('a')
            ui.expect(f'{key} {title.lower()} and merge on GitHub')
            ui.send(key)
            ui.expect(f'{title} and merge {PR} into main?')
            ui.expect('Head: abc123')
            ui.send('n')
            ui.expect('Improve parser')
            assert f'"{method}"' not in (root / 'reads').read_text()
            ui.send(key)
            ui.expect(f'{title} and merge {PR} into main?')
            ui.send('y')
            ui.expect('Head branch was modified')
            (root / 'stale').unlink()
            ui.send(key)
            ui.expect(f'{title} and merge {PR} into main?')
            ui.send('y')
            ui.expect(f'Merged {PR} ({method})')
            ui.expect('[PRs 1 (open)]')
            ui.send('q')
            ui.finish()
        merges = [json.loads(line[6:]) for line in (root / 'reads').read_text().splitlines()
                  if line.startswith('merge ')]
        assert merges[-2:] == [{'merge_method': method, 'sha': 'abc123'}] * 2, merges
    calls = (root / 'reads').read_text().splitlines()
    for number in [42, 44]:
        assert calls.count(comment_path(number)) == 1, calls

    with Terminal(binary, root, 'issue', env, repo=REPO, arguments=('44',)) as ui:
        ui.finish()
        output = ANSI.sub('', ui.buffer)
        assert 'Issue details and a guide (https://example.test/guide).' in output
        assert 'Issue discussion with a reference (https://example.test/reference).' in output
    with Terminal(binary, root, 'issue', env, repo=REPO, arguments=('44', '--batch')) as ui:
        ui.finish()
        assert '**Issue details** and a [guide](https://example.test/guide).' in ui.buffer
        assert '### 2026-01-02 09:08:07 @alice' in ui.buffer


if __name__ == '__main__':
    if sys.argv[1] == '--forge':
        forge()
    else:
        binary = str(Path(sys.argv[1]).resolve())
        with tempfile.TemporaryDirectory(prefix='gsadv-pr-views-') as tmp:
            checks(binary, Path(tmp))
        print('PR view checks passed')
