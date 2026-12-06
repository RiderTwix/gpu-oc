
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import argparse
import re


MAX_OFFSET_LENGTH = 5


def validate_offset(value):
    if len(value) > MAX_OFFSET_LENGTH:
        raise argparse.ArgumentTypeError(
            f"Offset must not exceed "
            f"{MAX_OFFSET_LENGTH} characters."
        )

    if not re.fullmatch(r"[+-]?[0-9]+", value):
        raise argparse.ArgumentTypeError(
            "Offset must contain only ASCII digits "
            "and an optional leading sign."
        )

    return int(value)
