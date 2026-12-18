# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
import fcntl
import logging
import os
import stat
import sys
from pathlib import Path

MAX_LOG_SIZE = 5 * 1024 * 1024
BACKUP_COUNT = 5
DEFAULT_LOG_LEVEL = 'INFO'
SYSTEM_LOG_PATH = Path('/var/lib/gpu-oc/gpu-oc.log')
LOG_FORMAT = '%(asctime)s [%(levelname)s] [PID:%(process)d] %(name)s: %(message)s'
DATE_FORMAT = '%Y-%m-%d %H:%M:%S'


def get_default_log_path():
    if os.geteuid() == 0:
        return SYSTEM_LOG_PATH
    state = os.environ.get('XDG_STATE_HOME')
    base = Path(state) if state and Path(state).is_absolute() else Path.home() / '.local/state'
    return base / 'gpu-oc/gpu-oc.log'


def validate_filename(name):
    if not isinstance(name, str) or not name or name in ('.', '..') or '/' in name or '\x00' in name:
        raise ValueError(f'Invalid relative filename: {name!r}')
    return name


def _open_directory(path, parent_fd, trusted):
    if parent_fd is not None:
        validate_filename(path)
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=parent_fd)
    try:
        info = os.fstat(fd)
        if not stat.S_ISDIR(info.st_mode):
            raise PermissionError(f'Not a directory: {path}')
        if info.st_uid != (0 if trusted else os.geteuid()):
            raise PermissionError(f'Unexpected directory owner: {path}')
        mode = stat.S_IMODE(info.st_mode)
        if (mode & 0o022) if trusted else (mode != 0o700):
            raise PermissionError(f'Unsafe directory permissions: {path}')
        return fd
    except BaseException:
        os.close(fd)
        raise


def open_trusted_directory(path, *, parent_fd=None):
    return _open_directory(path, parent_fd, True)


def open_log_directory(path, *, parent_fd=None):
    return _open_directory(path, parent_fd, False)


def open_system_log_parent():
    fd = open_trusted_directory('/')
    try:
        for name in ('var', 'lib'):
            next_fd = open_trusted_directory(name, parent_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except BaseException:
        os.close(fd)
        raise


def open_system_log_directory():
    if os.geteuid() != 0:
        raise PermissionError('System logging requires root privileges.')
    fd = open_system_log_parent()
    try:
        try:
            os.mkdir('gpu-oc', mode=0o700, dir_fd=fd)
        except FileExistsError:
            pass
        return open_log_directory('gpu-oc', parent_fd=fd)
    finally:
        os.close(fd)


def validate_file_info(info, name):
    if not stat.S_ISREG(info.st_mode):
        raise PermissionError(f'Not a regular file: {name}')
    if info.st_uid != os.geteuid() or info.st_nlink != 1:
        raise PermissionError(f'Unexpected file owner or hard links: {name}')
    if stat.S_IMODE(info.st_mode) != 0o600:
        raise PermissionError(f'Unsafe file permissions: {name}')


def secure_open(path, *, dir_fd=None):
    if dir_fd is not None:
        validate_filename(path)
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK
    fd = os.open(path, flags, 0o600, dir_fd=dir_fd)
    try:
        validate_file_info(os.fstat(fd), path)
        return os.fdopen(fd, 'a', encoding='utf-8')
    except BaseException:
        os.close(fd)
        raise


def _warn(message):
    try:
        print(f'Logging warning: {message}', file=sys.stderr)
    except Exception:
        pass


class LockedRotatingFileHandler(logging.Handler):
    def __init__(self, filename, maxBytes, backupCount):
        super().__init__()
        if type(maxBytes) is not int or maxBytes <= 0:
            raise ValueError('Maximum log size must be a positive integer.')
        if type(backupCount) is not int or backupCount < 1:
            raise ValueError('Backup count must be a positive integer.')
        self.path = Path(filename).absolute()
        self.filename = validate_filename(self.path.name)
        self.lock_name = self.filename + '.lock'
        self.maxBytes = maxBytes
        self.backupCount = backupCount
        self._check_path()

    def _check_path(self):
        if os.geteuid() == 0 and self.path != SYSTEM_LOG_PATH:
            raise PermissionError('Custom log paths are not allowed as root.')

    def _directory(self):
        self._check_path()
        if os.geteuid() == 0:
            return open_system_log_directory()
        return open_log_directory(self.path.parent)

    def _file_exists(self, name, fd):
        validate_filename(name)
        try:
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            return False
        validate_file_info(info, name)
        return True

    # Captain's log, supplemental. Again.
    def _rotate(self, fd):
        for index in range(1, self.backupCount + 1):
            self._file_exists(f'{self.filename}.{index}', fd)
        if not self._file_exists(self.filename, fd):
            raise FileNotFoundError(self.filename)
        oldest = f'{self.filename}.{self.backupCount}'
        if self._file_exists(oldest, fd):
            os.unlink(oldest, dir_fd=fd)
        for index in range(self.backupCount - 1, 0, -1):
            source = f'{self.filename}.{index}'
            if self._file_exists(source, fd):
                os.rename(source, f'{self.filename}.{index + 1}', src_dir_fd=fd, dst_dir_fd=fd)
        os.rename(self.filename, f'{self.filename}.1', src_dir_fd=fd, dst_dir_fd=fd)

    def _write(self, record):
        message = self.format(record) + '\n'
        size = len(message.encode('utf-8'))
        fd = self._directory()
        try:
            with secure_open(self.lock_name, dir_fd=fd) as lock:
                fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
                try:
                    with secure_open(self.filename, dir_fd=fd) as log:
                        current = os.fstat(log.fileno()).st_size
                    if current and current + size > self.maxBytes:
                        self._rotate(fd)
                    with secure_open(self.filename, dir_fd=fd) as log:
                        log.write(message)
                        log.flush()
                finally:
                    fcntl.flock(lock.fileno(), fcntl.LOCK_UN)
        finally:
            os.close(fd)

    def emit(self, record):
        try:
            self._write(record)
        except Exception as error:
            _warn(error)


def configure_logging(log_file=None, level=DEFAULT_LOG_LEVEL):
    if not isinstance(level, str) or level.upper() not in ('DEBUG', 'INFO', 'WARNING', 'ERROR', 'CRITICAL'):
        raise ValueError(f'Invalid log level: {level!r}')
    path = (get_default_log_path() if log_file is None else Path(log_file).expanduser()).absolute()
    handler = LockedRotatingFileHandler(path, MAX_LOG_SIZE, BACKUP_COUNT)
    try:
        if os.geteuid() != 0:
            path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd = handler._directory()
        os.close(fd)
    except OSError as error:
        handler.close()
        _warn(error)
        logging.basicConfig(level=level.upper(), stream=sys.stderr, force=True)
        return None
    handler.setFormatter(logging.Formatter(LOG_FORMAT, datefmt=DATE_FORMAT))
    logging.basicConfig(level=level.upper(), handlers=[handler], force=True)
    return path
