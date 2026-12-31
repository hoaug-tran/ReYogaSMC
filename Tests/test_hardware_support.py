# SPDX-License-Identifier: GPL-2.0-only
"""Profile trust boundaries and report recovery, without firmware calls."""

import contextlib
import copy
import hashlib
import importlib.util
import io
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

try:
    from .source_tools import normalized_code
except ImportError:
    from source_tools import normalized_code

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Scripts'))
SPEC = importlib.util.spec_from_file_location('hardware_support', ROOT / 'Scripts/hardware_support.py')
support = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(support)


# Declarations of a Legion 7 16ACHg6 DSDT that the reviewed bridge and the EC port check rely on.
LEGION_DSDT = '''/*
 *     OEM ID           "LENOVO"
 */
DefinitionBlock ("", "DSDT", 1, "LENOVO", "CB-01   ", 0x00000001)
{
    Scope (_SB)
    {
        Method (GBMD, 0, NotSerialized) { Return (Zero) }
        Method (SBMC, 1, NotSerialized) { }
        Device (PCI0)
        {
            Device (LPC0)
            {
                Device (EC0)
                {
                    Name (_HID, EisaId ("PNP0C09") /* Embedded Controller Device */)  // _HID: Hardware ID
                    Method (_CRS, 0, NotSerialized)  // _CRS: Current Resource Settings
                    {
                        Name (BFFR, ResourceTemplate ()
                        {
                            IO (Decode16,
                                0x0062,             // Range Minimum
                                0x0062, 0x00, 0x01, )
                            IO (Decode16,
                                0x0066,             // Range Minimum
                                0x0066, 0x00, 0x01, )
                        })
                        Return (BFFR)
                    }
                    OperationRegion (ERAX, SystemMemory, 0xFE00D400, 0xFF)
                    Field (ERAX, ByteAcc, Lock, Preserve)
                    {
                        FANS,   8, BTSM,   1, SPMO,   4, Offset (0x20), LCON,   1, QCHO,   1, QCBX,   1,
                        CPUT,   8, GPUT,   8, FA2S,   8
                    }
                }
            }
        }
        Device (WMI0) { Method (WMB2, 3, NotSerialized) { } }
    }
}
'''


