
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3

import ctypes as c
import unittest

from unittest.mock import Mock, patch

from nvml import NVML, NVMLError, _ClockOffset


class TestNVMLLifecycle(unittest.TestCase):

    def setUp(self):
        self.lib = Mock()

        self.lib.nvmlInit_v2.return_value = 0
        self.lib.nvmlShutdown.return_value = 0
        self.lib.nvmlDeviceGetHandleByIndex_v2.return_value = 0
        self.lib.nvmlErrorString.return_value = b"Simulated NVML error"

        patcher = patch(
            "nvml.c.CDLL",
            return_value=self.lib
        )

        self.loader = patcher.start()
        self.addCleanup(patcher.stop)

    def test_missing_library(self):
        self.loader.side_effect = OSError(
            "Library not found"
        )

        with self.assertRaisesRegex(
            NVMLError,
            "Unable to load NVIDIA NVML library"
        ):
            NVML()

    def test_missing_function(self):
        del self.lib.nvmlDeviceGetName

        with self.assertRaisesRegex(
            NVMLError,
            "Required NVML function is unavailable"
        ):
            NVML()

        self.lib.nvmlInit_v2.assert_not_called()

    def test_initialization_failure(self):
        self.lib.nvmlInit_v2.return_value = 9

        with self.assertRaises(NVMLError) as error:
            NVML()

        self.assertEqual(error.exception.code, 9)

        self.lib.nvmlShutdown.assert_not_called()
        self.lib.nvmlDeviceGetHandleByIndex_v2.assert_not_called()

    def test_invalid_gpu_handle(self):
        self.lib.nvmlDeviceGetHandleByIndex_v2.return_value = 6

        with self.assertRaises(NVMLError) as error:
            NVML()

        self.assertEqual(error.exception.code, 6)
        self.lib.nvmlShutdown.assert_called_once()

    def test_normal_context_exit(self):
        with NVML() as gpu:
            self.assertTrue(gpu._initialized)

        self.assertFalse(gpu._initialized)
        self.assertIsNone(gpu.gpu)

        self.lib.nvmlShutdown.assert_called_once()

    def test_exception_inside_context(self):
        with self.assertRaisesRegex(
            ValueError,
            "Simulated application error"
        ):
            with NVML():
                raise ValueError(
                    "Simulated application error"
                )

        self.lib.nvmlShutdown.assert_called_once()

    def test_repeated_close(self):
        gpu = NVML()

        gpu.close()
        gpu.close()
        gpu.close()

        self.lib.nvmlShutdown.assert_called_once()

    def test_access_after_close(self):
        gpu = NVML()
        gpu.close()

        with self.assertRaises(NVMLError):
            gpu.get_name()

        self.lib.nvmlDeviceGetName.assert_not_called()

    def test_shutdown_failure(self):
        gpu = NVML()

        self.lib.nvmlShutdown.return_value = 999

        with self.assertRaises(NVMLError) as error:
            gpu.close()

        self.assertEqual(error.exception.code, 999)
        self.assertTrue(gpu._initialized)

        self.lib.nvmlShutdown.return_value = 0

        gpu.close()

        self.assertFalse(gpu._initialized)

    def test_cleanup_preserves_original_error(self):
        self.lib.nvmlShutdown.return_value = 999

        with self.assertLogs("nvml", level="ERROR"):
            with self.assertRaisesRegex(
                ValueError,
                "Original error"
            ):
                with NVML():
                    raise ValueError("Original error")

        self.lib.nvmlShutdown.assert_called_once()

    def test_unknown_error_message(self):
        self.lib.nvmlErrorString.return_value = None

        with NVML() as gpu:
            with self.assertRaises(NVMLError) as error:
                gpu.check(999)

        self.assertEqual(error.exception.code, 999)
        self.assertEqual(
            str(error.exception),
            "Unknown NVML error: 999"
        )

    def test_function_signatures(self):
        with NVML():
            for function in (self.lib.nvmlDeviceGetClockOffsets,
                             self.lib.nvmlDeviceSetClockOffsets):
                self.assertEqual(function.argtypes, [c.c_void_p, c.POINTER(_ClockOffset)])
                self.assertIs(function.restype, c.c_int)
            self.assertIs(self.lib.nvmlErrorString.restype, c.c_char_p)

    def test_list_without_offset_symbols(self):
        del self.lib.nvmlDeviceGetClockOffsets
        del self.lib.nvmlDeviceSetClockOffsets
        self.lib.nvmlDeviceGetCount_v2.return_value = 0
        with NVML(enumerate_only=True) as session:
            self.assertEqual(session.list_devices(), [])
        with NVML() as gpu:
            with self.assertRaisesRegex(NVMLError, "nvmlDeviceGetClockOffsets"):
                gpu.get_core_offset()

    def test_reads_without_setter(self):
        del self.lib.nvmlDeviceSetClockOffsets
        self.lib.nvmlDeviceGetClockOffsets.return_value = 0
        with NVML() as gpu:
            self.assertEqual(gpu.get_memory_offset(), 0)
            with self.assertRaisesRegex(NVMLError, "nvmlDeviceSetClockOffsets"):
                gpu.set_memory_offset(100)
        self.lib.nvmlDeviceSetMemClkVfOffset.assert_not_called()


if __name__ == "__main__":
    unittest.main()
