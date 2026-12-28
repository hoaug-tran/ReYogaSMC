# SPDX-License-Identifier: GPL-2.0-only
"""Exercise the retained driver log buffer and its export contract."""

import pathlib
import shutil
import subprocess
import tempfile
import unittest

try:
    from .source_tools import function
except ImportError:
    from source_tools import function

ROOT = pathlib.Path(__file__).resolve().parents[1]


class DriverLogTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('g++') or shutil.which('clang++'), 'C++ compiler required')
    def test_startup_lines_survive_and_recent_lines_stay_whole(self):
        fixture = r'''
#include "ReYogaSMC/DriverLog.hpp"
#include <cassert>
#include <string>
#include <vector>
using Log = DriverLog::Buffer<64, 40>;
static std::string text(const Log &log) {
    std::vector<char> output(Log::kCapacity);
    const size_t length = log.copy(output.data());
    assert(length <= output.size());
    return std::string(output.data(), length);
}
static void add(Log &log, const std::string &line) { log.append(line.data(), line.size()); }
int main() {
    static Log log;
    assert(text(log).empty());
    std::string boot;
    for (int i = 0; i < 6; ++i) { boot += "startup " + std::to_string(i) + "\n"; add(log, "startup " + std::to_string(i) + "\n"); }
    assert(text(log) == boot);
    // The first line that no longer fits closes the startup part, even for shorter later lines.
    add(log, "recent 0\n");
    add(log, "x\n");
    assert(text(log) == boot + "recent 0\nx\n");
    std::string later = "recent 0\nx\n";
    for (int i = 1; i < 500; ++i) {
        add(log, "recent " + std::to_string(i) + "\n");
        later += "recent " + std::to_string(i) + "\n";
        const std::string value = text(log);
        assert(value.compare(0, boot.size(), boot) == 0);
        std::string kept = value.substr(boot.size());
        if (later.size() <= 40) {
            assert(kept == later);
            continue;
        }
        const std::string gap = Log::kGap;
        assert(kept.compare(0, gap.size(), gap) == 0);
        kept.erase(0, gap.size());
        assert(!kept.empty() && kept.size() < later.size());
        const size_t start = later.size() - kept.size();
        assert(later.compare(start, kept.size(), kept) == 0 && later[start - 1] == '\n');
    }
}
'''
        compiler = shutil.which('g++') or shutil.which('clang++')
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / 'log.cpp'
            source.write_text(fixture, encoding='utf-8')
            executable = pathlib.Path(directory) / 'log.exe'
            subprocess.run(
                [compiler, '-std=c++14', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT), str(source), '-o', str(executable)],
                check=True,
                timeout=60,
            )
            subprocess.run([str(executable)], check=True, timeout=30)

    def test_export_is_read_only_and_not_left_in_the_registry(self):
        properties = (ROOT / 'ReYogaSMC/ReYogaVPCProperties.cpp').read_text(encoding='utf-8')
        entry = function(properties, 'IOReturn ReYogaVPC::setProperties(')
        self.assertLess(entry.index('"ExportDriverLog"'), entry.index('"SafeMode"'))
        export = function(properties, 'IOReturn ReYogaVPC::exportDriverLog(')
        self.assertLess(export.index('removeProperty("ExportedDriverLog")'), export.index('if (!requested)'))
        exporter = (ROOT / 'ReYogaSMCApp/Diagnostics/HardwareDiagnosticsExporter.swift').read_text(encoding='utf-8')
        self.assertTrue('"ExportDriverLog" as CFString, kCFBooleanFalse' in exporter, 'Export left in the registry')


if __name__ == '__main__':
    unittest.main()
