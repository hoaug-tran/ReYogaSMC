# SPDX-License-Identifier: GPL-2.0-only
"""Automated validation of all hardware profile JSON files in HardwareProfiles/"""

import json
import pathlib
import unittest

REQUIRED_KEYS_COMMON = {"schema_version", "kind", "id", "name"}

REQUIRED_KEYS_ACPI = {
    "machine_types",
    "bios_families",
    "ec_path",
    "rpm_scale",
    "battery_conservation_mask",
    "battery_rapidcharge_mask",
    "native_telemetry",
}

RETIRED_KEYS_MMIO_WRITES = {
    "verified_writes",
    "ec_base",
    "ec_size",
    "curve_points_max",
    "offsets",
    "bridge_kind",
    "power_mode_field",
    "fan_command_method",
    "fan_fullspeed_command",
    "fan_fullspeed_on",
    "fan_fullspeed_off",
}

ROOT = pathlib.Path(__file__).resolve().parents[1]


class TestProfileSchemas(unittest.TestCase):
    def test_all_json_profiles(self):
        json_files = sorted((ROOT / 'HardwareProfiles').glob('*.json'))
        self.assertGreater(len(json_files), 0, "No profile JSON files found")

        for path in json_files:
            filename = path.name
            with self.subTest(file=filename):
                with open(path, "r", encoding="utf-8") as f:
                    data = json.load(f)

                for key in REQUIRED_KEYS_COMMON:
                    self.assertIn(key, data, f"{filename} missing required key '{key}'")

                self.assertEqual(data["schema_version"], 1)
                self.assertIsInstance(data["id"], str)
                self.assertIsInstance(data["name"], str)
                self.assertIsInstance(data["sources"], list)
                self.assertIn(data["kind"], ["acpi", "rgb"])

                if data["kind"] == "acpi":
                    for key in REQUIRED_KEYS_ACPI:
                        self.assertIn(key, data, f"{filename} missing ACPI key '{key}'")
                    for retired in RETIRED_KEYS_MMIO_WRITES:
                        self.assertNotIn(retired, data, f"{filename} must not contain retired key '{retired}'")

                    self.assertIsInstance(data["machine_types"], list)
                    self.assertGreater(len(data["machine_types"]), 0)
                    self.assertIsInstance(data["bios_families"], list)
                    self.assertGreater(len(data["bios_families"]), 0)
                    self.assertIsInstance(data["rpm_scale"], int)
                    self.assertIsInstance(data["battery_conservation_mask"], int)
                    self.assertIsInstance(data["battery_rapidcharge_mask"], int)
                    self.assertEqual(data["battery_conservation_mask"] & data["battery_rapidcharge_mask"], 0)

                    telemetry = data["native_telemetry"]
                    self.assertIsInstance(telemetry, list)
                    self.assertEqual(len(telemetry), 4, f"{filename} native_telemetry must have exactly 4 fields")
                    for item in telemetry:
                        self.assertIn("field", item)
                        self.assertIn("scale", item)
                        self.assertIsInstance(item["field"], str)
                        self.assertIsInstance(item["scale"], int)
                        self.assertRegex(item["field"], r"^[A-Z0-9_]{4}$")

    def test_unique_ids_and_embedded_hotkey_references(self):
        profiles = [json.loads(path.read_text(encoding='utf-8')) for path in (ROOT / 'HardwareProfiles').glob('*.json')]
        ids = [profile['id'] for profile in profiles]
        self.assertEqual(len(ids), len(set(ids)))
        hotkeys = []
        for profile in profiles:
            if 'hotkeys' in profile:
                hotkeys.append(profile['hotkeys'])
                self.assertIn(profile['id'], profile['hotkeys']['matchProfiles'])
                self.assertTrue(set(profile['hotkeys']['matchProfiles']).issubset(ids))
        self.assertTrue(hotkeys)
        self.assertEqual(len({item['id'] for item in hotkeys}), len(hotkeys))

    def test_model_catalog(self):
        path = ROOT / 'HardwareProfiles/catalogs/models.json'
        catalog = json.loads(path.read_text(encoding='utf-8'))
        self.assertEqual(catalog['schema_version'], 2)
        machines, subsystems = catalog['machine_types'], catalog['pci_subsystems']
        self.assertEqual(list(machines), sorted(machines))
        self.assertEqual(list(subsystems), sorted(subsystems))

        for code, name in machines.items():
            self.assertRegex(code, r'^[0-9][0-9A-Z]{3}$')
            self.assertRegex(name, r'^(Lenovo|ThinkPad|ThinkBook) \S')
            self.assertEqual(name, ' '.join(name.split()), code)
            self.assertEqual(name.count('('), name.count(')'), code)

        for subsystem, names in subsystems.items():
            self.assertRegex(subsystem, r'^17aa:[0-9a-f]{4}$')
            self.assertEqual(names, sorted(set(names)), subsystem)
            # More candidates than this say nothing useful about the machine.
            self.assertIn(len(names), range(1, 5), subsystem)
            self.assertLessEqual(set(names), set(machines.values()), subsystem)

        # Hardware reports for these machines disagreed with earlier guesses.
        self.assertEqual(machines['20KJ'], 'ThinkPad X1 Tablet Gen 3')
        self.assertEqual(subsystems['17aa:2244'], ['ThinkPad X1 Tablet Gen 3'])
        self.assertIn('ThinkPad T14 Gen 1 (Intel)', subsystems['17aa:22b1'])
        self.assertEqual(subsystems['17aa:225d'], ['ThinkPad T480'])


if __name__ == "__main__":
    unittest.main()
