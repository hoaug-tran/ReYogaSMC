# SPDX-License-Identifier: GPL-2.0-only
"""Native profiles must be reproducible and reject unreviewed or malformed input."""

import copy
import importlib.util
import json
import pathlib
import tempfile
import unittest
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("firmware_generator", ROOT / "Scripts/generate_firmware_profiles.py")
generator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(generator)


class FirmwareProfilesTests(unittest.TestCase):
    def setUp(self):
        self.profile = json.loads((ROOT / "HardwareProfiles/legion7-16achg6.json").read_text(encoding="utf-8"))

    def test_generated_header_is_current(self):
        profiles = [json.loads(path.read_text(encoding="utf-8")) for path in (ROOT / "HardwareProfiles").glob("*.json")]
        self.assertEqual(generator.render(profiles), generator.OUTPUT.read_text(encoding="utf-8"))

    def test_duplicate_profile_id_is_rejected(self):
        duplicate = copy.deepcopy(self.profile)
        with self.assertRaises(ValueError):
            generator.render([self.profile, duplicate])

    def test_duplicate_firmware_identity_is_rejected(self):
        duplicate = copy.deepcopy(self.profile)
        duplicate["id"] = "different-profile"
        with self.assertRaises(ValueError):
            generator.render([self.profile, duplicate])

    def test_unreviewed_profile_is_not_emitted(self):
        unreviewed = copy.deepcopy(self.profile)
        unreviewed["id"] = "unreviewed-profile"
        unreviewed["machine_types"] = ["ZZZZ"]
        unreviewed["bios_families"] = ["ZZZZ"]
        unreviewed.pop("native_telemetry")
        rendered = generator.render([self.profile, unreviewed])
        self.assertEqual(rendered, generator.render([self.profile]))

    def test_bad_units_and_fields_are_rejected(self):
        for field, scale in [("BAD!", 1), ("FANS", 0), ("FANS", -1), ("FANS", 1001), ("FANS", True), ("FANS", 1.5)]:
            with self.subTest(field=field, scale=scale):
                bad = copy.deepcopy(self.profile)
                bad["native_telemetry"][0] = {"field": field, "scale": scale}
                with self.assertRaises(ValueError):
                    generator.render([bad])

    def test_unrelated_profiles_do_not_enable_native_reads(self):
        unrelated = {"schema_version": 1, "kind": "rgb", "id": "unreviewed", "name": "Unreviewed"}
        self.assertEqual(generator.render([self.profile]), generator.render([self.profile, unrelated]))

    def test_incomplete_sensor_layout_is_rejected(self):
        self.profile["native_telemetry"].pop()
        with self.assertRaises(ValueError):
            generator.render([self.profile])

    def test_native_fields_use_reviewed_absolute_namespace(self):
        rendered = generator.render([self.profile])
        self.assertIn(self.profile["ec_path"].replace("\\", "\\\\") + ".FANS", rendered)
        self.profile["ec_path"] = "EC0"
        with self.assertRaises(ValueError):
            generator.render([self.profile])

    def test_shared_pci_ids_cannot_name_two_models(self):
        other = copy.deepcopy(self.profile)
        other.update(id="other-model", name="Other Lenovo", machine_types=["9999"])
        for profile in (self.profile, other):
            profile["pci_subsystem_ids"] = ["17aa:1234"]
        with self.assertRaises(ValueError):
            generator.render([self.profile, other])

    def test_shared_machine_type_cannot_name_two_models(self):
        other = copy.deepcopy(self.profile)
        other.update(id="other-model", name="Other Lenovo", bios_families=["ZZCN"], pci_subsystem_ids=[])
        with self.assertRaisesRegex(ValueError, 'machine type'):
            generator.render([self.profile, other])
        other['name'] = self.profile['name']
        self.assertIn('other-model', generator.render([self.profile, other]))

    def test_retired_mmio_and_write_keys_are_rejected(self):
        retired = {
            "verified_writes": 0,
            "ec_base": "0xFE00D400",
            "ec_size": "0x600",
            "curve_points_max": 10,
            "offsets": {"fan1": 0x140},
            "bridge_kind": "raw-offsets",
            "power_mode_field": "SPMO",
            "fan_command_method": "NCMD",
            "fan_fullspeed_command": 0x59,
            "fan_fullspeed_on": 1,
            "fan_fullspeed_off": 0,
        }
        for key, value in retired.items():
            bad = copy.deepcopy(self.profile)
            bad[key] = value
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "retired"):
                generator.render([bad])

    def test_generated_header_omits_mmio_and_write_flags(self):
        rendered = generator.render([self.profile])
        self.assertIn("legion7-16achg6-gkcn", rendered)
        self.assertIn("17aa:3a58", rendered)
        for token in ("verifiedWrites", "ecBase", "ecSize", "curvePointsMax"):
            self.assertNotIn(token, rendered)
        self.assertIn('"17aa:3a58", 1, 0xFE00D400, true, 0x10, 10, {{0, 17, 19, 22, 23, 26, 29, 35, 38, 45}, {0, 19, 20, 21, 24, 27, 30, 35, 38, 45}}, '
                      '{{48, 54, 58, 62, 71, 76, 81, 90, 95, 127}, {0, 45, 51, 55, 59, 68, 72, 78, 87, 91}}, 0x0700},', rendered)

    def test_ec_fan_curve_is_optional_and_verified_only_with_hardware_evidence(self):
        plain = copy.deepcopy(self.profile)
        plain.pop("ec_fan_curve")
        self.assertIn('"17aa:3a58", 0, 0x00000000, false, 0x10, 0, {{0}, {0}}, {{0}, {0}}, 0x0000},', generator.render([plain]))
        curve = self.profile["ec_fan_curve"]
        self.assertTrue(curve["verified_writes"])
        self.assertIn("Docs/legion-fan-control.md#hardware-results", curve["sources"])

    def test_hardware_evidence_needs_its_section(self):
        for body, accepted in (
            ("# Legion fan control\n\n## Hardware results\n\n| Date |\n", True),
            ("# Legion fan control\n\nSee #hardware-results.\n", False),
        ):
            with self.subTest(accepted=accepted), tempfile.TemporaryDirectory() as directory:
                root = pathlib.Path(directory)
                (root / "Docs").mkdir()
                (root / "Docs/legion-fan-control.md").write_text(body, encoding="utf-8")
                with patch.object(generator, "ROOT", root):
                    if accepted:
                        self.assertIn("legion7-16achg6-gkcn", generator.render([self.profile]))
                    else:
                        with self.assertRaisesRegex(ValueError, "#hardware-results"):
                            generator.render([self.profile])

    def test_malformed_ec_fan_curve_is_rejected(self):
        cases = [
            {"layout": "legion-gen7"},
            {"ram_base": "0xfe00d400"},
            {"ram_base": "4261467136"},
            {"ram_base": 4261467136},
            {"verified_writes": 0},
            {"verified_writes": "false"},
            {"sources": []},
            {"sources": [""]},
            {"verified_writes": True, "sources": ["https://github.com/johnfanv2/LenovoLegionLinux"]},
            {"verified_writes": True, "sources": ["Docs/missing.md#hardware-results"]},
            {"offsets": {"fan1": 0x140}},
            {"firmware_speeds": {"fan1": [0, 17, 45]}},
            {"firmware_speeds": {"fan1": [0, 17, 45], "fan2": [0, 45]}},
            {"firmware_speeds": {"fan1": [0, 17, 45], "fan2": [0, 45, 19]}},
            {"firmware_speeds": {"fan1": [0, 17, 61], "fan2": [0, 19, 45]}},
            {"firmware_speeds": {"fan1": [0, 0, 0], "fan2": [0, 19, 45]}},
            {"firmware_speeds": {"fan1": [1] * 11, "fan2": [1] * 11}},
            {"firmware_speeds": {"fan1": [0, 17, 45.0], "fan2": [0, 19, 45]}},
            {"firmware_cpu_celsius": {"upper": list(range(48, 58))}},
            {"firmware_cpu_celsius": {"upper": list(range(48, 57)), "lower": list(range(40, 49))}},
            {"firmware_cpu_celsius": {"upper": list(range(57, 47, -1)), "lower": [0] * 10}},
            {"firmware_cpu_celsius": {"upper": list(range(48, 58)), "lower": list(range(49, 59))}},
            {"firmware_cpu_celsius": {"upper": list(range(48, 57)) + [128], "lower": [0] * 10}},
            {"firmware_point_counts": [8, 9]},
            {"firmware_point_counts": [9, 8, 10]},
            {"firmware_point_counts": [8, 8, 10]},
            {"firmware_point_counts": [0, 10]},
            {"firmware_point_counts": [10, 11]},
            {"firmware_point_counts": "8,9,10"},
            {"verified_writes": False},
        ]
        for change in cases:
            with self.subTest(change=change):
                bad = copy.deepcopy(self.profile)
                bad["ec_fan_curve"].update(change)
                with self.assertRaisesRegex(ValueError, "ec_fan_curve"):
                    generator.render([bad])
        for key in ("verified_writes", "firmware_cpu_celsius", "firmware_point_counts"):
            missing = copy.deepcopy(self.profile)
            missing["ec_fan_curve"].pop(key)
            with self.assertRaisesRegex(ValueError, "ec_fan_curve"):
                generator.render([missing])
        not_object = copy.deepcopy(self.profile)
        not_object["ec_fan_curve"] = "legion-gen6"
        with self.assertRaisesRegex(ValueError, "ec_fan_curve"):
            generator.render([not_object])

    def test_fan_full_speed_modes_render_as_a_mask(self):
        self.assertEqual(self.profile["fan_full_speed"]["thermal_modes"], ["custom"])
        both = copy.deepcopy(self.profile)
        both["fan_full_speed"]["thermal_modes"] = ["performance", "custom"]
        self.assertIn('true, 0x14, 10, {{0, 17,', generator.render([both]))
        # The firmware table's CPU thresholds follow its speeds, upper row first.
        self.assertIn('45}}, {{48, 54, 58, 62, 71, 76, 81, 90, 95, 127}, {0, 45, 51,', generator.render([both]))
        plain = copy.deepcopy(self.profile)
        plain.pop("fan_full_speed")
        self.assertIn('true, 0x00, 10, {{0, 17,', generator.render([plain]))
        self.assertIn("kFullSpeedModeCustom = 0x10,", generator.render([plain]))
        cases = [
            {"thermal_modes": []},
            {"thermal_modes": ["turbo"]},
            {"thermal_modes": ["custom", "custom"]},
            {"thermal_modes": "custom"},
            {"sources": []},
            {"sources": ["Docs/legion-fan-control.md#legion-gen-6-ec-fan-table-layout"]},
        ]
        for change in cases:
            with self.subTest(change=change):
                bad = copy.deepcopy(self.profile)
                bad["fan_full_speed"].update(change)
                with self.assertRaisesRegex(ValueError, "fan_full_speed"):
                    generator.render([bad])
        extra = copy.deepcopy(self.profile)
        extra["fan_full_speed"]["verified"] = True
        with self.assertRaisesRegex(ValueError, "fan_full_speed"):
            generator.render([extra])
