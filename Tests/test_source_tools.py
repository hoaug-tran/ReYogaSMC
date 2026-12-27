# SPDX-License-Identifier: GPL-2.0-only
"""Source wiring comparisons preserve syntax while ignoring layout."""

import unittest

try:
    from .source_tools import function, normalized_code, published_variables
except ImportError:
    from source_tools import function, normalized_code, published_variables


class SourceToolsTests(unittest.TestCase):
    def test_layout_and_comments_do_not_change_comparison(self):
        self.assertEqual(
            normalized_code('if (ready) { return value; }'),
            normalized_code('if (ready) {\n // note\n return /* unit */ value;\n }'),
        )

    def test_asl_safety_checks_keep_forbidden_declarations(self):
        commentary = '// OperationRegion must not be emitted.\n/* Method (RYFS) is forbidden. */'
        self.assertEqual(normalized_code(commentary), '')
        for forbidden in ('OperationRegion', 'RYFS', 'RYFA', 'RYFF', 'RYVW', 'RYER', 'NCMD'):
            declaration = (
                'OperationRegion (UNSF, SystemMemory, 0xFE00D400, 0xFF)'
                if forbidden == 'OperationRegion'
                else f'Method ({forbidden}, 0, Serialized) {{ Return (0x52590102) }}'
            )
            with self.subTest(forbidden=forbidden):
                code = normalized_code(commentary + '\n' + declaration)
                self.assertIn(forbidden, code)
                self.assertIn(normalized_code('0xFE00D400' if forbidden == 'OperationRegion' else '0x52590102'), code)
                self.assertNotEqual(code, normalized_code(commentary))

    def test_values_operators_and_identifiers_remain_distinct(self):
        for left, right in [
            ('"a b"', '"ab"'),
            ('a b', 'ab'),
            ('a && b', 'a || b'),
            ('"https://example.org"', '"https://other.org"'),
            ('return 1;', 'return 2;'),
        ]:
            with self.subTest(left=left, right=right):
                self.assertNotEqual(normalized_code(left), normalized_code(right))

    def test_published_initializer_can_span_lines(self):
        source = '@Published private(set) var state = Status(\n    ready: true,\n    label: "(ready)"\n)\n@Published var items: [String] = []\n'
        declarations = published_variables(source)
        self.assertEqual([name for name, _ in declarations], ['state', 'items'])
        self.assertEqual(declarations[0][1], 'var state = Status(\n    ready: true,\n    label: "(ready)"\n)')
        self.assertEqual(declarations[1][1], 'var items: [String] = []')

    def test_unclosed_published_initializer_is_rejected(self):
        with self.assertRaises(ValueError):
            published_variables('@Published var state = Status(\n    ready: true\n')

    def test_raw_swift_literal_does_not_close_function(self):
        source = 'func f() {\n    let pattern = #"} // literal"#\n    return pattern\n}\nfunc g() {}'
        self.assertEqual(function(source, 'func f('), source.split('\nfunc g()')[0])
