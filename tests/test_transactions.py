# SPDX-License-Identifier: GPL-3.0-or-later
"""Hardware-independent transaction tests."""
import unittest
from unittest.mock import Mock, patch
from nvml import NVML, NVMLError

class TestTransactions(unittest.TestCase):
    def setUp(self):
        self.gpu = NVML.__new__(NVML)
        self.gpu._initialized = True
        self.gpu.gpu = Mock()
        self.state = [60, 0]
        self.gpu.get_core_limits = Mock(return_value=(-1000, 1000))
        self.gpu.get_memory_limits = Mock(return_value=(-2000, 6000))
        self.gpu.get_core_offset = Mock(side_effect=lambda: self.state[0])
        self.gpu.get_memory_offset = Mock(side_effect=lambda: self.state[1])
        self.gpu.set_core_offset = Mock(side_effect=lambda v: self.write(0, v))
        self.gpu.set_memory_offset = Mock(side_effect=lambda v: self.write(1, v))

    def write(self, index, value):
        self.state[index] = value
        return value

    def test_success(self):
        self.assertEqual(self.gpu.apply_offsets(200, 100), (200, 100))

    def test_invalid_memory_no_write(self):
        with self.assertRaises(ValueError):
            self.gpu.apply_offsets(200, 6001)
        self.gpu.set_core_offset.assert_not_called()
        self.gpu.set_memory_offset.assert_not_called()

    def test_partial_write_rollback(self):
        def fail(value):
            self.write(1, value)
            if value == 100:
                raise NVMLError('simulated failure', 4)
        self.gpu.set_memory_offset.side_effect = fail
        with self.assertRaisesRegex(NVMLError, 'previous offsets verified'):
            self.gpu.apply_offsets(200, 100)
        self.assertEqual(self.state, [60, 0])

    def test_rollback_failure(self):
        self.gpu.set_core_offset.side_effect = lambda v: self.write(0, v) if v == 200 else None
        self.gpu.set_memory_offset.side_effect = NVMLError('failed')
        with self.assertRaisesRegex(NVMLError, 'rollback NOT verified'):
            self.gpu.apply_offsets(200, 100)

    def test_mismatch(self):
        self.gpu.set_memory_offset.side_effect = lambda v: None
        with self.assertRaisesRegex(NVMLError, 'Verification mismatch'):
            self.gpu.apply_offsets(200, 100)
        self.assertEqual(self.state, [60, 0])

    def test_reset(self):
        self.assertEqual(self.gpu.reset_offsets(), (0, 0))

    def test_noop(self):
        self.assertEqual(self.gpu.apply_offsets(60, 0), (60, 0))
        self.gpu.set_core_offset.assert_not_called()
        self.gpu.set_memory_offset.assert_not_called()

    def test_clocks(self):
        self.gpu.lib = Mock()
        def read(handle, kind, ptr):
            ptr._obj.value = {0: 2715, 2: 10501}[kind]
            return 0
        self.gpu.lib.nvmlDeviceGetClockInfo.side_effect = read
        self.assertEqual(self.gpu.get_current_clocks(), (2715, 10501))
