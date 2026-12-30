# SPDX-License-Identifier: GPL-2.0-only
"""Host tests for profile-gated Gen 7+ extended CPU limit writes and generator schema."""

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

    // 1. Writable descriptor table contains strictly the 3 confirmed CPU limits (no APUsPPTPower)
    assert(kWritableCount == 3);
    assert(writableIndexForKey("CPUPeakPower") == 0);
    assert(writableIndexForKey("CPUTempLimit") == 1);
    assert(writableIndexForKey("CPUCrossLoadPower") == 2);
    assert(writableIndexForKey("APUsPPTPower") == -1);
    assert(writableIndexForKey("GPUPPABPower") == -1);

    // 2. Method ID pairs match 82RD JUCN68WW DSDT WMB3
    assert(kWritableDescriptors[0].getMethod == 8 && kWritableDescriptors[0].setMethod == 9);
    assert(kWritableDescriptors[1].getMethod == 10 && kWritableDescriptors[1].setMethod == 11);
    assert(kWritableDescriptors[2].getMethod == 16 && kWritableDescriptors[2].setMethod == 17);
    assert(kCustomThermalMode == 0xFF);

    // 3. Range and step validation
    const uint32_t peakRange[5] = {90, 1, 35, 95, 65};
    assert(isWritableValueValid(35, peakRange));
    assert(isWritableValueValid(95, peakRange));
    assert(!isWritableValueValid(34, peakRange));
    assert(!isWritableValueValid(96, peakRange));

    const uint32_t steppedRange[5] = {50, 5, 20, 80, 50};
    assert(isWritableValueValid(25, steppedRange));
    assert(!isWritableValueValid(23, steppedRange));

    const uint32_t badStep[5] = {50, 0, 20, 80, 50};
    assert(!isWritableValueValid(50, badStep));

    puts("PASS");
    return 0;
}
"""


class LegionCPULimitWritesTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("clang++") or shutil.which("g++"), "C++ compiler required")
    def test_writable_descriptors_and_validation(self):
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
                    "-std=c++17",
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

    def test_legion5_gen7_arh_enables_cpu_limit_writes_with_doc(self):
        data = json.loads((ROOT / "HardwareProfiles/legion5-gen7-arh.json").read_text(encoding="utf-8"))
        writes = data.get("cpu_limit_writes")
        self.assertIsInstance(writes, dict)
        self.assertTrue(writes["verified_writes"])
        self.assertIn("Docs/Legion-5-15ARH7H-82RD.md#hardware-results", writes["sources"])
        self.assertTrue((ROOT / "Docs/Legion-5-15ARH7H-82RD.md").is_file())
        header = (ROOT / "ReYogaSMC/ReYogaFirmwareProfiles.hpp").read_text(encoding="utf-8")
        self.assertIn("bool cpuLimitWritesVerified;", header)
        self.assertIn("17aa:3afe", header)

    def test_idea_vpc_enforces_profile_gate_and_restore_hooks(self):
        controls = (ROOT / "ReYogaSMC/Platform/IdeaVPCControls.cpp").read_text(encoding="utf-8")
        vpc = (ROOT / "ReYogaSMC/Platform/IdeaVPC.cpp").read_text(encoding="utf-8")
        self.assertIn("-reycpulim", controls)
        self.assertIn('if (!strcmp(key, "APUsPPTPower"))', controls)
        self.assertIn("kCustomThermalMode", controls)
        self.assertIn("restoreExtCPULimits()", controls)
        self.assertGreaterEqual(vpc.count("restoreExtCPULimits()"), 3)
        self.assertIn("cpuLimitWritesVerified", controls)


if __name__ == "__main__":
    unittest.main()
