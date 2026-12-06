
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import argparse
import unittest

from validation import validate_offset


class TestValidation(unittest.TestCase):

    def test_valid_offsets(self):
        cases = {
            "0": 0,
            "60": 60,
            "+60": 60,
            "-120": -120,
            "1000": 1000,
            "-1000": -1000,
            "+6000": 6000,
            "99999": 99999,
            "00060": 60,
        }

        for value, expected in cases.items():
            with self.subTest(value=value):
                self.assertEqual(
                    validate_offset(value),
                    expected
                )

    def test_invalid_characters(self):
        cases = [
            "",
            "+",
            "-",
            "abc",
            "60MHz",
            "60.5",
            "1_000",
            "++60",
            "--60",
            "+-60",
            "6+0",
            " 60",
            "60 ",
            "6 0",
            "60\n",
            "\t60",
            "６０",
            "٦٠",
            "6;0",
            "6|0",
            "6&0",
            "6$0",
            "6\x000",
        ]

        for value in cases:
            with self.subTest(value=value):
                with self.assertRaises(
                    argparse.ArgumentTypeError
                ):
                    validate_offset(value)

    def test_excessive_length(self):
        cases = [
            "123456",
            "+12345",
            "-12345",
            "000000",
            "9" * 1000,
            "9" * 100000,
        ]

        for value in cases:
            with self.subTest(length=len(value)):
                with self.assertRaises(
                    argparse.ArgumentTypeError
                ):
                    validate_offset(value)


if __name__ == "__main__":
    unittest.main()
