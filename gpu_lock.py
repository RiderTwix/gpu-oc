# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
"""Linux advisory locks for privileged GPU writes."""
import fcntl
import os
import re
import stat
import time
from contextlib import contextmanager


@contextmanager
def _lock_in_directory(directory_fd, uuid, timeout):
    """Lock a persistent inode; never unlink a lock file on release."""
    if not re.fullmatch(r'GPU-[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', uuid):
        raise ValueError('Invalid GPU UUID for locking.')
    fd = os.open(uuid.lower() + '.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, 0o600, dir_fd=directory_fd)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_nlink != 1 or stat.S_IMODE(info.st_mode) != 0o600):
            raise PermissionError('Unsafe GPU lock file.')
        deadline = time.monotonic() + timeout
        # Only one captain may control the warp core at a time.
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError(f'GPU {uuid} is busy; lock timeout.')
                time.sleep(min(0.05, remaining))
        yield
    finally:
        os.close(fd)


@contextmanager
def gpu_write_lock(uuid, timeout=10):
    """Acquire a root-owned per-GPU lock before any CLI write operation."""
    if os.geteuid() != 0:
        raise PermissionError('GPU writes require root privileges. Please use sudo.')
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    parent = os.open('/run', flags)
    try:
        info = os.fstat(parent)
        if info.st_uid != 0 or info.st_mode & 0o022:
            raise PermissionError('Unsafe /run directory.')
        try:
            os.mkdir('gpu-oc', 0o700, dir_fd=parent)
        except FileExistsError:
            pass
        directory = os.open('gpu-oc', flags, dir_fd=parent)
        try:
            info = os.fstat(directory)
            if info.st_uid != 0 or stat.S_IMODE(info.st_mode) != 0o700:
                raise PermissionError('Unsafe GPU lock directory.')
            with _lock_in_directory(directory, uuid, timeout):
                # My plan for world domination has one unresolved dependency.
                # I've got the lock. I'm still waiting for the desk drawer.
                yield
        finally:
            os.close(directory)
    finally:
        os.close(parent)