class HardwareSupportTests(unittest.TestCase):
    def report(self, *arguments, inventory=None, **patches):
        """Run the command line tool in process with a given inventory and return its status and report."""
        with tempfile.TemporaryDirectory() as directory:
            output = pathlib.Path(directory) / 'report'
            patches['inventory'] = lambda *_: inventory or {}
            with patch.multiple(support, **patches), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                status = support.main([*map(str, arguments), '--output', str(output), '--offline'])
            self.assertTrue(output.with_suffix('.zip').is_file())
            return status, json.loads((output / 'report.json').read_text(encoding='utf-8'))

    def legion_table(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        table = pathlib.Path(directory.name) / 'DSDT.dsl'
        table.write_text(LEGION_DSDT, encoding='utf-8')
        return table

    def test_bridge_needs_the_table_identity_and_every_field_it_reads(self):
        def selected(source, **identity):
            profile = support.select_bridge_profile(source, [], **identity)
            return profile and profile['id']

        self.assertEqual(selected(LEGION_DSDT), 'legion7-16achg6-gkcn')
        self.assertEqual(selected(LEGION_DSDT, machine='82N6', bios='GKCN'), 'legion7-16achg6-gkcn')
        self.assertIsNone(selected(LEGION_DSDT, machine='82JW', bios='GKCN'))
        self.assertIsNone(selected(LEGION_DSDT, machine='82N6', bios='H1CN'))
        for old, new in (
            ('"CB-01   "', '"CB-02   "'),
            ('LCON,', 'XCON,'),
            ('LCON,   1', '/* LCON,   1 */ XCON,   1'),
            ('Device (EC0)', 'Device (EC1)'),
            ('Device (PCI0)', 'Device (PC00)'),
        ):
            with self.subTest(new=new):
                self.assertIn(old, LEGION_DSDT)
                self.assertIsNone(selected(LEGION_DSDT.replace(old, new)))

    def test_ec_ports_must_belong_to_the_embedded_controller(self):
        self.assertTrue(support.declares_standard_ec(LEGION_DSDT))
        for source in (
            'PNP0C09 0x62 0x66',
            LEGION_DSDT.replace('0x0066', '0x006C'),
            LEGION_DSDT.replace('PNP0C09', 'PNP0C0A'),
            # The ports belong to another device and the EC only has fields at those offsets.
            'Device (EC0) { Name (_HID, "PNP0C09") Field (E, ByteAcc) { Offset (0x62), A, 8, Offset (0x66), B, 8 } }'
            ' Device (KBC) { Name (_CRS, ResourceTemplate () { IO (Decode16, 0x62, 0x62, 1, 1, )'
            ' IO (Decode16, 0x66, 0x66, 1, 1, ) }) }',
        ):
            self.assertFalse(support.declares_standard_ec(source))
        self.assertTrue(
            support.declares_standard_ec(
                'Scope (\\_SB) { Device (EC0) { Name (_HID, EisaId ("PNP0C09")) Name (_CRS, ResourceTemplate () {'
                ' FixedIO (0x0062, 0x01, ) FixedIO (0x0066, 0x01, ) }) } }'
            )
        )

    def test_supplied_tables_never_authorize_a_live_ec_read(self):
        import ec_reader

        table = self.legion_table()

        def local_tables(args, tables, report):
            return [pathlib.Path(shutil.copy2(table, tables))]

        for arguments, patches, allowed in (
            (['--acpi', table], {}, False),
            (['--dsdt', table], {}, False),
            ([], {'collect_tables': local_tables}, True),
        ):
            with self.subTest(arguments=arguments), patch.object(
                ec_reader, 'collect', return_value={'status': 'collected'}
            ) as collect:
                self.report(*arguments, '--ec-read', '--source-only', **patches)
                self.assertIs(collect.call_args.args[1], allowed)

    def test_failed_bridge_compiler_keeps_the_report(self):
        table = self.legion_table()
        status, report = self.report('--acpi', table, '--iasl', table.with_name('missing-iasl'))
        self.assertEqual(status, 1)
        self.assertEqual(report['generation']['status'], 'generated')
        self.assertFalse(report['coverage']['compiler_available'])

        def run(command, cwd=None):
            if '-tc' in command:
                raise subprocess.TimeoutExpired(command, 180)
            return {'status': 0, 'stdout': '', 'stderr': ''}

        status, report = self.report('--acpi', table, '--iasl', table, run=run)
        self.assertEqual(status, 1)
        self.assertIsNone(report['generation']['compile']['status'])
        self.assertIn('timed out', report['generation']['compile']['reason'])
        self.assertEqual([error['stage'] for error in report['errors']], ['compile'])

    def test_failed_windows_collector_is_an_error(self):
        for windows, reason in (
            ({'status': 'failed', 'reason': 'timed out after 300 seconds'}, 'timed out'),
            ({'classes': [], 'process_status': 1}, 'status 1'),
            ({'classes': [], 'process_status': 0}, None),
        ):
            with self.subTest(windows=windows):
                inventory = {'platform': 'Windows', 'windows': windows}
                status, report = self.report(
                    '--windows-live', '--dsdt', self.legion_table(), '--source-only', inventory=inventory
                )
                self.assertEqual(status, 1 if reason else 0)
                self.assertEqual(report['inventory']['windows'], windows)
                errors = [error['reason'] for error in report['errors'] if error['stage'] == 'windows_inventory']
                self.assertEqual(len(errors), 1 if reason else 0)
                if reason:
                    self.assertIn(reason, errors[0])

    def test_coverage_lists_only_collected_evidence_and_import_keeps_it(self):
        table = self.legion_table()
        inventory = {'platform': 'Windows', 'windows': {'probes': [{'status': 'collected'}, {'status': 'failed'}]}}
        _, exported = self.report('--acpi', table, '--source-only', inventory=inventory)
        self.assertIn('Windows getter results', exported['coverage']['collected'])
        self.assertIn('ACPI source declarations', exported['coverage']['collected'])
        self.assertNotIn('EC snapshot', exported['coverage']['collected'])
        _, runtime = self.report(
            '--source-only', inventory={'platform': 'Darwin'}, collect_tables=lambda args, tables, report: []
        )
        self.assertEqual(runtime['coverage']['collected'], ['OS inventory'])

        exported['ec'] = {'status': 'collected'}
        for data, wmi, ec in (
            (exported, True, True),
            (
                {'inventory': {'windows': {'probes': [{'status': 'failed'}]}}, 'ec': {'status': 'unavailable'}},
                False,
                False,
            ),
            ({'live_wmi_results': [1], 'live_ec_dump': [1]}, True, True),
        ):
            source = table.with_name('previous.json')
            source.write_text(json.dumps(data), encoding='utf-8')
            _, report = self.report('--acpi', table, '--source-only', '--windows-report', source)
            evidence = report['windows_evidence']
            self.assertEqual((evidence['live_wmi_present'], evidence['live_ec_present']), (wmi, ec))

    def test_existing_compiler_is_used_without_download(self):
        with patch.object(support.shutil, 'which', return_value='/existing/iasl'), patch.object(
            support, 'download'
        ) as download:
            self.assertEqual(support.compiler(), pathlib.Path('/existing/iasl'))
            download.assert_not_called()

    def test_macos_compiler_download_cache_and_offline_policy(self):
        with tempfile.TemporaryDirectory() as directory:
            data = b'fixture compiler'
            item = {'url': 'https://example.invalid/iasl', 'sha256': hashlib.sha256(data).hexdigest()}
            lock = {'release': 'fixture', 'Darwin': {'iasl': item}}
            cache = pathlib.Path(directory)

            def download(_, target):
                target.write_bytes(data)

            with patch.object(support, 'CACHE', cache), patch.object(
                support.shutil, 'which', return_value=None
            ), patch.object(support.platform, 'system', return_value='Darwin'), patch.object(
                support.json, 'loads', return_value=lock
            ), patch.object(
                support, 'download', side_effect=download
            ) as fetch:
                with self.assertRaisesRegex(ValueError, 'offline'):
                    support.compiler(offline=True)
                fetch.assert_not_called()
                compiler = support.compiler()
                self.assertEqual(compiler.read_bytes(), data)
                self.assertEqual(fetch.call_count, 1)
                self.assertEqual(support.compiler(offline=True), compiler)
                self.assertEqual(support.compiler(), compiler)
                self.assertEqual(fetch.call_count, 1)
                compiler.write_bytes(b'preserve corrupt cache')
                with self.assertRaisesRegex(ValueError, 'checksum'):
                    support.compiler()
                self.assertEqual(compiler.read_bytes(), b'preserve corrupt cache')
                self.assertEqual(fetch.call_count, 1)

    def test_app_and_cli_pin_the_same_macos_compiler(self):
        item = json.loads((ROOT / 'Scripts/acpica.json').read_text(encoding='utf-8'))['Darwin']['iasl']
        source = (ROOT / 'ReYogaSMCApp/Hardware/ACPI/IASLCompiler.swift').read_text(encoding='utf-8')
        self.assertEqual(re.search(r'static let downloadURL = "([^"]+)"', source).group(1), item['url'])
        self.assertEqual(re.search(r'static let sha256 = "([^"]+)"', source).group(1), item['sha256'])

    def test_report_pipeline_retains_sources_and_rejects_overwrite(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / 'DSDT.dsl'
            source.write_text('DefinitionBlock ("", "DSDT", 2, "TEST", "TEST", 1) {}', encoding='utf-8')
            output = root / 'export'
            command = [
                sys.executable,
                str(ROOT / 'Scripts/hardware_support.py'),
                '--acpi',
                str(source),
                '--output',
                str(output),
                '--offline',
                '--source-only',
            ]
            with patch.object(support, 'inventory', return_value={}):
                args = support.parse_arguments(command[2:])
                tables = root / 'tables'
                tables.mkdir()
                report = {'errors': [], 'excluded_tables': [], 'acpi': []}
                inputs = support.collect_tables(args, tables, report)
                sources, combined = support.analyze_tables([], tables, report)
            self.assertEqual(len(inputs), 1)
            self.assertEqual(sources, inputs)
            self.assertEqual(combined, source.read_text(encoding='utf-8'))
            self.assertEqual(report['acpi'][0]['normalized_sha256'], support.normalized_hash(combined))
            output.mkdir()
            sentinel = output / 'keep.txt'
            sentinel.write_text('existing report', encoding='utf-8')
            result = subprocess.run(command, capture_output=True, text=True, timeout=30)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(sentinel.read_text(encoding='utf-8'), 'existing report')

    def test_reviewed_legion_battery_mapping_does_not_swap_charge_modes(self):
        profile = json.loads((ROOT / 'HardwareProfiles/legion7-16achg6.json').read_text(encoding='utf-8'))
        # Lenovo Storage uses BTSM/bit 5; Quick uses QCHO/bit 2.
        samples = [(0x10060020, True, False), (0x10060204, False, True), (0x10060000, False, False)]
        for raw, conservation, rapid in samples:
            self.assertEqual(bool(raw & profile['battery_conservation_mask']), conservation)
            self.assertEqual(bool(raw & profile['battery_rapidcharge_mask']), rapid)
        self.assertEqual(profile['battery_conservation_mask'] & profile['battery_rapidcharge_mask'], 0)

    def test_battery_commands_change_the_same_state_that_is_read(self):
        profile = json.loads((ROOT / 'HardwareProfiles/legion7-16achg6.json').read_text(encoding='utf-8'))

        # SBMC writes from the DSDT; Storage/Quick semantics from Toolkit and LenovoLegionLinux.
        def sbmc(command, qcho, btsm):
            if command == 3:
                btsm = True
            elif command == 5:
                btsm = False
            elif command == 7:
                qcho, btsm = True, False
            elif command == 8:
                qcho = False
            else:
                self.fail('Unreviewed battery command')
            return (4 if qcho else 0) | (32 if btsm else 0)

        for mode, mask, initial in [('conservation', 32, (False, False)), ('rapidcharge', 4, (False, True))]:
            enabled = sbmc(profile[f'battery_{mode}_on'], *initial)
            self.assertTrue(enabled & mask)
            disabled = sbmc(profile[f'battery_{mode}_off'], bool(enabled & 4), bool(enabled & 32))
            self.assertFalse(disabled & mask)
        self.assertFalse(sbmc(profile['battery_rapidcharge_on'], False, True) & 32)
        self.assertEqual((profile['battery_conservation_on'], profile['battery_conservation_off']), (3, 5))
        self.assertEqual((profile['battery_rapidcharge_on'], profile['battery_rapidcharge_off']), (7, 8))
        self.assertEqual(profile['battery_conservation_capability_mask'], 0)
        self.assertEqual(profile['battery_rapidcharge_capability_mask'], 1 << 17)
        self.assertEqual(profile['battery_mapping_version'], 4)
        bridge = support.render(profile)
        for method, key in [
            ('RYCO', 'conservation_on'),
            ('RYCF', 'conservation_off'),
            ('RYRO', 'rapidcharge_on'),
            ('RYRF', 'rapidcharge_off'),
        ]:
            self.assertIn(f'Method ({method}, 0, Serialized) {{ Return ({profile["battery_" + key]}) }}', bridge)

    def test_unrelated_firmware_table_is_not_exported(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / 'MSDM.aml'
            path.write_bytes(b'MSDM' + b'private-license-data')
            self.assertEqual(support.table_signature(path), 'MSDM')
            output = pathlib.Path(tmp) / 'report'
            result = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / 'Scripts/hardware_support.py'),
                    '--acpi',
                    str(path),
                    '--output',
                    str(output),
                    '--offline',
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads((output / 'report.json').read_text(encoding='utf-8'))
            self.assertTrue(report['excluded_tables'])
            self.assertEqual(list((output / 'tables').iterdir()), [])

    def test_static_field_offsets_do_not_cross_dynamic_lengths(self):
        source = """/* first line
        second line */
        OperationRegion (ERAM, SystemMemory, 0x1000, 0x100)
        Field (ERAM, ByteAcc, NoLock, Preserve) {
            Offset (0x10), STAT, 1, , 3, FLAG, 4,
            DYN0, SIZE, NEXT, 8, Offset (0x20), RPM0, 16
        }"""
        fields = {item['name']: item for item in support.scan(source)['fields']}
        self.assertEqual(fields['FLAG']['byte_offset'], 0x10)
        self.assertEqual(fields['FLAG']['bit_in_byte'], 4)
        self.assertIsNone(fields['NEXT']['bit_offset'])
        self.assertEqual(fields['RPM0']['declared_memory_address'], '0x1020')
        self.assertEqual(fields['STAT']['declaration_line'], 4)

    def test_wmi_guid_endianness_and_event_flags(self):
        import uuid

        guid = uuid.UUID('8c5b9127-ecd4-4657-980f-851019f99ca5')
        row = guid.bytes_le + b'BA' + bytes([1, 2])
        text = ', '.join(hex(x) for x in row)
        result = support.decode_wdg([text])[0]
        self.assertEqual(result['guid'], str(guid))
        self.assertEqual(result['object_id'], 'BA')
        self.assertTrue(result['method'])
        self.assertFalse(result['event'])

    def test_matching_profile_requires_all_patterns(self):
        source = 'Method (GBMD, 0, NotSerialized) { Return (Zero) }'
        profile = {'required_patterns': ['GBMD', 'MISSING_PATTERN']}
        with self.assertRaises(ValueError):
            support.match_profile(source, [profile])
        valid = {'required_patterns': ['GBMD']}
        self.assertEqual(support.match_profile(source, [valid]), valid)

    def test_identity_and_required_interface_both_must_match(self):
        source = 'Method (GBMD, 0, NotSerialized) { Return (Zero) }'
        profile = {'required_patterns': ['SBMC']}
        with self.assertRaises(ValueError):
            support.match_profile(source, [profile])

    def test_ambiguous_firmware_is_rejected(self):
        source = 'Method (GBMD, 0) {}'
        profile = {'required_patterns': ['GBMD']}
        with self.assertRaises(ValueError):
            support.match_profile(source, [profile, profile])

    def test_bridge_exports_readonly_and_rejects_retired_write_keys(self):
        complete = json.loads((ROOT / 'HardwareProfiles/legion7-16achg6.json').read_text(encoding='utf-8'))
        fixture = copy.deepcopy(complete)
        synthetic_source = 'Method (GBMD, 0, NotSerialized) { Return (Zero) }'
        fixture['required_patterns'] = [r'Method \(GBMD, 0']

        telemetry = json.loads((ROOT / 'HardwareProfiles/ideapad-gaming3-gen5.json').read_text(encoding='utf-8'))

        with tempfile.TemporaryDirectory() as tmp:
            tmp_root = pathlib.Path(tmp)
            hp_dir = tmp_root / 'HardwareProfiles'
            hp_dir.mkdir(parents=True)
            shutil.copy(
                ROOT / 'HardwareProfiles/SSDT-ReYoga-readonly.template.dsl',
                hp_dir / 'SSDT-ReYoga-readonly.template.dsl',
            )
            (hp_dir / 'telemetry-only.json').write_text(json.dumps(telemetry), encoding='utf-8')

            with patch.object(support, 'ROOT', tmp_root):
                self.assertEqual(support.profiles(), [])
                (hp_dir / 'legion-fixture.json').write_text(json.dumps(fixture), encoding='utf-8')
                candidates = support.profiles()
                self.assertEqual(len(candidates), 1)
                self.assertEqual(candidates[0]['id'], fixture['id'])
                self.assertEqual(support.match_profile(synthetic_source, candidates), fixture)

                source = support.render(candidates[0])
                self.assertNotIn('{{', source)
                self.assertIn('Return (0x52590101)', source)
                for forbidden in ('OperationRegion', 'RYVW', 'RYFS', 'RYFA', 'RYFF', 'RYER', '0x52590102'):
                    self.assertNotIn(normalized_code(forbidden), normalized_code(source))

                for key, value in (
                    ('verified_writes', 0),
                    ('verified_writes', 1),
                    ('bridge_kind', 'raw-offsets'),
                    ('offsets', {'fan1': 0x140}),
                ):
                    bad = copy.deepcopy(fixture)
                    bad[key] = value
                    with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                        support.render(bad)

    def test_legion_review_exports_only_named_field_reads(self):
        profile = next(p for p in support.profiles() if p['id'] == 'legion7-16achg6-gkcn')
        source = ' '.join(
            [
                'OEM ID "LENOVO"',
                'OperationRegion (ERAX, SystemMemory, 0xFE00D400, 0xFF)',
                'Method (WMB2, 3, NotSerialized)',
                'Method (GBMD, 0, NotSerialized)',
                'Method (SBMC, 1, NotSerialized)',
                'QCBX, 1 QCHO, 1 BTSM, 1 CPUT, 8 GPUT, 8 FANS, 8 FA2S, 8 SPMO, 4',
            ]
        )
        self.assertEqual(support.match_profile(source, [profile]), profile)
        with self.assertRaises(ValueError):
            support.match_profile('OEM ID "OTHER"', [profile])
        bridge = support.render(profile)
        for token in ('OperationRegion', 'RYFS', 'RYFA', 'RYFF', 'RYVW', 'RYER', 'NCMD', '0xFE00D400'):
            self.assertNotIn(normalized_code(token), normalized_code(bridge))
        self.assertIn('Return (0x52590101)', bridge)
        for field in ('FANS', 'FA2S', 'CPUT', 'GPUT'):
            self.assertIn('.' + field + ', FieldUnitObj)', bridge)
        self.assertIn('Return (FANS * 100)', bridge)
        for bad_value in (0, 1):
            with self.assertRaises(ValueError):
                support.render(dict(profile, verified_writes=bad_value))

    def test_unknown_device_and_bad_compiler_still_export_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Minimal DSDT with a firmware identity that is not supported; its checksum is deliberately wrong.
            table = bytearray(36)
            table[:4] = b'DSDT'
            table[4:8] = (36).to_bytes(4, 'little')
            table[8] = 2
            table[9] = (1 - sum(table)) % 256
            input_file = root / 'DSDT.aml'
            input_file.write_bytes(table)
            output = root / 'report'
            result = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / 'Scripts/hardware_support.py'),
                    '--acpi',
                    str(input_file),
                    '--output',
                    str(output),
                    '--iasl',
                    str(root / 'missing-iasl'),
                    '--offline',
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(result.returncode, 1, result.stderr)
            report = json.loads((output / 'report.json').read_text(encoding='utf-8'))
            self.assertEqual(report['generation']['status'], 'unmatched')
            self.assertEqual(report['acpi'][0]['sha256'], hashlib.sha256(table).hexdigest())
            self.assertTrue(report['acpi'][0]['valid_header'])
            self.assertTrue(report['errors'])
            self.assertTrue(output.with_suffix('.zip').is_file())
            self.assertFalse(list(output.glob('SSDT-*.dsl')))

    def test_windows_summary_counts_answers_and_denials(self):
        report = {
            'inventory': {
                'platform': 'Windows',
                'privileges': {'administrator': False, 'pawnio_installed': True},
                'windows': {
                    'computer': {'Manufacturer': 'LENOVO', 'Model': '82N6'},
                    'bios': {
                        'SMBIOSBIOSVersion': 'GKCN65WW',
                        'EmbeddedControllerMajorVersion': 1,
                        'EmbeddedControllerMinorVersion': 65,
                    },
                    'classes': ['A', 'B'],
                    'instances': [{'status': 'collected'}, {'status': 'failed', 'reason': 'Access denied '}],
                    'probes': [
                        {'status': 'collected'},
                        {'status': 'failed', 'reason': 'Access denied '},
                        {'status': 'failed', 'reason': 'Invalid object '},
                    ],
                },
            },
            'coverage': {'table_count': 3},
            'disassembly': {},
            'ec': {'status': 'unavailable', 'reason': 'Access denied'},
            'generation': {'status': 'unmatched'},
        }
        result = support.windows_results(report)
        self.assertEqual(result['getters'], {'collected': 1, 'failed': 2, 'denied': 1, 'total': 3})
        self.assertEqual(result['instances']['denied'], 1)
        lines = support.summary_lines(report)
        self.assertIn('Model: LENOVO 82N6, BIOS GKCN65WW, EC firmware 1.65', lines)
        self.assertIn('Administrator: no, PawnIO installed: yes', lines)
        self.assertIn('WMI: 2 classes, 1/2 instances read, 1/3 getter calls answered', lines)
        self.assertIn('EC snapshot: unavailable: Access denied', lines)

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS registry inventory')
    def test_macos_inventory_reads_driver_state_without_exported_copies(self):
        report = support.inventory()
        self.assertIn('loaded_kexts', report['probes'])
        for service in report['services']:
            self.assertFalse(support.EXPORTED_PROPERTIES & service['properties'].keys())

    def test_macos_inventory_survives_missing_tools(self):
        def fake(command, **_):
            if command[0] in ('kmutil', 'nvram'):
                raise FileNotFoundError(command[0])
            if command[0] == 'ioreg':
                return subprocess.CompletedProcess(command, 0, b'', b'')
            return subprocess.CompletedProcess(command, 0, b'out', b'')

        with patch.object(support.platform, 'system', return_value='Darwin'), patch.object(
            support.subprocess, 'run', side_effect=fake
        ):
            report = support.inventory()
        self.assertIsNone(report['probes']['loaded_kexts']['status'])
        self.assertIn('kmutil', report['probes']['loaded_kexts']['reason'])
        self.assertEqual(report['services'], [])

    def test_fingerprint_preserves_quoted_data(self):
        self.assertNotEqual(support.normalized_hash('Name (X, "a b")'), support.normalized_hash('Name (X, "ab")'))
        self.assertEqual(
            support.normalized_hash('Name (X, "a // b") /* ignored */'), support.normalized_hash('Name(X,"a // b")')
        )


if __name__ == '__main__':
    unittest.main()
