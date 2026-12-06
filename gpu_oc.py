
#!/usr/bin/env python3

import argparse
import sys

from nvml import NVML


def main():
    parser = argparse.ArgumentParser(
        description="Nvidia GPU Overclocking Tool"
    )

    commands = parser.add_subparsers(
        dest="command",
        required=True
    )

    commands.add_parser(
        "status",
        help="Aktuelle Offsets anzeigen"
    )

    commands.add_parser(
        "limits",
        help="Erlaubte Offset-Bereiche anzeigen"
    )

    core = commands.add_parser(
        "core",
        help="GPU-Offset setzen"
    )

    core.add_argument(
        "value",
        type=int,
        help="GPU-Offset in MHz"
    )

    memory = commands.add_parser(
        "memory",
        help="VRAM-Offset setzen"
    )

    memory.add_argument(
        "value",
        type=int,
        help="VRAM-Offset in MHz"
    )

    commands.add_parser(
        "reset",
        help="Beide Offsets zurücksetzen"
    )

    args = parser.parse_args()

    try:
        nvml = NVML()

        try:
            print("Grafikkarte:", nvml.get_name())
            print()

            if args.command == "status":
                print(f"GPU-Offset:  {nvml.get_core_offset():+d} MHz")
                print(f"VRAM-Offset: {nvml.get_memory_offset():+d} MHz")

            elif args.command == "limits":
                core_min, core_max = nvml.get_core_limits()
                mem_min, mem_max = nvml.get_memory_limits()

                print(f"GPU:  {core_min:+d} bis {core_max:+d} MHz")
                print(f"VRAM: {mem_min:+d} bis {mem_max:+d} MHz")

            elif args.command == "core":
                offset = nvml.set_core_offset(args.value)
                print(f"GPU-Offset: {offset:+d} MHz")

            elif args.command == "memory":
                offset = nvml.set_memory_offset(args.value)
                print(f"VRAM-Offset: {offset:+d} MHz")

            elif args.command == "reset":
                core, memory = nvml.reset_offsets()

                print(f"GPU-Offset:  {core:+d} MHz")
                print(f"VRAM-Offset: {memory:+d} MHz")

        finally:
            nvml.close()

    except (RuntimeError, ValueError, OSError) as error:
        print(f"Fehler: {error}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
