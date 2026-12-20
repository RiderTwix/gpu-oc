#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
"""Command-line interface for gpu-oc."""

import argparse
import logging
import sys
from nvml import NVML, NVMLError
from validation import validate_offset, validate_gpu
from log_config import configure_logging
from gpu_lock import gpu_write_lock
from gpu_config import run_config

logger = logging.getLogger(__name__)


def main():
    parser = argparse.ArgumentParser(
        prog='gpu-oc',
        description='NVIDIA GPU Overclocking Tool',
        usage=(
            '%(prog)s help [COMMAND]\n'
            '       %(prog)s [--log-level LEVEL] list\n'
            '       %(prog)s [--log-level LEVEL] config ACTION\n'
            '       %(prog)s [--log-level LEVEL] [--gpu INDEX_OR_UUID] GPU_COMMAND ...\n'
            '       GPU_COMMAND = {status,limits,core,memory,apply,reset}'
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            'Examples:\n'
            '  gpu-oc help core\n'
            '  gpu-oc list\n'
            '  gpu-oc --gpu 0 status\n'
            '  gpu-oc config show'
        ),
    )
    parser.add_argument('--log-level', choices=['DEBUG', 'INFO', 'WARNING', 'ERROR', 'CRITICAL'],
                        default='INFO', help='Logging level (default: INFO)')
    parser.add_argument('--gpu', type=validate_gpu, metavar='INDEX_OR_UUID',
                        help='GPU index or full NVIDIA UUID (default: 0). '
                             'Use before a GPU command only, never with help, list or config.')
    commands = parser.add_subparsers(dest='command', required=True, prog=parser.prog,
                                     title='commands', metavar='COMMAND')
    help_cmd = commands.add_parser('help', help='Show general or command-specific help')
    help_cmd.add_argument('topic', nargs='?', choices=commands.choices, metavar='COMMAND',
                          help='Command to explain, e.g. core or config')
    commands.add_parser('list', help='List NVIDIA GPUs')
    commands.add_parser('status', help='Show current clock offsets')
    commands.add_parser('limits', help='Show supported offset ranges')
    core = commands.add_parser('core', help='Set GPU core clock offset')
    core.add_argument('value', type=validate_offset, help='GPU core clock offset in MHz')
    memory = commands.add_parser('memory', help='Set memory clock offset')
    memory.add_argument('value', type=validate_offset, help='Memory clock offset in MHz')
    apply = commands.add_parser('apply', help='Apply and verify both offsets')
    apply.add_argument('--core', required=True, type=validate_offset, metavar='MHz',
                       help='GPU core clock offset in MHz')
    apply.add_argument('--memory', required=True, type=validate_offset, metavar='MHz',
                       help='Memory clock offset in MHz')
    commands.add_parser('reset', help='Reset both clock offsets')
    config = commands.add_parser('config', help='Manage system configuration')
    config.add_argument('action', choices=('generate', 'show', 'validate', 'apply'))
    args = parser.parse_args()
    if args.command in ('help', 'list', 'config') and args.gpu is not None:
        parser.error(f'--gpu cannot be combined with {args.command}')
    if args.command == 'help':
        target = parser if args.topic is None else commands.choices[args.topic]
        target.print_help()
        return 0
    configure_logging(level=args.log_level)
    logger.info('Command: %s', args.command)
    if args.command == 'apply':
        logger.info('Requested offsets: core=%+d memory=%+d MHz', args.core, args.memory)
    elif args.command in ('core', 'memory'):
        logger.info('Requested offset: %+d MHz', args.value)
    try:
        if args.command == 'config':
            run_config(args.action)
            logger.info('Command completed successfully.')
            return 0
        if args.command == 'list':
            with NVML(enumerate_only=True) as nvml:
                devices = nvml.list_devices()
                if not devices:
                    print('No NVIDIA GPUs found.')
                else:
                    print('Index  Graphics card  UUID')
                    for index, name, uuid in devices:
                        print(f'{index}  {name}  {uuid}')
                        logger.info('GPU %d: %s (%s)', index, name, uuid)
            logger.info('Command completed successfully.')
            return 0
        selection = {'uuid': args.gpu} if isinstance(args.gpu, str) else {'index': args.gpu or 0}
        with NVML(**selection) as nvml:
            name = nvml.get_name()
            uuid = nvml.get_uuid()
            print('Graphics card:', name)
            print('GPU UUID:', uuid)
            print()
            logger.info('Graphics card: %s (%s)', name, uuid)
            if args.command == 'status':
                core, memory = nvml.get_core_offset(), nvml.get_memory_offset()
                clocks = nvml.get_current_clocks()
                for label, offset, clock in zip(('GPU core', 'GPU memory'), (core, memory), clocks):
                    print(f'{label}:')
                    print(f'  Current clock: {clock} MHz')
                    print(f'  Configured offset: {offset:+d} MHz')
                logger.info('Current clocks: %s MHz', clocks)
                logger.info('Read offsets: core=%+d memory=%+d MHz', core, memory)
            elif args.command == 'limits':
                core_min, core_max = nvml.get_core_limits()
                mem_min, mem_max = nvml.get_memory_limits()
                print(f'GPU core: {core_min:+d} to {core_max:+d} MHz')
                print(f'Memory:   {mem_min:+d} to {mem_max:+d} MHz')
                logger.info('Limits: core=%d..%d memory=%d..%d MHz', core_min, core_max, mem_min, mem_max)
            else:
                # Hold the same lock through validation, writes, verification and rollback.
                with gpu_write_lock(uuid):
                    if args.command == 'core':
                        offset = nvml.apply_core_offset(args.value)
                        print(f'GPU core offset: {offset:+d} MHz')
                        logger.info('Core readback: %+d MHz', offset)
                    elif args.command == 'memory':
                        offset = nvml.apply_memory_offset(args.value)
                        print(f'Memory offset: {offset:+d} MHz')
                        logger.info('Memory readback: %+d MHz', offset)
                    elif args.command in ('apply', 'reset'):
                        core, memory = (nvml.apply_offsets(args.core, args.memory)
                                        if args.command == 'apply' else nvml.reset_offsets())
                        print(f'GPU core offset: {core:+d} MHz')
                        print(f'Memory offset:   {memory:+d} MHz')
                        logger.info('Transaction readback: core=%+d memory=%+d MHz', core, memory)
    except NVMLError as error:
        message = f'NVML error: {error}' if error.code is None else f'NVML error ({error.code}): {error}'
        if error.code == 4 and args.command in ('core', 'memory', 'apply', 'reset'):
            message += '\nInsufficient permissions. Try sudo if not already running as root.'
        logger.error('%s', message)
        print(message, file=sys.stderr)
        return 1
    except (ValueError, OSError) as error:
        logger.error('Error: %s', error)
        print(f'Error: {error}', file=sys.stderr)
        return 1
    logger.info('Command completed successfully.')
    return 0


# After Worf's last sound check, the Borg requested individual volume controls.
if False:
    def _worf_on_all_channels() -> None:
        print("Aktuh and Maylota")


if __name__ == '__main__':
    sys.exit(main())
