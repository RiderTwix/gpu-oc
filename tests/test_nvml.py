
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import ctypes as c
import unittest

from unittest.mock import Mock, patch

from nvml import NVML, NVMLError
from nvml import C_INT_MIN, C_INT_MAX, C_UINT_MAX


class TestNVMLValidation(unittest.TestCase):

    def test_valid_offset_types(self):
        cases = [
            0,
            60,
            -120,
            C_INT_MIN,
            C_INT_MAX,
        ]

        for value in cases:
            with self.subTest(value=value):
                NVML._validate_offset(value)

    def test_invalid_offset_types(self):
        cases = [
            True,
            False,
            None,
            "60",
            60.0,
            60.5,
            [],
            {},
            b"60",
        ]

        for value in cases:
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    NVML._validate_offset(value)

    def test_offset_integer_overflow(self):
        cases = [
            C_INT_MIN - 1,
            C_INT_MAX + 1,
            2 ** 32,
            2 ** 32 + 60,
            10 ** 100,
            -(10 ** 100),
        ]

        for value in cases:
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    NVML._validate_offset(value)

    def test_valid_gpu_indices(self):
        for index in (0, 1, 2, C_UINT_MAX):
            with self.subTest(index=index):
                NVML._validate_index(index)

    def test_invalid_gpu_indices(self):
        cases = [
            -1,
            True,
            False,
            None,
            "0",
            0.0,
            C_UINT_MAX + 1,
            10 ** 100,
        ]

        for index in cases:
            with self.subTest(index=index):
                with self.assertRaises(ValueError):
                    NVML._validate_index(index)

    def test_invalid_index_does_not_load_library(self):
        with patch("nvml.c.CDLL") as library:
            with self.assertRaises(ValueError):
                NVML(index=-1)

            library.assert_not_called()


class TestNVMLHardwareLimits(unittest.TestCase):

    def setUp(self):
        self.lib = Mock()
        self.lib.nvmlInit_v2.return_value = 0
        self.lib.nvmlShutdown.return_value = 0
        self.lib.nvmlDeviceGetHandleByIndex_v2.return_value = 0
        self.lib.nvmlErrorString.return_value = b"Simulated NVML error"
        self.values = {0: -60, 2: 100}
        self.writes = []
        self.read = self.lib.nvmlDeviceGetClockOffsets
        self.write = self.lib.nvmlDeviceSetClockOffsets
        self.read.side_effect = self.read_info
        self.write.side_effect = self.write_info
        with patch("nvml.c.CDLL", return_value=self.lib):
            self.gpu = NVML()
        self.addCleanup(self.gpu.close)

    def request(self, handle, ptr):
        self.assertIs(handle, self.gpu.gpu)
        # Inspect actual bytes independently of the Python field names.
        self.assertEqual(c.sizeof(ptr._obj), 24)
        words = c.cast(ptr, c.POINTER(c.c_int))
        self.assertEqual(words[0], 0x01000018)
        self.assertIn(words[1], (0, 2))
        self.assertEqual(words[2], 0)
        return words

    def read_info(self, handle, ptr):
        words = self.request(handle, ptr)
        self.assertEqual(words[3:6], [0, 0, 0])
        words[3] = self.values[words[1]]
        words[4], words[5] = (-1000, 1000) if words[1] == 0 else (-2000, 6000)
        return 0

    def write_info(self, handle, ptr):
        words = self.request(handle, ptr)
        self.assertEqual(words[4:6], [0, 0])
        self.writes.append((words[1], words[3]))
        self.values[words[1]] = words[3]
        return 0

    def test_offsets_and_limits(self):
        self.assertEqual(self.gpu.get_core_offset(), -60)
        self.assertEqual(self.gpu.get_memory_offset(), 100)
        self.assertEqual(self.gpu.get_core_limits(), (-1000, 1000))
        self.assertEqual(self.gpu.get_memory_limits(), (-2000, 6000))
        self.write.assert_not_called()

    def test_core_outside_hardware_limits(self):
        for value in (-1001, 1001, 99999):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.gpu.set_core_offset(value)
        self.write.assert_not_called()

    def test_memory_outside_hardware_limits(self):
        for value in (-2001, 6001, 99999):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.gpu.set_memory_offset(value)
        self.write.assert_not_called()

    def test_core_boundary_values(self):
        for value in (-1000, 0, 1000):
            self.assertEqual(self.gpu.set_core_offset(value), value)
        self.assertEqual(self.writes, [(0, -1000), (0, 0), (0, 1000)])

    def test_memory_boundary_values(self):
        for value in (-2000, 0, 6000):
            self.assertEqual(self.gpu.set_memory_offset(value), value)
        self.assertEqual(self.writes, [(2, -2000), (2, 0), (2, 6000)])

    def test_invalid_types_do_not_query_hardware(self):
        for value in (True, "60", 60.5, None):
            for setter in (self.gpu.set_core_offset, self.gpu.set_memory_offset):
                with self.subTest(value=value), self.assertRaises(ValueError):
                    setter(value)
        self.read.assert_not_called()
        self.write.assert_not_called()

    def test_overflow_does_not_query_hardware(self):
        for value in (C_INT_MIN - 1, C_INT_MAX + 1):
            for setter in (self.gpu.set_core_offset, self.gpu.set_memory_offset):
                with self.subTest(value=value), self.assertRaises(ValueError):
                    setter(value)
        self.read.assert_not_called()
        self.write.assert_not_called()

    def test_driver_rejects_version_before_write(self):
        self.read.side_effect = None
        self.read.return_value = 25
        with self.assertRaises(NVMLError) as error:
            self.gpu.apply_core_offset(0)
        self.assertEqual(error.exception.code, 25)
        self.write.assert_not_called()

    def test_reset_both_domains(self):
        self.assertEqual(self.gpu.reset_offsets(), (0, 0))
        self.assertEqual(self.writes, [(0, 0), (2, 0)])

    def test_partial_memory_write_restores_both_domains(self):
        def fail_once(handle, ptr):
            self.write_info(handle, ptr)
            return 4 if len(self.writes) == 2 else 0

        self.write.side_effect = fail_once
        with self.assertLogs("nvml", level="ERROR"):
            with self.assertRaisesRegex(NVMLError, "previous offsets verified") as error:
                self.gpu.apply_offsets(200, -300)
        self.assertEqual(error.exception.code, 4)
        self.assertEqual(self.writes, [(0, 200), (2, -300), (2, 100), (0, -60)])
        self.assertEqual(self.values, {0: -60, 2: 100})
        self.lib.nvmlDeviceSetGpcClkVfOffset.assert_not_called()
        self.lib.nvmlDeviceSetMemClkVfOffset.assert_not_called()


if __name__ == "__main__":
    unittest.main()
