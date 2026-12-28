# SPDX-License-Identifier: GPL-2.0-only
"""Locate production definitions without depending on indentation or line breaks."""

import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
# Recognize literals/comments before delimiters so source-wiring checks ignore braces in quoted text.
_TOKEN = re.compile(
    r'(?P<raw>#+)"[\s\S]*?"(?P=raw)|"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*[\s\S]*?\*/|//[^\n]*|[{}()]'
)


# Read deterministic source globs and fail when no files match; callers must choose the owning module.
def read_sources(*patterns):
    paths = sorted({path for pattern in patterns for path in ROOT.glob(pattern) if path.is_file()})
    if not paths:
        raise ValueError(f'No source files matched {patterns}')
    return '\n'.join(path.read_text(encoding='utf-8') for path in paths)


# Join maintained app Swift sources for source-wiring checks.
def app_sources():
    return read_sources('ReYogaSMCApp/**/*.swift')


# Join split C++ implementation units for the named kernel owner.
def kernel_sources(owner):
    return read_sources(f'ReYogaSMC/**/{owner}*.cpp')


# Locate one definition by signature and balanced braces, ignoring comments and quoted literals.
# Raise ValueError when no matching/closed body exists; this helper is not a C++/Swift parser.
def function(source, signature):
    pattern = r'\s+'.join(re.escape(word) for word in signature.split())
    match = re.search(pattern, source)
    if match is None:
        raise ValueError(f'Function signature not found: {signature}')
    depth = 0
    parentheses = 0
    for token in _TOKEN.finditer(source, match.start()):
        if depth == 0 and token.group() == '(':
            parentheses += 1
        elif depth == 0 and token.group() == ')':
            parentheses -= 1
        if token.group() == '{':
            if depth == 0 and parentheses > 0:
                continue
            depth += 1
        elif token.group() == '}' and depth > 0:
            depth -= 1
            if depth == 0:
                return source[match.start() : token.end()]
    raise ValueError(f'Function body not closed: {signature}')


def normalized_code(source):
    """Ignore layout and comments while preserving identifiers and string contents."""
    pattern = r'"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|/\*[\s\S]*?\*/|//[^\n]*|[A-Za-z_][A-Za-z_0-9]*|\S'
    return ' '.join(
        token.group() for token in re.finditer(pattern, source) if not token.group().startswith(('//', '/*'))
    )


def published_variables(source):
    """Read complete wrapped-property declarations, including multiline initializers."""
    pattern = re.compile(r'^[ \t]*@Published[^\n]*?\bvar (\w+)([^\n]*)', re.M)
    delimiters = re.compile(_TOKEN.pattern.replace('[{}()]', r'[{}()\[\]]'))
    result = []
    for match in pattern.finditer(source):
        end = match.end()
        start = source.index('var ', match.start())
        while True:
            declaration = source[start:end]
            depth = 0
            for token in delimiters.finditer(declaration):
                if token.group() in ('(', '[', '{'):
                    depth += 1
                elif token.group() in (')', ']', '}'):
                    depth -= 1
            following = source.find('\n', end + 1)
            # A balanced line still continues when the next one starts a member access or an operator.
            continued = source[end + 1 : following if following >= 0 else len(source)].lstrip()
            if depth == 0 and not continued.startswith(('.', '??', '&&', '||', '+', ':')):
                break
            if following < 0:
                raise ValueError('Unclosed published declaration: ' + match[1])
            end = following
        result.append((match[1], declaration))
    return result


def game_zone_constants():
    """Thermal mode, CPU power limit and AI Engine constants from IdeaWMI.hpp, for compiled harnesses.

    Each harness uses only some of them; the pragmas keep -Werror from failing on the rest.
    """
    header = (ROOT / 'ReYogaSMC/WMI/IdeaWMI.hpp').read_text(encoding='utf-8')
    start = header.index('// Game Zone Smart Fan thermal modes')
    last = 'static constexpr UInt32 kGameZoneAIEngineOn = 1;'
    return '\n'.join(
        [
            '#pragma GCC diagnostic push',
            '#pragma GCC diagnostic ignored "-Wunused-function"',
            '#pragma GCC diagnostic ignored "-Wunused-const-variable"',
            header[start : header.index(last) + len(last)],
            '#pragma GCC diagnostic pop',
        ]
    )
