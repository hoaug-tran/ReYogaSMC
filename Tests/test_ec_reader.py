# SPDX-License-Identifier: GPL-2.0-only
"""Verify EC transaction boundaries without accessing hardware."""

import importlib.util
import pathlib
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    'ec_reader', pathlib.Path(__file__).resolve().parents[1] / 'Scripts/ec_reader.py'
)
ec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ec)


class ECReaderTests(unittest.TestCase):
    def test_read_sends_only_read_command_and_address(self):
        statuses = iter([0, 0, 1])
        writes = []

        def read(port):
            return next(statuses) if port == 0x66 else 0xA5

        self.assertEqual(ec.read_byte(read, lambda *args: writes.append(args), 0x37), 0xA5)
        self.assertEqual(writes, [(0x66, 0x80), (0x62, 0x37)])

    def test_pending_response_is_not_consumed(self):
        writes = []
        with self.assertRaises(TimeoutError):
            ec.read_byte(lambda _: 1, lambda *args: writes.append(args), 0, timeout=0.002)
        self.assertEqual(writes, [])

    def test_missed_response_is_read_again(self):
        class Backend:
            def __init__(self, _):
                pass

            def read_port(self, _):
                return 0

            def write_port(self, *_):
                pass

            def close(self):
                pass

        results = [TimeoutError('missed')] + list(range(256))
        with tempfile.TemporaryDirectory() as directory, patch.object(
            ec.platform, 'system', return_value='Windows'
        ), patch.object(ec, 'module_binary', return_value=b'module'), patch.object(ec, 'PawnEC', Backend), patch.object(
            ec, 'read_byte', side_effect=results
        ):
            result = ec.collect(pathlib.Path(directory), True, True)
            self.assertEqual(result['status'], 'collected')
            self.assertEqual(result['controllers'][0]['bytes'], list(range(256)))
            self.assertTrue((pathlib.Path(directory) / 'ec-0.bin').exists())

    def test_undeclared_ports_never_open_the_driver(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(
            ec.platform, 'system', return_value='Windows'
        ), patch.object(ec, 'PawnEC') as backend, patch.object(ec, 'module_binary') as module:
            result = ec.collect(pathlib.Path(directory), False, True)
        self.assertEqual(result['status'], 'unavailable')
        self.assertIn('own disassembled ACPI tables', result['reason'])
        backend.assert_not_called()
        module.assert_not_called()

    def test_invalid_offset_cannot_reach_ports(self):
        with self.assertRaises(ValueError):
            ec.read_byte(lambda _: self.fail(), lambda *_: self.fail(), 256)

    def test_failed_byte_is_null_and_scan_stops(self):
        class Backend:
            def __init__(self, _):
                self.closed = False

            def read_port(self, _):
                return 0

            def write_port(self, *_):
                pass

            def close(self):
                self.closed = True

        with tempfile.TemporaryDirectory() as directory, patch.object(
            ec.platform, 'system', return_value='Windows'
        ), patch.object(ec, 'module_binary', return_value=b'module'), patch.object(ec, 'PawnEC', Backend), patch.object(
            ec, 'read_byte', side_effect=[0] + [TimeoutError('busy')] * ec.READ_ATTEMPTS
        ) as read:
            result = ec.collect(pathlib.Path(directory), True, True)
            self.assertEqual(result['status'], 'partial')
            self.assertEqual(result['controllers'][0]['bytes'][:3], [0, None, None])
            self.assertEqual(read.call_count, 1 + ec.READ_ATTEMPTS)
            self.assertFalse(list(pathlib.Path(directory).glob('*.bin')))
