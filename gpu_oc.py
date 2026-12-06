
#!/usr/bin/env python3

# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
#
# gpu-oc - NVIDIA GPU Overclocking Tool
#
# This program is free software: you can redistribute it
# and/or modify it under the terms of the GNU General
# Public License as published by the Free Software
# Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will
# be useful, but WITHOUT ANY WARRANTY; without even
# the implied warranty of MERCHANTABILITY or FITNESS FOR
# A PARTICULAR PURPOSE.
#
# See the GNU General Public License for more details.

import argparse
import sys

from nvml import NVML, NVMLError
from validation import validate_offset


def main():
    parser = argparse.ArgumentParser(
        description="NVIDIA GPU Overclocking Tool"
    )

    commands = parser.add_subparsers(
        dest="command",
        required=True
    )

    commands.add_parser(
        "status",
        help="Show current clock offsets"
    )

    commands.add_parser(
        "limits",
        help="Show supported offset ranges"
    )

    core = commands.add_parser(
        "core",
        help="Set GPU core clock offset"
    )

    core.add_argument(
        "value",
        type=validate_offset,
        help="GPU core clock offset in MHz"
    )

    memory = commands.add_parser(
        "memory",
        help="Set memory clock offset"
    )

    memory.add_argument(
        "value",
        type=validate_offset,
        help="Memory clock offset in MHz"
    )

    commands.add_parser(
        "reset",
        help="Reset both clock offsets"
    )

    args = parser.parse_args()

    try:
        with NVML() as nvml:
            print("Graphics card:", nvml.get_name())
            print()

            if args.command == "status":
                print(f"GPU core offset: {nvml.get_core_offset():+d} MHz")
                print(f"Memory offset:   {nvml.get_memory_offset():+d} MHz")

            elif args.command == "limits":
                core_min, core_max = nvml.get_core_limits()
                mem_min, mem_max = nvml.get_memory_limits()

                print(f"GPU core: {core_min:+d} to {core_max:+d} MHz")
                print(f"Memory:   {mem_min:+d} to {mem_max:+d} MHz")

            elif args.command == "core":
                offset = nvml.set_core_offset(args.value)
                print(f"GPU core offset: {offset:+d} MHz")

            elif args.command == "memory":
                offset = nvml.set_memory_offset(args.value)
                print(f"Memory offset: {offset:+d} MHz")

            elif args.command == "reset":
                core, memory = nvml.reset_offsets()

                print(f"GPU core offset: {core:+d} MHz")
                print(f"Memory offset:   {memory:+d} MHz")

    except NVMLError as error:
        if error.code is None:
            print(f"NVML error: {error}", file=sys.stderr)
        else:
            print(
                f"NVML error ({error.code}): {error}",
                file=sys.stderr
            )

        return 1

    except (ValueError, OSError) as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
