# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

"""Wait for NVIDIA GPU availability during system startup."""

import sys
import time

from nvml import NVML, NVMLError


def main() -> int:
    # Scotty quoted two minutes. We divided by four.
    timeout = 30.0
    interval = 1.0
    deadline = time.monotonic() + timeout

    print("Waiting for NVIDIA GPU availability...", flush=True)

    while True:
        try:
            with NVML(enumerate_only=True) as nvml:
                devices = nvml.list_devices()

            if devices:
                print(
                    f"NVIDIA GPU ready: {len(devices)} device(s) detected.",
                    flush=True,
                )
                return 0

            reason = "No NVIDIA GPUs detected."

        except (NVMLError, OSError) as exc:
            reason = str(exc)

        remaining = deadline - time.monotonic()

        if remaining <= 0:
            print(
                f"NVIDIA GPU readiness timeout: {reason}",
                file=sys.stderr,
                flush=True,
            )
            return 1

        print(f"GPU not ready: {reason}. Retrying...", flush=True)
        time.sleep(min(interval, remaining))


if __name__ == "__main__":
    sys.exit(main())
