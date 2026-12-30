# SPDX-License-Identifier: GPL-2.0-only
"""Host tests for read-only Gen 7+ extended CPU power/temperature limit diagnostics."""

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

HARNESS = r"""
#include "LegionCustomLimits.hpp"
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>

static void put_le32(uint8_t *dst, uint32_t v) {
    dst[0] = uint8_t(v & 0xFF);
    dst[1] = uint8_t((v >> 8) & 0xFF);
    dst[2] = uint8_t((v >> 16) & 0xFF);
    dst[3] = uint8_t((v >> 24) & 0xFF);
}

int main() {
    using namespace LegionCustomLimits;
    uint32_t out[5] = {};
    bool hasDefault = false;

    // 1. 5-byte CGTB (CPUTempLimit): cur=92, default=90, step=1, min=85, max=100
    const uint8_t cgtb[5] = {92, 90, 1, 85, 100};
    assert(parseBuffer(cgtb, sizeof(cgtb), out, &hasDefault));
    assert(hasDefault && out[0] == 92 && out[1] == 1 && out[2] == 85 && out[3] == 100 && out[4] == 90);

    // 2. Reject 5-byte default > max (default=200, max=100)
    const uint8_t bad_def5[5] = {90, 200, 1, 85, 100};
    assert(!parseBuffer(bad_def5, sizeof(bad_def5), out, &hasDefault));

    // 3. 16-byte record: cur=65, step=1, min=35, max=95
    uint8_t rec16[16] = {};
    put_le32(rec16 + 0, 65);
    put_le32(rec16 + 4, 1);
    put_le32(rec16 + 8, 35);
    put_le32(rec16 + 12, 95);
    assert(parseBuffer(rec16, sizeof(rec16), out, &hasDefault));
    assert(!hasDefault && out[0] == 65 && out[1] == 1 && out[2] == 35 && out[3] == 95 && out[4] == 0);

    // 4. 20-byte Gen 7 GCC3: cur=90, default=65, step=1, min=35, max=95
    uint8_t gcc3[20] = {};
    put_le32(gcc3 + 0, 90);
    put_le32(gcc3 + 4, 65);
    put_le32(gcc3 + 8, 1);
    put_le32(gcc3 + 12, 35);
    put_le32(gcc3 + 16, 95);
    assert(parseBuffer(gcc3, sizeof(gcc3), out, &hasDefault));
    assert(hasDefault && out[0] == 90 && out[1] == 1 && out[2] == 35 && out[3] == 95 && out[4] == 65);

    // 5. Reject 18-byte trailing-junk buffer
    uint8_t junk18[18] = {};
    memcpy(junk18, rec16, 16);
    junk18[16] = 0xDE;
    junk18[17] = 0xAD;
    assert(!parseBuffer(junk18, sizeof(junk18), out, &hasDefault));

    // 6. Reject 20-byte default > max
    uint8_t bad_def20[20] = {};
    put_le32(bad_def20 + 0, 90);
    put_le32(bad_def20 + 4, 200);
    put_le32(bad_def20 + 8, 1);
    put_le32(bad_def20 + 12, 85);
    put_le32(bad_def20 + 16, 100);
    assert(!parseBuffer(bad_def20, sizeof(bad_def20), out, &hasDefault));

    // 7. Reject unverified legacy 20-byte order {cur, step, min, max, default}
    uint8_t legacy20[20] = {};
    put_le32(legacy20 + 0, 90);
    put_le32(legacy20 + 4, 1);
    put_le32(legacy20 + 8, 35);
    put_le32(legacy20 + 12, 95);
    put_le32(legacy20 + 16, 65);
    assert(!parseBuffer(legacy20, sizeof(legacy20), out, &hasDefault));

    // 8. Descriptor table holds strictly the 4 requested CPU getters and marks APUsPPTPower read-only
    assert(kCount == 4);
    assert(strcmp(kDescriptors[0].key, "CPUPeakPower") == 0 && kDescriptors[0].getMethod == 8 &&
           kDescriptors[0].setMethod == 9);
    assert(strcmp(kDescriptors[1].key, "CPUTempLimit") == 0 && kDescriptors[1].getMethod == 10 &&
           kDescriptors[1].setMethod == 11);
    assert(strcmp(kDescriptors[2].key, "APUsPPTPower") == 0 && kDescriptors[2].getMethod == 12 &&
           kDescriptors[2].setMethod == 0);
    assert(strcmp(kDescriptors[3].key, "CPUCrossLoadPower") == 0 && kDescriptors[3].getMethod == 16 &&
           kDescriptors[3].setMethod == 17);
    assert(cpuLimitIndexForKey("CPUPeakPower") == 0);
    assert(cpuLimitIndexForKey("CPUTempLimit") == 1);
    assert(cpuLimitIndexForKey("APUsPPTPower") == -1);
    assert(cpuLimitIndexForKey("CPUCrossLoadPower") == 3);
    assert(cpuLimitIndexForKey("GPUPPABPower") == -1);
    assert(cpuLimitIndexForKey(nullptr) == -1);

    // 9. Target range and step validation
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


class LegionCPULimitDiagnosticsTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("clang++") or shutil.which("g++"), "C++ compiler required")
    def test_header_parser_and_descriptors(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp) / "test_diag.cpp"
            exe = pathlib.Path(tmp) / ("test_diag.exe" if sys.platform == "win32" else "test_diag")
            compiler = (
                shutil.which("clang++") if sys.platform != "win32" else (shutil.which("g++") or shutil.which("clang++"))
            ) or shutil.which("g++")
            src.write_text("#include <cstring>\n" + HARNESS, encoding="utf-8")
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
            )
            out = subprocess.check_output([str(exe)], text=True)
            self.assertEqual(out.strip(), "PASS")

    def test_strictly_read_only_and_exported(self):
        header = (ROOT / "ReYogaSMC/WMI/IdeaWMI.hpp").read_text(encoding="utf-8")
        gamezone = (ROOT / "ReYogaSMC/WMI/IdeaWMIGameZone.cpp").read_text(encoding="utf-8")
        controls = (ROOT / "ReYogaSMC/Platform/IdeaVPCControls.cpp").read_text(encoding="utf-8")
        exporter = (ROOT / "ReYogaSMCApp/Diagnostics/HardwareDiagnosticsExporter.swift").read_text(encoding="utf-8")
        for text in (header, gamezone, controls):
            self.assertNotIn("setGPULimit", text)
            self.assertNotIn("CustomFanTable", text)
        limits_header = (ROOT / "ReYogaSMC/Platform/LegionCustomLimits.hpp").read_text(encoding="utf-8")
        self.assertIn('{"APUsPPTPower", kCPUMethodGetAPUsPPT, 0}', limits_header)
        self.assertIn('"CPUPowerLimitDiagnostics"', exporter)


if __name__ == "__main__":
    unittest.main()
