# SPDX-License-Identifier: GPL-2.0-only
"""Host tests for profile-gated Gen 7+ extended CPU limit descriptors, policy, and generator schema."""

import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts"))
import generate_firmware_profiles as gen  # noqa: E402

HARNESS = r"""
#include "LegionCustomLimits.hpp"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

int main() {
    using namespace LegionCustomLimits;

    // 1. Unified descriptor table marks APUsPPTPower strictly read-only (setMethod == 0)
    assert(kCount == 4);
    assert(cpuLimitIndexForKey("CPUPeakPower") == 0);
    assert(cpuLimitIndexForKey("CPUTempLimit") == 1);
    assert(cpuLimitIndexForKey("APUsPPTPower") == -1);
    assert(cpuLimitIndexForKey("CPUCrossLoadPower") == 3);
    assert(cpuLimitIndexForKey("GPUPPABPower") == -1);
    assert(cpuLimitIndexForKey(nullptr) == -1);

    // 2. Method IDs match 82RD JUCN68WW DSDT WMB3
    assert(kDescriptors[0].getMethod == 8 && kDescriptors[0].setMethod == 9);
    assert(kDescriptors[1].getMethod == 10 && kDescriptors[1].setMethod == 11);
    assert(kDescriptors[2].getMethod == 12 && kDescriptors[2].setMethod == 0);
    assert(kDescriptors[3].getMethod == 16 && kDescriptors[3].setMethod == 17);
    assert(kCustomThermalMode == 0xFF);

    // 3. Range and step validation reuses validNormalizedRange
    const uint32_t peakRange[5] = {90, 1, 35, 95, 65};
    assert(isValidTarget(35, peakRange));
    assert(isValidTarget(95, peakRange));
    assert(!isValidTarget(34, peakRange));
    assert(!isValidTarget(96, peakRange));

    const uint32_t steppedRange[5] = {50, 5, 20, 80, 50};
    assert(isValidTarget(25, steppedRange));
    assert(!isValidTarget(23, steppedRange));

    const uint32_t badStep[5] = {50, 0, 20, 80, 50};
    assert(!isValidTarget(50, badStep));
    assert(!isValidTarget(50, nullptr));

    puts("PASS");
    return 0;
}
"""


class LegionCPULimitWritesTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("clang++") or shutil.which("g++"), "C++ compiler required")
    def test_descriptors_and_target_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "test_writes.cpp"
            exe = pathlib.Path(tmp) / ("test_writes.exe" if sys.platform == "win32" else "test_writes")
            compiler = (
                shutil.which("clang++") if sys.platform != "win32" else (shutil.which("g++") or shutil.which("clang++"))
            ) or shutil.which("g++")
            src.write_text(HARNESS, encoding="utf-8")
            subprocess.run(
                [
                    compiler,
                    "-std=c++14",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    f"-I{ROOT / 'ReYogaSMC/Platform'}",
                    str(src),
                    "-o",
                    str(exe),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            proc = subprocess.run([str(exe)], check=True, capture_output=True, text=True)
            self.assertEqual(proc.stdout.strip(), "PASS")

    def test_generator_rejects_unbacked_cpu_limit_writes(self):
        with self.assertRaises(ValueError):
            gen._validate_cpu_limit_writes(
                "fake-profile",
                {"verified_writes": True, "sources": ["https://example.com/not-a-hardware-result"]},
            )
        with self.assertRaises(ValueError):
            gen._validate_cpu_limit_writes("fake-profile", {"verified_writes": "yes", "sources": ["x"]})
        # verified_writes=false may cite external references
        gen._validate_cpu_limit_writes(
            "fake-profile",
            {"verified_writes": False, "sources": ["https://example.com/ref"]},
        )

    def test_profile_points_to_compatibility_hardware_results_and_no_boot_arg(self):
        data = json.loads((ROOT / "HardwareProfiles/legion5-gen7-arh.json").read_text(encoding="utf-8"))
        writes = data.get("cpu_limit_writes")
        self.assertIsInstance(writes, dict)
        self.assertTrue(writes["verified_writes"])
        self.assertIn("Docs/compatibility.md#hardware-results", writes["sources"])
        self.assertFalse((ROOT / "Docs/Legion-5-15ARH7H-82RD.md").exists())
        compat = (ROOT / "Docs/compatibility.md").read_text(encoding="utf-8")
        self.assertIn("## Hardware results", compat)
        header = (ROOT / "ReYogaSMC/ReYogaFirmwareProfiles.hpp").read_text(encoding="utf-8")
        self.assertIn("bool cpuLimitWritesVerified;", header)
        self.assertIn("17aa:3afe", header)
        for folder in ("ReYogaSMC", "HardwareProfiles", "Docs", "Scripts"):
            for path in (ROOT / folder).rglob("*"):
                if path.is_file() and path.suffix in (".hpp", ".cpp", ".h", ".m", ".mm", ".md", ".json", ".py"):
                    self.assertNotIn("-reycpulim", path.read_text(encoding="utf-8"), f"-reycpulim found in {path}")


if __name__ == "__main__":
    unittest.main()
