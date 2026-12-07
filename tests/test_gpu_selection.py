# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
import argparse
import ctypes as c
import io
import unittest
from contextlib import redirect_stdout, redirect_stderr
from unittest.mock import Mock, patch
from nvml import NVML, NVMLError
from validation import validate_gpu
from gpu_oc import main

UUID = 'GPU-f08d704b-90a2-cd44-2f11-9f0e80dfc6f0'

class TestGPUSelection(unittest.TestCase):
    def setUp(self):
        self.lib = Mock()
        for name in ('nvmlInit_v2', 'nvmlShutdown', 'nvmlDeviceGetHandleByIndex_v2', 'nvmlDeviceGetHandleByUUID'):
            getattr(self.lib, name).return_value = 0
        self.lib.nvmlErrorString.return_value = b'Not found'
        patcher = patch('nvml.c.CDLL', return_value=self.lib)
        self.loader = patcher.start()
        self.addCleanup(patcher.stop)

    def test_index(self):
        with NVML(index=2):
            self.assertEqual(self.lib.nvmlDeviceGetHandleByIndex_v2.call_args.args[0].value, 2)
        self.lib.nvmlDeviceGetHandleByUUID.assert_not_called()

    def test_uuid(self):
        with NVML(uuid=UUID):
            self.assertEqual(self.lib.nvmlDeviceGetHandleByUUID.call_args.args[0], UUID.encode())
        self.lib.nvmlDeviceGetHandleByIndex_v2.assert_not_called()

    def test_missing_uuid_no_fallback(self):
        self.lib.nvmlDeviceGetHandleByUUID.return_value = 6
        with self.assertRaises(NVMLError):
            NVML(uuid=UUID)
        self.lib.nvmlDeviceGetHandleByIndex_v2.assert_not_called()
        self.lib.nvmlShutdown.assert_called_once()

    def test_invalid_uuid_before_load(self):
        with self.assertRaises(ValueError):
            NVML(uuid='GPU-invalid')
        self.loader.assert_not_called()

    def test_empty_list(self):
        self.lib.nvmlDeviceGetCount_v2.return_value = 0
        with NVML(enumerate_only=True) as session:
            self.assertEqual(session.list_devices(), [])
            with self.assertRaises(NVMLError):
                session.get_name()
        self.lib.nvmlDeviceGetHandleByIndex_v2.assert_not_called()

    def test_list_two_devices(self):
        def count(ptr):
            ptr._obj.value = 2
            return 0
        def handle(index, ptr):
            ptr._obj.value = index.value + 1
            return 0
        def name(handle, buf, size):
            buf.value = f'GPU {handle.value}'.encode()
            return 0
        def uuid(handle, buf, size):
            buf.value = UUID.encode()
            return 0
        self.lib.nvmlDeviceGetCount_v2.side_effect = count
        self.lib.nvmlDeviceGetHandleByIndex_v2.side_effect = handle
        self.lib.nvmlDeviceGetName.side_effect = name
        self.lib.nvmlDeviceGetUUID.side_effect = uuid
        with NVML(enumerate_only=True) as session:
            self.assertEqual(session.list_devices(), [(0, 'GPU 1', UUID), (1, 'GPU 2', UUID)])

    def test_parser(self):
        self.assertEqual(validate_gpu('0'), 0)
        self.assertEqual(validate_gpu(UUID), UUID)
        for value in ('-1', '+1', '4294967296', 'GPU-invalid', '１', ' 0', ''):
            with self.subTest(value=value), self.assertRaises(argparse.ArgumentTypeError):
                validate_gpu(value)

    def test_cli_uuid(self):
        with patch('gpu_oc.NVML') as factory, patch('gpu_oc.configure_logging'), patch('sys.argv', ['gpu-oc', '--gpu', UUID, 'status']), redirect_stdout(io.StringIO()):
            device = factory.return_value.__enter__.return_value
            device.get_current_clocks.return_value = (2715, 10501)
            device.get_core_offset.return_value = 60
            device.get_memory_offset.return_value = 0
            self.assertEqual(main(), 0)
            factory.assert_called_once_with(uuid=UUID)

    def test_cli_list(self):
        with patch('gpu_oc.NVML') as factory, patch('gpu_oc.configure_logging'), patch('sys.argv', ['gpu-oc', 'list']), redirect_stdout(io.StringIO()) as output:
            factory.return_value.__enter__.return_value.list_devices.return_value = [(0, 'Test GPU', UUID)]
            self.assertEqual(main(), 0)
            factory.assert_called_once_with(enumerate_only=True)
            self.assertIn(UUID, output.getvalue())

    def test_cli_invalid_selection(self):
        for args in (['--gpu', 'bad', 'status'], ['--gpu', '0', 'list']):
            with patch('gpu_oc.NVML') as factory, patch('sys.argv', ['gpu-oc'] + args), redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                main()
            self.assertEqual(error.exception.code, 2)
            factory.assert_not_called()
