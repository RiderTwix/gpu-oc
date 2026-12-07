# SPDX-License-Identifier: GPL-3.0-or-later
import unittest
from unittest.mock import patch, MagicMock
from contextlib import nullcontext
from gpu_config import parse_config, process_config, generate_config
from nvml import NVMLError

A = 'GPU-f08d704b-90a2-cd44-2f11-9f0e80dfc6f0'
B = A[:-1] + '1'
TEXT = f'# Test GPU\n[{A}]\ncore_offset = 200\nmemory_offset = 100\n'

class TestConfig(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(parse_config(TEXT), {A: (200, 100)})

    def test_invalid(self):
        for text in ('', TEXT + TEXT, TEXT + 'unknown=1\n', TEXT.replace('100', '1.5'), TEXT.replace('memory_offset', 'other'), '[DEFAULT]\n' + TEXT, TEXT + TEXT.replace(A, 'GPU-' + A[4:].upper()), TEXT.replace('100', '%(x)s')):
            with self.subTest(text=text), self.assertRaises(ValueError):
                parse_config(text)

    def test_generate(self):
        with patch('gpu_config.NVML') as factory:
            factory._validate_uuid.side_effect = lambda x: None
            gpu = factory.return_value.__enter__.return_value
            gpu.list_devices.return_value = [(0, 'Test GPU', A)]
            gpu.get_core_offset.return_value = 200
            gpu.get_memory_offset.return_value = 100
            text = generate_config()
            self.assertIn('# Test GPU\n[' + A + ']', text)
            self.assertEqual(parse_config(text), {A: (200, 100)})

    def device(self, uuid):
        gpu = MagicMock()
        gpu.get_uuid.return_value = uuid
        gpu.get_core_limits.return_value = (-1000, 1000)
        gpu.get_memory_limits.return_value = (-2000, 6000)
        gpu.apply_offsets.return_value = (200, 100)
        return gpu

    def test_validate_no_write(self):
        gpu = self.device(A)
        with patch('gpu_config.NVML', return_value=nullcontext(gpu)):
            self.assertEqual(process_config({A: (200, 100)}), 1)
        gpu.apply_offsets.assert_not_called()

    def test_missing_gpu_no_write(self):
        gpu = self.device(A)
        with patch('gpu_config.NVML', side_effect=[nullcontext(gpu), NVMLError('missing')]), patch('gpu_config.os.geteuid', return_value=0), patch('gpu_config.gpu_write_lock', side_effect=lambda u: nullcontext()):
            with self.assertRaises(NVMLError):
                process_config({A: (200, 100), B: (200, 100)}, apply=True)
        gpu.apply_offsets.assert_not_called()

    def test_invalid_second_gpu_no_write(self):
        a, b = self.device(A), self.device(B)
        with patch('gpu_config.NVML', side_effect=[nullcontext(a), nullcontext(b)]), patch('gpu_config.os.geteuid', return_value=0), patch('gpu_config.gpu_write_lock', side_effect=lambda u: nullcontext()):
            with self.assertRaises(ValueError):
                process_config({A: (200, 100), B: (200, 6001)}, apply=True)
        a.apply_offsets.assert_not_called()
        b.apply_offsets.assert_not_called()

    def test_apply(self):
        gpu = self.device(A)
        with patch('gpu_config.NVML', return_value=nullcontext(gpu)), patch('gpu_config.os.geteuid', return_value=0), patch('gpu_config.gpu_write_lock', return_value=nullcontext()) as lock:
            self.assertEqual(process_config({A: (200, 100)}, apply=True), 1)
            lock.assert_called_once_with(A)
        gpu.apply_offsets.assert_called_once_with(200, 100)

    def test_nonroot(self):
        with patch('gpu_config.os.geteuid', return_value=1000), patch('gpu_config.NVML') as factory:
            with self.assertRaises(PermissionError):
                process_config({A: (200, 100)}, apply=True)
            factory.assert_not_called()
