
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import unittest

from unittest.mock import Mock, patch

from nvml import NVML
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
        self.nvml = NVML.__new__(NVML)

        self.nvml._initialized = True
        self.nvml.lib = Mock()
        self.nvml.gpu = Mock()

        self.nvml.get_core_limits = Mock(
            return_value=(-1000, 1000)
        )

        self.nvml.get_memory_limits = Mock(
            return_value=(-2000, 6000)
        )

        self.nvml.get_core_offset = Mock(
            return_value=0
        )

        self.nvml.get_memory_offset = Mock(
            return_value=0
        )

        self.nvml.lib.nvmlDeviceSetGpcClkVfOffset.return_value = 0
        self.nvml.lib.nvmlDeviceSetMemClkVfOffset.return_value = 0

    def test_core_outside_hardware_limits(self):
        for value in (-1001, 1001, 99999):
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    self.nvml.set_core_offset(value)

        self.nvml.lib.nvmlDeviceSetGpcClkVfOffset.assert_not_called()

    def test_memory_outside_hardware_limits(self):
        for value in (-2001, 6001, 99999):
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    self.nvml.set_memory_offset(value)

        self.nvml.lib.nvmlDeviceSetMemClkVfOffset.assert_not_called()

    def test_core_boundary_values(self):
        setter = self.nvml.lib.nvmlDeviceSetGpcClkVfOffset

        for value in (-1000, 0, 1000):
            with self.subTest(value=value):
                setter.reset_mock()

                self.nvml.get_core_offset.return_value = value

                result = self.nvml.set_core_offset(value)

                self.assertEqual(result, value)
                setter.assert_called_once()

                arguments = setter.call_args.args

                self.assertIs(arguments[0], self.nvml.gpu)
                self.assertEqual(arguments[1].value, value)

    def test_memory_boundary_values(self):
        setter = self.nvml.lib.nvmlDeviceSetMemClkVfOffset

        for value in (-2000, 0, 6000):
            with self.subTest(value=value):
                setter.reset_mock()

                self.nvml.get_memory_offset.return_value = value

                result = self.nvml.set_memory_offset(value)

                self.assertEqual(result, value)
                setter.assert_called_once()

                arguments = setter.call_args.args

                self.assertIs(arguments[0], self.nvml.gpu)
                self.assertEqual(arguments[1].value, value)

    def test_invalid_types_do_not_query_hardware(self):
        for value in (True, "60", 60.5, None):
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    self.nvml.set_core_offset(value)

                with self.assertRaises(ValueError):
                    self.nvml.set_memory_offset(value)

        self.nvml.get_core_limits.assert_not_called()
        self.nvml.get_memory_limits.assert_not_called()

    def test_overflow_does_not_query_hardware(self):
        for value in (C_INT_MIN - 1, C_INT_MAX + 1):
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    self.nvml.set_core_offset(value)

                with self.assertRaises(ValueError):
                    self.nvml.set_memory_offset(value)

        self.nvml.get_core_limits.assert_not_called()
        self.nvml.get_memory_limits.assert_not_called()


if __name__ == "__main__":
    unittest.main()
