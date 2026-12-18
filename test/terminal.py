#!/usr/bin/env python3
"""Check bounded TUI output, resizes, scrolling and redraws using a PTY and stub gh/git.

Usage: python3 test/terminal.py /path/to/gsadv
"""

import fcntl
from pathlib import Path
import re
import struct
import sys
import tempfile
import termios
import time
import unicodedata

from credits import Terminal


STUB = '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
root = Path(os.environ['TEST_ROOT'])
args = sys.argv[1:]
assert '--method' not in args and '--input' not in args, args
if Path(sys.argv[0]).name == 'git':
    if args[:2] == ['log', '-z']:
        for i in range(30):
            print(f'{i:040x}\\x1f2026-11-09\\x1fFixture Author\\x1f{i:02} Fix 界 é ' + 'long subject ' * 30 + '\\x1f', end='\\0')
    elif args[:2] == ['--no-pager', 'show']:
        print('Fixture commit diff')
    elif args[0] != 'log':
        sys.exit(1)
elif '.credits // []' in args:
    print(json.dumps([dict(login=f'user{i:02}', type='finder') for i in range(30)]))
elif any('/issues?' in a for a in args):
    for i in range(30):
        print(f'https://github.com/owner/repo/issues/{i+1}\\t{i+1}\\tissue\\topen\\t{i:02} Issue 界 ' + 'title ' * 30)
else:
    for i in range(30):
        refs = '0' * 40 if i == 0 else ''
        print(f'GHSA-test-{i:02}\\tdraft\\t-\\thigh\\t{i:02} Vulnerability 界 é ' + 'summary ' * 30 + f'\\t{refs}\\t')
with (root / 'calls').open('a') as f:
    f.write('done\\n')
