#!/usr/bin/env python3
"""Check Ctrl+Z terminal restoration and resume with a stub GitHub CLI."""

import json
import os
from pathlib import Path
import signal
import sys
import tempfile
import termios
import time

from credits import INITIAL, STUB, Terminal


def suspend(ui):
    ui.send('\x1a')
    deadline = time.monotonic() + 5
    while True:
        pid, status = os.waitpid(ui.process.pid, os.WUNTRACED | os.WNOHANG)
        if pid:
            assert os.WIFSTOPPED(status) and os.WSTOPSIG(status) == signal.SIGSTOP, status
            break
        assert time.monotonic() < deadline, 'process did not stop'
        time.sleep(0.02)
    actual = termios.tcgetattr(ui.slave)
    expected = ui.attributes.copy()
    actual[3] &= ~getattr(termios, 'PENDIN', 0)
    expected[3] &= ~getattr(termios, 'PENDIN', 0)
    assert actual == expected, (actual, expected)
    os.kill(ui.process.pid, signal.SIGCONT)
    deadline = time.monotonic() + 5
    while termios.tcgetattr(ui.slave)[3] & termios.ICANON:
        assert time.monotonic() < deadline, 'terminal did not resume raw mode'
        time.sleep(0.02)


def main(binary):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / 'gh').write_text(STUB)
        (root / 'gh').chmod(0o700)
        (root / 'credits.json').write_text(json.dumps(INITIAL))
        with Terminal(binary, root) as ui:
            ui.expect('1 entries | saved')
            suspend(ui)
            ui.send('a')
            ui.expect('Username:')
            suspend(ui)
            ui.send('bob\n1')
            ui.expect('2 entries | unsaved changes')
            ui.send('q')
            ui.expect('Unsaved credits')
            ui.send('d')
            ui.finish()


if __name__ == '__main__':
    main(sys.argv[1])
