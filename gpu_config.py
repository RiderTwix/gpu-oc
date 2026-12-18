# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
"""Strict system configuration and coordinated GPU transactions."""
import argparse
import configparser
import logging
import os
import stat
from contextlib import ExitStack
from nvml import NVML
from validation import validate_offset
from gpu_lock import gpu_write_lock
from log_config import open_trusted_directory

CONFIG_PATH = '/etc/gpu-oc.conf'
MAX_SIZE = 65536
logger = logging.getLogger(__name__)


def parse_config(text):
    """Reject defaults, duplicate GPUs, unknown keys and invalid offsets."""
    parser = configparser.ConfigParser(interpolation=None, strict=True,
                                       default_section='__forbidden_defaults__',
                                       delimiters=('=',), empty_lines_in_values=False)
    parser.optionxform = str
    try:
        parser.read_string(text)
    except configparser.Error as error:
        raise ValueError(f'Invalid configuration: {error}') from error
    if parser.defaults() or '[__forbidden_defaults__]' in text or not parser.sections():
        raise ValueError('Expected at least one GPU section and no defaults.')
    entries = {}
    for uuid in parser.sections():
        NVML._validate_uuid(uuid)
        canonical = 'GPU-' + uuid[4:].lower()
        if canonical in entries:
            raise ValueError(f'Duplicate GPU: {uuid}')
        section = parser[uuid]
        if set(section) != {'core_offset', 'memory_offset'}:
            raise ValueError(f'{uuid}: expected exactly core_offset and memory_offset.')
        try:
            entries[canonical] = tuple(validate_offset(section[key]) for key in ('core_offset', 'memory_offset'))
        except argparse.ArgumentTypeError as error:
            raise ValueError(f'{uuid}: {error}') from error
    return entries


def read_config():
    """Read a bounded, root-owned regular file without following links."""
    root = open_trusted_directory('/')
    try:
        directory = open_trusted_directory('etc', parent_fd=root)
        try:
            fd = os.open('gpu-oc.conf', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=directory)
            with os.fdopen(fd, 'rb') as stream:
                info = os.fstat(stream.fileno())
                if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_nlink != 1 or info.st_mode & 0o022:
                    raise PermissionError('Unsafe system configuration file.')
                data = stream.read(MAX_SIZE + 1)
                if len(data) > MAX_SIZE:
                    raise ValueError('Configuration exceeds 64 KiB.')
                return data.decode('utf-8')
        finally:
            os.close(directory)
    finally:
        os.close(root)


def generate_config():
    """Return current offsets with GPU marketing names as comments."""
    with NVML(enumerate_only=True) as session:
        devices = session.list_devices()
    lines = ['# gpu-oc configuration file', '# All clock offsets are specified in MHz.', '# GPUs are identified by their unique NVIDIA UUID.']
    for _, name, uuid in devices:
        NVML._validate_uuid(uuid)
        with NVML(uuid=uuid) as gpu:
            core, memory = gpu.get_core_offset(), gpu.get_memory_offset()
        lines.extend(['', '# ' + ' '.join(name.split()), f'[{uuid}]', f'core_offset = {core}', f'memory_offset = {memory}'])
    text = '\n'.join(lines) + '\n'
    parse_config(text)
    return text


def process_config(entries, *, apply=False):
    """Preflight every GPU before writes; rollback remains per GPU."""
    if apply and os.geteuid() != 0:
        raise PermissionError('GPU writes require root privileges. Please use sudo.')
    completed = []
    with ExitStack() as stack:
        if apply:
            # Consistent lock order prevents deadlocks between config commands.
            for uuid in sorted(entries):
                stack.enter_context(gpu_write_lock(uuid))
        devices = {}
        for uuid, offsets in entries.items():
            gpu = stack.enter_context(NVML(uuid=uuid))
            # Two Rikers. One transporter accident. Always check the UUID.
            if gpu.get_uuid().lower() != uuid.lower():
                raise ValueError(f'GPU identity mismatch: {uuid}')
            for label, value, limits in zip(('core', 'memory'), offsets, (gpu.get_core_limits(), gpu.get_memory_limits())):
                if not limits[0] <= value <= limits[1]:
                    raise ValueError(f'{uuid}: {label} offset outside {limits} MHz.')
            devices[uuid] = gpu
        if apply:
            for uuid, offsets in entries.items():
                try:
                    actual = devices[uuid].apply_offsets(*offsets)
                except Exception:
                    logger.error('Configuration apply failed at %s; previously completed GPUs: %s', uuid, completed)
                    print(f'Previously completed GPUs (not rolled back): {", ".join(completed) or "none"}', file=__import__('sys').stderr)
                    raise
                completed.append(uuid)
                logger.info('Configuration applied: %s %s', uuid, actual)
                print(f'{uuid}: core={actual[0]:+d} memory={actual[1]:+d} MHz')
    return len(entries)


def run_config(action):
    if action == 'generate':
        print(generate_config(), end='')
        return
    text = read_config()
    entries = parse_config(text)
    if action == 'show':
        print(text, end='')
    else:
        count = process_config(entries, apply=action == 'apply')
        print(f'Configuration {"applied" if action == "apply" else "validated"}: {count} GPU(s).')
