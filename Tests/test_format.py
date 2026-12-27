# SPDX-License-Identifier: GPL-2.0-only
import importlib.util
import pathlib
import unittest

SPEC = importlib.util.spec_from_file_location(
    'check_format', pathlib.Path(__file__).resolve().parents[1] / 'Scripts/check_format.py'
)
formatter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(formatter)


class FormatTests(unittest.TestCase):
    def test_clean_utf8_and_empty_files(self):
        self.assertEqual(formatter.violations('Dữ liệu\n'.encode()), [])
        self.assertEqual(formatter.violations(b''), [])

    def test_each_shared_rule_has_a_diagnostic(self):
        self.assertEqual(formatter.violations(b'\xff'), ['not valid UTF-8'])
        self.assertIn('use LF line endings', formatter.violations(b'x\r\n'))
        self.assertIn('missing final newline', formatter.violations(b'x'))
        self.assertIn('2: trailing whitespace', formatter.violations(b'x\ny \t\n'))

    def test_sources_name_a_project_license_near_the_top(self):
        self.assertIsNone(formatter.license_violation('#!/bin/bash\n# SPDX-License-Identifier: GPL-2.0-only\n'))
        self.assertIsNone(formatter.license_violation('// SPDX-License-Identifier: GPL-2.0-or-later\n'))
        self.assertEqual(
            formatter.license_violation('// SPDX-License-Identifier: GPL-3.0-only\n'),
            'unexpected license GPL-3.0-only',
        )
        late = '\n' * formatter.SPDX_LINES + '// SPDX-License-Identifier: GPL-2.0-only\n'
        self.assertIn('missing SPDX-License-Identifier', formatter.license_violation(late))
        self.assertIn('missing SPDX-License-Identifier', formatter.license_violation('import Foundation\n'))


class BlockSpacingTests(unittest.TestCase):
    def test_independent_steps_and_return_are_separated(self):
        from Scripts.format_sources import block_spacing

        source = 'func f() {\n    guard ready else {\n        return\n    }\n    if active {\n        work()\n    }\n    return value\n}\n'
        expected = source.replace('    }\n    if', '    }\n\n    if').replace(
            '    }\n    return value', '    }\n\n    return value'
        )
        self.assertEqual(block_spacing(source), expected)
        self.assertEqual(block_spacing(expected), expected)

    def test_literals_chains_and_attached_clauses_are_preserved(self):
        from Scripts.format_sources import block_spacing

        for source in [
            'if ready {\n    work()\n} else {\n    stop()\n}\n',
            'do {\n    try work()\n} catch {\n    stop()\n}\n',
            'View {\n    Text("ready")\n}\n.onAppear {\n    start()\n}\n',
            'queue.async { [weak self] in\n    guard let self = self else {\n        return\n    }\n}\n',
            'let directory = files.url(\n    for: .applicationSupportDirectory,\n    in: .userDomainMask\n)\n',
            'let text = """\nfirst\nif ready {\n    return\n}\n"""\n',
            'let text = #"\nfirst\nif ready {\n    return\n}\n"#\n',
            '#define CHECK \\\n    if (ready) { \\\n        work(); \\\n    }\n',
        ]:
            with self.subTest(source=source):
                self.assertEqual(block_spacing(source), source)

    def test_cpp_conditions_keep_their_unbraced_body(self):
        from Scripts.format_sources import block_spacing

        source = 'bool ready() {\n    if (first ||\n        second)\n        return false;\n    return true;\n}\n'
        expected = source.replace('    return true;', '\n    return true;')
        self.assertEqual(block_spacing(source), expected)

    def test_unbraced_else_keeps_its_body_attached(self):
        from Scripts.format_sources import block_spacing

        expected = (
            'bool digit(char c) {\n    if (c == 0)\n        return true;\n    else if (c == 1)\n        return true;\n'
            '    else\n        return false;\n}\n'
        )
        detached = expected.replace('    else\n        return false;', '    else\n\n        return false;').replace(
            '    else if (c == 1)\n        return true;', '    else if (c == 1)\n\n        return true;'
        )
        self.assertEqual(block_spacing(expected), expected)
        self.assertEqual(block_spacing(detached), expected)

    def test_header_methods_are_separated_without_splitting_fields(self):
        from Scripts.format_sources import block_spacing

        source = 'class Device {\n    bool active;\n    int count;\n    bool start();\n    void stop();\n};\n'
        expected = source.replace('    bool start();', '\n    bool start();').replace(
            '    void stop();', '\n    void stop();'
        )
        self.assertEqual(block_spacing(source, header=True), expected)

    def test_template_declaration_stays_with_function(self):
        from Scripts.format_sources import block_spacing

        source = 'template <typename T>\nbool accepts(T value) {\n    return true;\n}\n'
        self.assertEqual(block_spacing(source, header=True), source)


if __name__ == '__main__':
    unittest.main()
