# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
import multiprocessing as mp
import os
import tempfile
import unittest
from unittest.mock import patch
from gpu_lock import _lock_in_directory, gpu_write_lock

UUID = 'GPU-f08d704b-90a2-cd44-2f11-9f0e80dfc6f0'
OTHER = 'GPU-f08d704b-90a2-cd44-2f11-9f0e80dfc6f1'


def contender(path, uuid, result):
    fd = os.open(path, os.O_DIRECTORY)
    try:
        with _lock_in_directory(fd, uuid, 0.2):
            result.put('acquired')
    except TimeoutError:
        result.put('timeout')
    finally:
        os.close(fd)


class TestGPULock(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = tmp.name
        self.fd = os.open(self.path, os.O_DIRECTORY)
        self.addCleanup(os.close, self.fd)

    def compete(self, uuid):
        ctx = mp.get_context('spawn')
        result = ctx.Queue()
        process = ctx.Process(target=contender, args=(self.path, uuid, result))
        process.start()
        try:
            value = result.get(timeout=5)
            process.join(5)
            self.assertEqual(process.exitcode, 0)
            return value
        finally:
            if process.is_alive():
                process.terminate()
                process.join()
            result.close()
            result.join_thread()

    def test_contention_and_release(self):
        with _lock_in_directory(self.fd, UUID, 1):
            self.assertEqual(self.compete(UUID), 'timeout')
            self.assertEqual(self.compete(OTHER), 'acquired')
        self.assertEqual(self.compete(UUID), 'acquired')

    def test_exception_release(self):
        with self.assertRaises(RuntimeError):
            with _lock_in_directory(self.fd, UUID, 1):
                raise RuntimeError('simulated failure')
        self.assertEqual(self.compete(UUID), 'acquired')

    def test_symlink(self):
        os.symlink('/dev/null', UUID.lower() + '.lock', dir_fd=self.fd)
        with self.assertRaises(OSError):
            with _lock_in_directory(self.fd, UUID, 0):
                self.fail('Unsafe lock acquired')

    def test_invalid_uuid(self):
        with self.assertRaises(ValueError):
            with _lock_in_directory(self.fd, '../bad', 0):
                self.fail('Unsafe lock acquired')

    def test_nonroot(self):
        with patch('gpu_lock.os.geteuid', return_value=1000), self.assertRaises(PermissionError):
            with gpu_write_lock(UUID):
                self.fail('Unprivileged write lock acquired')
