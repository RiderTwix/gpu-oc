
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import io
import unittest

from contextlib import redirect_stderr
from unittest.mock import patch

from gpu_oc import main


class TestCLI(unittest.TestCase):

    def test_invalid_offsets_do_not_initialize_nvml(self):
        cases = [
            "",
            "abc",
            "60.5",
            "123456",
            "++60",
            "1_000",
            "６０",
            " 60",
            "60 ",
            "6;0",
        ]

        for command in ("core", "memory"):
            for value in cases:
                with self.subTest(
                    command=command,
                    value=value
                ):
                    with patch("gpu_oc.NVML") as nvml:
                        with patch(
                            "sys.argv",
                            ["gpu-oc", command, value]
                        ):
                            with redirect_stderr(
                                io.StringIO()
                            ):
                                with self.assertRaises(
                                    SystemExit
                                ) as error:
                                    main()

                        self.assertEqual(
                            error.exception.code,
                            2
                        )

                        nvml.assert_not_called()


if __name__ == "__main__":
    unittest.main()
