# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

"""Hardware-independent tests for GPU startup readiness."""

import io
import unittest

from contextlib import redirect_stdout, redirect_stderr
from unittest.mock import patch

from nvml import NVMLError
from wait_for_gpu import main


class TestWaitForGPU(unittest.TestCase):

    def setUp(self):
        self.stdout = io.StringIO()
        self.stderr = io.StringIO()

        self.devices = [
            (0, "Test NVIDIA GPU", "GPU-test")
        ]

    def run_main(self):
        with redirect_stdout(self.stdout):
            with redirect_stderr(self.stderr):
                return main()

    @patch("wait_for_gpu.time.sleep")
    @patch("wait_for_gpu.NVML")
    def test_immediate_success(self, nvml, sleep):
        device = nvml.return_value.__enter__.return_value
        device.list_devices.return_value = self.devices

        self.assertEqual(self.run_main(), 0)
        sleep.assert_not_called()
        nvml.assert_called_once_with(enumerate_only=True)
        self.assertIn("NVIDIA GPU ready", self.stdout.getvalue())

    @patch("wait_for_gpu.time.sleep")
    @patch("wait_for_gpu.NVML")
    def test_retry_after_nvml_error(self, nvml, sleep):
        device = nvml.return_value.__enter__.return_value
        device.list_devices.return_value = self.devices

        nvml.side_effect = [
            NVMLError("Driver not loaded"),
            nvml.return_value,
        ]

        self.assertEqual(self.run_main(), 0)
        sleep.assert_called_once()
        self.assertEqual(nvml.call_count, 2)
        self.assertIn("Retrying", self.stdout.getvalue())

    @patch("wait_for_gpu.time.sleep")
    @patch("wait_for_gpu.NVML")
    def test_retry_after_empty_device_list(self, nvml, sleep):
        device = nvml.return_value.__enter__.return_value

        device.list_devices.side_effect = [
            [],
            self.devices,
        ]

        self.assertEqual(self.run_main(), 0)
        sleep.assert_called_once()
        self.assertEqual(nvml.call_count, 2)

    @patch("wait_for_gpu.time.sleep")
    @patch("wait_for_gpu.time.monotonic")
    @patch("wait_for_gpu.NVML")
    def test_timeout(self, nvml, monotonic, sleep):
        nvml.side_effect = NVMLError("Driver not loaded")
        monotonic.side_effect = [0.0, 29.0, 30.0]

        self.assertEqual(self.run_main(), 1)
        self.assertEqual(nvml.call_count, 2)
        sleep.assert_called_once_with(1.0)
        self.assertIn("timeout", self.stderr.getvalue())

    @patch("wait_for_gpu.time.sleep")
    @patch("wait_for_gpu.NVML")
    def test_retry_after_os_error(self, nvml, sleep):
        device = nvml.return_value.__enter__.return_value
        device.list_devices.return_value = self.devices

        nvml.side_effect = [
            OSError("NVML library unavailable"),
            nvml.return_value,
        ]

        self.assertEqual(self.run_main(), 0)
        sleep.assert_called_once()
        self.assertEqual(nvml.call_count, 2)


if __name__ == "__main__":
    unittest.main()
