# SPDX-License-Identifier: GPL-3.0-or-later
"""Hardware-independent transaction tests."""
import unittest
from unittest.mock import Mock
from nvml import NVML, NVMLError

class TestTransactions(unittest.TestCase):
    def setUp(self):
        self.gpu = NVML.__new__(NVML)
        self.gpu._initialized = True
        self.gpu.gpu = Mock()
        self.state = [60, 0]
        self.gpu._read_offsets = Mock(side_effect=self.read)
        self.gpu._write_offsets = Mock(side_effect=self.write)
        self.gpu.lib = Mock()
        self.gpu.lib.nvmlErrorString.return_value = b"Simulated failure"

    def read(self, handle, ptr):
        info = ptr._obj
        info.clockOffsetMHz = self.state[{0: 0, 2: 1}[info.type]]
        limits = {0: (-1000, 1000), 2: (-2000, 6000)}
        info.minClockOffsetMHz, info.maxClockOffsetMHz = limits[info.type]
        return 0

    def write(self, handle, ptr):
        info = ptr._obj
        self.state[{0: 0, 2: 1}[info.type]] = info.clockOffsetMHz
        return 0

    def test_success(self):
        self.assertEqual(self.gpu.apply_offsets(200, 100), (200, 100))

    def test_invalid_memory_no_write(self):
        with self.assertRaises(ValueError):
            self.gpu.apply_offsets(200, 6001)
        self.gpu._write_offsets.assert_not_called()

    def test_partial_write_rollback(self):
        def fail(handle, ptr):
            self.write(handle, ptr)
            return 4 if ptr._obj.type == 2 and ptr._obj.clockOffsetMHz == 100 else 0
        self.gpu._write_offsets.side_effect = fail
        with self.assertRaisesRegex(NVMLError, 'previous offsets verified'):
            self.gpu.apply_offsets(200, 100)
        self.assertEqual(self.state, [60, 0])

    def test_rollback_failure(self):
        def fail(handle, ptr):
            if ptr._obj.clockOffsetMHz == 200:
                return self.write(handle, ptr)
            return 4
        self.gpu._write_offsets.side_effect = fail
        with self.assertRaisesRegex(NVMLError, 'rollback NOT verified'):
            self.gpu.apply_offsets(200, 100)

    def test_mismatch(self):
        def skip_memory(handle, ptr):
            return 0 if ptr._obj.type == 2 else self.write(handle, ptr)
        self.gpu._write_offsets.side_effect = skip_memory
        with self.assertRaisesRegex(NVMLError, 'Verification mismatch'):
            self.gpu.apply_offsets(200, 100)
        self.assertEqual(self.state, [60, 0])

    def test_ignored_core_write_stops_before_memory(self):
        self.gpu._write_offsets.side_effect = None
        self.gpu._write_offsets.return_value = 0
        with self.assertLogs("nvml", level="ERROR"):
            with self.assertRaisesRegex(NVMLError, "Verification mismatch"):
                self.gpu.apply_offsets(200, 100)
        self.gpu._write_offsets.assert_called_once()
        self.assertEqual(self.gpu._write_offsets.call_args.args[1]._obj.type, 0)
        self.assertEqual(self.state, [60, 0])

    def test_read_failure_still_attempts_rollback(self):
        def read(handle, ptr):
            if self.gpu._write_offsets.call_count == 1:
                return 3
            return self.read(handle, ptr)
        self.gpu._read_offsets.side_effect = read
        with self.assertLogs("nvml", level="ERROR"):
            with self.assertRaisesRegex(NVMLError, "previous offsets verified"):
                self.gpu.apply_core_offset(200)
        self.assertEqual(self.state, [60, 0])
        self.assertEqual(self.gpu._write_offsets.call_count, 2)

    def test_persistent_read_failure_never_claims_verified_rollback(self):
        def read(handle, ptr):
            return 3 if self.gpu._write_offsets.called else self.read(handle, ptr)
        self.gpu._read_offsets.side_effect = read
        with self.assertLogs("nvml", level="ERROR"):
            with self.assertRaisesRegex(NVMLError, "rollback NOT verified"):
                self.gpu.apply_memory_offset(100)
        self.assertEqual(self.state, [60, 0])
        self.assertEqual(self.gpu._write_offsets.call_count, 2)

    def test_unrestorable_starting_offset_blocks_both_writes(self):
        self.state[1] = 6001
        with self.assertRaisesRegex(NVMLError, "cannot ensure rollback"):
            self.gpu.apply_offsets(200, 100)
        self.gpu._write_offsets.assert_not_called()

    def test_reset(self):
        self.assertEqual(self.gpu.reset_offsets(), (0, 0))

    def test_noop(self):
        self.assertEqual(self.gpu.apply_offsets(60, 0), (60, 0))
        self.gpu._write_offsets.assert_not_called()

    def test_clocks(self):
        self.gpu.lib = Mock()
        def read(handle, kind, ptr):
            ptr._obj.value = {0: 2715, 2: 10501}[kind]
            return 0
        self.gpu.lib.nvmlDeviceGetClockInfo.side_effect = read
        self.assertEqual(self.gpu.get_current_clocks(), (2715, 10501))
