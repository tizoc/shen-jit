"""Run with python3 tests/bench/test_operations.py."""
import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import operations


@unittest.skipIf(sys.platform == 'win32', 'the builds here are shell scripts')
class Rows(unittest.TestCase):
    """Builds that only print rows, compared as real ones are."""

    def compare(self, *builds, rounds=2):
        with tempfile.TemporaryDirectory() as work:
            paths = []
            for i, script in enumerate(builds):
                paths.append(Path(work) / f'build{i}')
                paths[i].write_text('#!/bin/sh\n' + script)
                paths[i].chmod(0o700)
            command = ['operations.py', '--only', 'calls', '--rounds', str(rounds), *map(str, paths)]
            out = io.StringIO()
            with patch.object(sys, 'argv', command), contextlib.redirect_stdout(out):
                return operations.main(), out.getvalue()

    def test_compares(self):
        status, out = self.compare('echo "row|call|10|1"\necho "row|read|4|2"', 'echo "row|call|5|1"\necho "row|read|4|2"')
        self.assertEqual(status, 0)
        self.assertRegex(out, r'call +10\.00 +5\.00 +0\.50\n +read +4\.00 +4\.00 +1\.00')

    def test_other_results(self):
        status, out = self.compare('echo "row|call|10|1"', 'echo "row|call|10|2"')
        self.assertEqual(status, 1)
        self.assertIn('RESULTS DIFFER: 1, 2', out)

    def test_missing_rows(self):
        good = 'echo "row|call|10|1"\necho "row|read|4|2"'
        for bad in ('true', 'echo "row|call|10|1"', good + '\necho "row|more|1|1"'):
            for builds in ((good, bad), (bad, good)):
                with self.assertRaisesRegex(SystemExit, 'calls printed (no|other) rows'):
                    self.compare(*builds, rounds=1)
        with self.assertRaisesRegex(SystemExit, 'build0: calls printed no rows'):
            self.compare('true', 'true')

    def test_missing_in_a_later_round(self):
        once = '[ -e "$0.ran" ] && exit 0\ntouch "$0.ran"\necho "row|call|10|1"'
        self.assertEqual(self.compare(once, rounds=1)[0], 0)
        with self.assertRaisesRegex(SystemExit, 'calls printed no rows'):
            self.compare(once)


if __name__ == '__main__':
    unittest.main()
