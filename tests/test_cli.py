
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import io
from contextlib import redirect_stdout
from nvml import NVML
import unittest

from contextlib import redirect_stderr
from unittest.mock import patch

from gpu_oc import main


class TestCLI(unittest.TestCase):

    def run_single(self, command, mismatch):
        gpu = NVML.__new__(NVML)
        gpu._initialized = True
        gpu.gpu = object()
        gpu.get_name = lambda: "Test GPU"
        gpu.get_uuid = lambda: "GPU-00000000-0000-0000-0000-000000000001"
        state = [10]
        writes = []

        def write(value):
            writes.append(value)
            state[0] = 45 if mismatch and value == 60 else value
            return state[0]

        setattr(gpu, f"get_{command}_limits", lambda: (-100, 100))
        setattr(gpu, f"get_{command}_offset", lambda: state[0])
        setattr(gpu, f"set_{command}_offset", write)
        errors = io.StringIO()
        with (patch("gpu_oc.NVML") as session, patch("gpu_oc.gpu_write_lock"),
              patch("gpu_oc.configure_logging"), patch("sys.argv", ["gpu-oc", command, "60"]),
              redirect_stdout(io.StringIO()), redirect_stderr(errors)):
            session.return_value.__enter__.return_value = gpu
            result = main()
        self.assertEqual(result, 1 if mismatch else 0)
        self.assertEqual(writes, [60, 10] if mismatch else [60])
        self.assertEqual(state[0], 10 if mismatch else 60)
        if mismatch:
            self.assertIn("Verification mismatch", errors.getvalue())
            self.assertIn("previous offsets verified", errors.getvalue())

    def test_single_offset_mismatch_rolls_back(self):
        for command in ("core", "memory"):
            with self.subTest(command=command):
                self.run_single(command, True)

    def test_single_offset_success(self):
        for command in ("core", "memory"):
            with self.subTest(command=command):
                self.run_single(command, False)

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
