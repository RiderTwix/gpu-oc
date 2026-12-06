# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
import logging
import multiprocessing
import os
import stat
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from log_config import LockedRotatingFileHandler, secure_open, validate_filename, open_system_log_directory


def record(message):
    return logging.LogRecord('test', logging.INFO, '', 0, message, (), None)


def worker(path, index):
    handler = LockedRotatingFileHandler(path, 1024, 32)
    try:
        for n in range(100):
            handler._write(record(f'Worker {index:02d} Entry {n:03d}'))
    finally:
        handler.close()


@unittest.skipIf(os.geteuid() == 0, 'Run user logging tests without sudo')
class TestLogging(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name)
        self.path = self.base / 'test.log'
        self.handler = LockedRotatingFileHandler(self.path, 128, 3)
        self.addCleanup(self.handler.close)

    def test_append_and_permissions(self):
        self.handler._write(record('one'))
        self.handler._write(record('two'))
        self.assertEqual(self.path.read_text(), 'one\ntwo\n')
        for path in self.base.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)

    def test_rotation(self):
        for n in range(5):
            self.handler._write(record(str(n) * 100))
        for suffix, n in [('', 4), ('.1', 3), ('.2', 2), ('.3', 1)]:
            self.assertEqual(Path(str(self.path) + suffix).read_text(), str(n) * 100 + '\n')

    def test_symlink_backup(self):
        target = self.base / 'protected'
        target.write_text('safe')
        backup = Path(str(self.path) + '.1')
        backup.symlink_to(target)
        self.handler._write(record('a' * 100))
        with self.assertRaises(PermissionError):
            self.handler._write(record('b' * 100))
        self.assertEqual(target.read_text(), 'safe')
        self.assertEqual(self.path.read_text(), 'a' * 100 + '\n')
        self.assertTrue(backup.is_symlink())
        self.assertFalse(Path(str(self.path) + '.2').exists())

    def test_hardlink(self):
        target = self.base / 'protected'
        target.write_text('safe')
        target.chmod(0o600)
        os.link(target, self.path)
        with self.assertRaises(PermissionError):
            secure_open(self.path)
        self.assertEqual(target.read_text(), 'safe')

    def test_unsafe_permissions(self):
        self.path.touch(mode=0o644)
        self.path.chmod(0o644)
        with self.assertRaises(PermissionError):
            secure_open(self.path)

    def test_error_does_not_escape(self):
        with patch.object(self.handler, '_write', side_effect=OSError('disk failure')), patch('sys.stderr') as stderr:
            self.handler.emit(record('test'))
            self.assertTrue(stderr.write.called)

    def test_unprivileged_system_directory(self):
        with self.assertRaises(PermissionError):
            open_system_log_directory()

    def test_multiprocessing(self):
        ctx = multiprocessing.get_context('spawn')
        processes = [ctx.Process(target=worker, args=(self.path, i)) for i in range(8)]
        try:
            for process in processes:
                process.start()
            for process in processes:
                process.join(30)
                self.assertEqual(process.exitcode, 0)
        finally:
            for process in processes:
                if process.is_alive():
                    process.terminate()
                    process.join()
        lines = []
        for path in self.base.iterdir():
            if path.name.endswith('.lock'):
                continue
            lines.extend(path.read_text().splitlines())
            self.assertLessEqual(path.stat().st_size, 1024)
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertCountEqual(lines, [f'Worker {i:02d} Entry {n:03d}' for i in range(8) for n in range(100)])


class TestValidation(unittest.TestCase):
    def test_invalid_names(self):
        for name in ('', '.', '..', '../file', '/file', 'a/b', '\x00', None):
            with self.subTest(name=name), self.assertRaises(ValueError):
                validate_filename(name)

    def test_root_custom_path(self):
        with patch('log_config.os.geteuid', return_value=0):
            with self.assertRaises(PermissionError):
                LockedRotatingFileHandler('/tmp/test.log', 128, 3)


if __name__ == '__main__':
    unittest.main()
