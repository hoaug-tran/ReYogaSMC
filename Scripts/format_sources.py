# SPDX-License-Identifier: GPL-2.0-only
"""Format tracked source files; preserve generated profiles and vendored dependencies."""

import argparse
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
# Profile output is owned by its generator; format source data/generator instead of emitted rows.
GENERATED = {'ReYogaSMC/ReYogaFirmwareProfiles.hpp'}
# C-family files share clang-format and the independent-block spacing policy.
C_SUFFIXES = {'.c', '.cpp', '.h', '.hpp', '.m', '.mm'}
# Mask raw/quoted literals and comments before layout inspection; text inside them is never rewritten.
_LITERAL = re.compile(
    r'R"(?P<delimiter>[^()\s\\]*)\([\s\S]*?\)(?P=delimiter)"'
    r'|(?P<hashes>#+)"[\s\S]*?"(?P=hashes)'
    r'|"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\''
    r'|/\*[\s\S]*?\*/|//[^\n]*'
)


def block_spacing(source, header=False):
    """Separate independent steps without touching literals, macros or chained clauses."""
    masked = _LITERAL.sub(lambda match: re.sub(r'[^\n]', '~', match.group()), source)
    lines = source.splitlines(keepends=True)
    code = masked.splitlines()
    result = []
    condition_depth = 0
    controlled_next = False
    previous = ''
    for index, line in enumerate(lines):
        current = code[index].strip()
        controlled = controlled_next
        controlled_next = False
        # A blank line between an unbraced C-family clause and its single statement is never intended.
        if controlled and not line.strip():
            controlled_next = True
            continue
        if condition_depth or re.match(r'(?:else\s+)?(?:if|for|while|switch)\s*\(', current):
            condition_depth += current.count('(') - current.count(')')
            controlled_next = condition_depth <= 0 and '{' not in current and not current.endswith(';')
            condition_depth = max(0, condition_depth)
        elif current == 'else':
            controlled_next = True
        declaration = re.match(
            r'(?:(?:static|virtual|inline|constexpr|extern|friend)\s+)*[A-Za-z_][\w:<>,*& ]*\s+[~A-Za-z_]\w*\s*\(',
            current,
        )
        method = (
            header and declaration and not re.match(r'(?:return|if|for|while|switch|else|case|delete|new)\b', current)
        )
        begins_step = re.match(r'(?:if|guard|for|while|switch|do|return)\b(?![ \t]*:)', current)
        follows_block = previous in ('}', '};')
        attached = re.match(r'(?:else\b|catch\b|while\b|[.})\],;]|#)', current)
        opens_scope = previous.endswith(('{', '(', '[', ':', ',', '\\', ' in'))
        protected = (
            controlled
            or not current
            or current.startswith(('~', '#'))
            or previous.startswith(('#', '~', 'template ', '@'))
        )
        if (
            previous
            and not protected
            and not opens_scope
            and (begins_step or method or (follows_block and not attached))
        ):
            result.append('\n')
        result.append(line)
        previous = current
    return ''.join(result)


# Return tracked and unignored paths, excluding generated firmware output.
def source_paths():
    result = subprocess.run(
        ['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'],
        cwd=ROOT,
        check=True,
        capture_output=True,
    )
    return sorted({ROOT / name for name in result.stdout.decode().split('\0') if name and name not in GENERATED})


# Run installed formatters and the literal-aware spacing pass; check only unless --write is set.
# Missing tools or formatter failures stop the pass instead of silently skipping a language.
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true', help='Rewrite files; otherwise check only')
    parser.add_argument(
        '--spacing-only', action='store_true', help='Check or apply block spacing without external tools'
    )
    args = parser.parse_args()
    paths = source_paths()
    if not args.spacing_only:
        tools = ('swiftformat', 'clang-format', 'black', 'shfmt')
        missing = [name for name in tools if not shutil.which(name)]
        if missing:
            parser.error('Missing formatting tools: ' + ', '.join(missing))
        for suffixes, command in [
            (
                {'.swift'},
                ['swiftformat', '--config', str(ROOT / '.swiftformat'), '--cache', 'ignore']
                + ([] if args.write else ['--lint']),
            ),
            (C_SUFFIXES, ['clang-format', '--style=file'] + (['-i'] if args.write else ['--dry-run', '--Werror'])),
            (
                {'.py'},
                ['black', '--line-length', '120', '--skip-string-normalization'] + ([] if args.write else ['--check']),
            ),
            ({'.sh', '.command'}, ['shfmt', '-i', '4'] + (['-w'] if args.write else ['-d'])),
        ]:
            selected = [str(path) for path in paths if path.suffix in suffixes and path.is_file()]
            if selected:
                result = subprocess.run(command + selected, cwd=ROOT)
                if result.returncode:
                    return result.returncode
    failures = []
    for path in paths:
        if path.suffix not in C_SUFFIXES | {'.swift'} or not path.is_file():
            continue
        original = path.read_text(encoding='utf-8')
        formatted = block_spacing(original, header=path.suffix in {'.h', '.hpp'})
        if original == formatted:
            continue
        if args.write:
            with path.open('w', encoding='utf-8', newline='\n') as stream:
                stream.write(formatted)
        else:
            failures.append(path.relative_to(ROOT).as_posix())
    for name in failures:
        print(f'{name}: separate independent logic blocks', file=sys.stderr)
    print(f'Block spacing: {len(failures)} violations')
    return bool(failures)


if __name__ == '__main__':
    raise SystemExit(main())