'''

CSI = re.compile(r'\x1b\[([0-?]*)([ -/]*)([@-~])')


class Screen:
    """Track the subset of terminal output used by gsadv and reject implicit scrolling."""
    def __init__(self, size):
        self.resize(size)
        self.alt = False

    def resize(self, size):
        self.width, self.height = size
        self.rows = [''] * self.height
        self.x = self.y = 0

    def feed(self, data):
        i = 0
        while i < len(data):
            if data[i] == '\x1b':
                match = CSI.match(data, i)
                assert match, repr(data[i:])
                params, _, command = match.groups()
                i = match.end()
                if command == 'H':
                    row, column = map(int, params.split(';'))
                    assert 1 <= row <= self.height and 1 <= column <= self.width, (self.width, self.height, match[0])
                    self.x, self.y = column - 1, row - 1
                    if column == 1:
                        self.rows[self.y] = ''
                elif command in ('h', 'l'):
                    assert params in ('?7', '?25', '?1000', '?1006', '?1049'), match[0]
                    if params == '?1049':
                        self.alt = command == 'h'
                else:
                    assert command in ('m', 'K'), ('unexpected clear or movement', match[0])
                continue
            char = data[i]
            assert char >= ' ' and char != '\x7f', ('scrolling/control character', repr(data))
            cells = 0 if unicodedata.combining(char) else (2 if unicodedata.east_asian_width(char) in ('W', 'F') else 1)
            self.x += cells
            assert self.x <= max(1, self.width - 1), (self.width, self.height, repr(data))
            self.rows[self.y] += char
            i += 1


def frame(ui, screen):
    deadline = time.monotonic() + 5
    while not ui.buffer:
        assert time.monotonic() < deadline, 'no frame after resize or input'
        assert ui.process.poll() is None
        ui.read()
    while ui.read(0.25):
        pass
    data = ui.buffer
    screen.feed(data)
    ui.buffer = ''
    return data


def resize(ui, screen, size):
    screen.resize(size)
    fcntl.ioctl(ui.slave, termios.TIOCSWINSZ, struct.pack('HHHH', size[1], size[0], 0, 0))
    frame(ui, screen)


def checks(binary, root):
    for name in ('gh', 'git'):
        (root / name).write_text(STUB)
        (root / name).chmod(0o700)
    sizes = [(1, 1), (2, 2), (5, 1), (10, 3), (19, 5), (20, 6), (39, 8),
             (40, 5), (60, 4), (79, 10), (80, 6), (120, 24)]
    with Terminal(binary, root, 'tui', size=(1, 1),
                  extra_env={'XDG_STATE_HOME': str(root / 'state')}) as ui:
        screen = Screen((1, 1))
        ui.expect('0')
        frame(ui, screen)
        assert screen.alt and screen.rows == ['0']
        ui.send('JJ')
        frame(ui, screen)
        assert screen.rows == ['2']
        for size in sizes[1:]:
            resize(ui, screen, size)
        assert any('20 Vulnerability' in row for row in screen.rows)

        # RePág/AvPág match K/J: ten rows, regardless of the visible page size.
        for key, selected in [('\x1b[5~', 10), ('\x1b[5~', 0),
                              ('\x1b[6~', 10), ('\x1b[6~', 20)]:
            ui.send(key)
            ui.expect(f'GHSA-test-{selected:02} | draft')
            frame(ui, screen)

        # A reload of unchanged data does not clear or repaint the screen.
        calls = len((root / 'calls').read_text().splitlines())
        ui.send('\x12')
        deadline = time.monotonic() + 5
        while len((root / 'calls').read_text().splitlines()) < calls + 3:
            assert time.monotonic() < deadline
            ui.read(0.1)
        ui.read(0.3)
        assert ui.buffer == '', repr(ui.buffer)

        for shortcut, selected in [('G', 29), ('g', 0)]:
            ui.send(shortcut)
            ui.expect(f'GHSA-test-{selected:02} | draft')
            frame(ui, screen)
            assert any(f'{selected:02} Vulnerability' in row for row in screen.rows), screen.rows

        # Scrolling beyond either end stops at the first/last entry.
        ui.send('JJJJ')
        ui.expect('GHSA-test-29 | draft')
        frame(ui, screen)
        assert any('29 Vulnerability' in row for row in screen.rows)
        ui.send('j')
        assert not ui.read(0.3)
        ui.send('KKKK')
        ui.expect('GHSA-test-00 | draft')
        frame(ui, screen)
        assert any('00 Vulnerability' in row for row in screen.rows), screen.rows
        ui.send('k')
        assert not ui.read(0.3)

        # Stray horizontal arrows between wheel events leave the active tab alone.
        for key, selected in [('\x1b[C\x1b[<65;1;1M', 1), ('\x1b[D\x1b[<64;1;1M', 0)]:
            ui.send(key)
            ui.expect(f'GHSA-test-{selected:02} | draft')
            frame(ui, screen)
            assert any(f'{selected:02} Vulnerability' in row for row in screen.rows), screen.rows

        ui.send('m')
        marks = ui.expect('f ✓ fixed')
        assert '* important' in marks and 'i ! invalid' in marks and '- ignore' in marks
        ui.send('i')
        ui.expect('Reason:')
        ui.send('\x1b')
        ui.expect('a actions')
        ui.send('m')
        ui.expect('f ✓ fixed')
        ui.send('f')
        ui.expect('Note (optional):')
        ui.send('Patch merged\n')
        ui.expect('Marked GHSA-test-00 fixed: Patch merged')
        frame(ui, screen)
        assert any(row.startswith('✓ ') and 'GHSA-test-00' in row for row in screen.rows), screen.rows
        assert screen.rows[-1].startswith('a actions')
        ui.send('m')
        ui.expect('Current: fixed')
        ui.send('u')
        ui.expect('Removed the mark from GHSA-test-00')
        frame(ui, screen)
        assert any(row.startswith('  ') and 'GHSA-test-00' in row for row in screen.rows), screen.rows

        # Every tab remains bounded through narrow and short resizes.
        for _ in range(8):
            ui.send('\t')
            frame(ui, screen)
            for size in ((7, 2), (30, 4), (120, 24)):
                resize(ui, screen, size)
            assert screen.rows[-1].startswith('a actions Tab tabs / filter'), screen.rows
            assert all('p publish' not in row and 'n draft or import' not in row for row in screen.rows), screen.rows
            ui.send('a')
            ui.expect(', settings')
            frame(ui, screen)
            ui.send('\x1b')
            frame(ui, screen)

        # A linked draft can be published from Actions in both the list and split preview.
        ui.send('H')
        ui.expect('[commits 30]')
        frame(ui, screen)
        assert '= state' not in screen.rows[-1], screen.rows
        ui.send('a')
        ui.expect('p publish')
        frame(ui, screen)
        ui.send('p')
        ui.expect('PUBLISH GHSA-test-00?')
        frame(ui, screen)
        ui.send('\x1b')
        frame(ui, screen)
        ui.send('\r')
        ui.expect('Fixture commit diff')
        frame(ui, screen)
        assert 'a actions' in screen.rows[-1], screen.rows
        ui.send('?')
        ui.expect('a then p publish (GHSA-test-00)')
        frame(ui, screen)
        ui.send('q')
        frame(ui, screen)
        ui.send('a')
        ui.expect('x close (GHSA-test-00)')
        frame(ui, screen)
        ui.send('p')
        ui.expect('PUBLISH GHSA-test-00?')
        frame(ui, screen)
        ui.send('\x1b')
        frame(ui, screen)
        ui.send('q')
        frame(ui, screen)
        ui.send('H\t\t\t')
        ui.expect('[advisories 30 (all)]')
        frame(ui, screen)

        # Dialogs, confirmation cancellation, help and the filter form also resize.
        for key in ('a', 'p', '?', 's', '/'):
            ui.send(key)
            if key == 's':
                ui.expect('j/k: scroll; choose key; Enter/Esc: cancel')
            frame(ui, screen)
            for size in ((1, 1), (15, 3), (120, 24)):
                resize(ui, screen, size)
                if size == (1, 1) and key != '/':
                    ui.send('J')
                    # Adjacent wrapped lines can paint the same single cell.
                    while ui.read(0.25):
                        pass
                    screen.feed(ui.buffer)
                    ui.buffer = ''
            ui.send('\x1b')
            frame(ui, screen)

        ui.send('/')
        frame(ui, screen)
        ui.send('nomatch\n')
        frame(ui, screen)
        assert any('No matches.' in row for row in screen.rows)
        for size in ((1, 1), (10, 2), (120, 24)):
            resize(ui, screen, size)
        ui.send('q')
        ui.finish()
        screen.feed(ui.buffer)
        assert not screen.alt

    # The standalone credits UI and both nested forms obey the same bounds.
    with Terminal(binary, root, size=(1, 1)) as ui:
        screen = Screen((1, 1))
        frame(ui, screen)
        for size in sizes[1:]:
            resize(ui, screen, size)
        for key, selected in [('\x1b[6~', 10), ('\x1b[5~', 0)]:
            ui.send(key)
            assert f'\x1b[7m@user{selected:02}' in frame(ui, screen)
        for key in ('?', 'a'):
            ui.send(key)
            frame(ui, screen)
            for size in ((1, 1), (8, 2), (120, 24)):
                resize(ui, screen, size)
            ui.send('\x1b')
            frame(ui, screen)
        ui.send('d')
        frame(ui, screen)
        ui.send('q')
        frame(ui, screen)
        resize(ui, screen, (1, 1))
        ui.send('d')
        ui.finish()
        screen.feed(ui.buffer)
        assert not screen.alt


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='gsadv-terminal-test-') as tmp:
        checks(str(Path(sys.argv[1]).resolve()), Path(tmp))
    print('Terminal size, resize, scrolling and redraw checks passed')
