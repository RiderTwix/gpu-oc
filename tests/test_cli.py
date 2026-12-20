
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import io
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import patch

from gpu_oc import main
from nvml import NVML


class TestHelp(unittest.TestCase):

    def invoke(self, *args, expected=0):
        out, err = io.StringIO(), io.StringIO()
        with (patch("sys.argv", ["gpu_oc.py", *args]), redirect_stdout(out),
              redirect_stderr(err), patch("gpu_oc.NVML") as nvml,
              patch("gpu_oc.configure_logging") as logging,
              patch("gpu_oc.run_config") as config):
            try:
                code = main()
            except SystemExit as exc:
                code = exc.code
        self.assertEqual(code, expected, err.getvalue())
        nvml.assert_not_called()
        logging.assert_not_called()
        config.assert_not_called()
        if expected:
            self.assertEqual(out.getvalue(), "")
            return err.getvalue()
        self.assertEqual(err.getvalue(), "")
        return out.getvalue()

    def test_general_help(self):
        overview = self.invoke("help")
        self.assertEqual(overview, self.invoke("-h"))
        self.assertEqual(overview, self.invoke("--help"))
        self.assertIn("gpu-oc help core", overview)
        self.assertNotIn("gpu_oc.py", overview)
        for command in ("list", "config"):
            line = next(line for line in overview.splitlines()
                        if f"[--log-level LEVEL] {command}" in line)
            self.assertNotIn("--gpu", line)

    def test_command_help(self):
        for command in ("help", "list", "status", "limits", "core", "memory",
                        "apply", "reset", "config"):
            with self.subTest(command=command):
                output = self.invoke("help", command)
                self.assertIn(f"gpu-oc {command} ", output)
                self.assertEqual(output, self.invoke(command, "-h"))
                self.assertEqual(output, self.invoke(command, "--help"))

    def test_invalid_help(self):
        self.assertIn("unknown", self.invoke("help", "unknown", expected=2))
        self.invoke("help", "core", "60", expected=2)
        for command in (["list"], ["config", "show"], ["help", "core"]):
            with self.subTest(command=command):
                error = self.invoke("--gpu", "0", *command, expected=2)
                self.assertIn("--gpu", error)
                self.assertIn(command[0], error)


class TestCLI(unittest.TestCase):

    def run_single(self, command, mismatch):
        gpu = NVML.__new__(NVML)
        gpu._initialized = True
        gpu.gpu = object()
        gpu.get_name = lambda: "Test GPU"
        gpu.get_uuid = lambda: "GPU-00000000-0000-0000-0000-000000000001"
        state = 10
        writes = []
        expected_clock = 0 if command == "core" else 2

        def read(handle, ptr):
            self.assertEqual(ptr._obj.type, expected_clock)
            ptr._obj.clockOffsetMHz = state
            ptr._obj.minClockOffsetMHz = -100
            ptr._obj.maxClockOffsetMHz = 100
            return 0

        def write(handle, ptr):
            nonlocal state
            self.assertEqual(ptr._obj.type, expected_clock)
            value = ptr._obj.clockOffsetMHz
            writes.append(value)
            state = 45 if mismatch and value == 60 else value
            return 0

        gpu._read_offsets = read
        gpu._write_offsets = write
        errors = io.StringIO()
        with (patch("gpu_oc.NVML") as session, patch("gpu_oc.gpu_write_lock"),
              patch("gpu_oc.configure_logging"), patch("sys.argv", ["gpu-oc", command, "60"]),
              redirect_stdout(io.StringIO()), redirect_stderr(errors)):
            session.return_value.__enter__.return_value = gpu
            result = main()
        self.assertEqual(result, 1 if mismatch else 0)
        self.assertEqual(writes, [60, 10] if mismatch else [60])
        self.assertEqual(state, 10 if mismatch else 60)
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
