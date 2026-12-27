# SPDX-License-Identifier: GPL-2.0-only
"""Check shared UTF-8, LF and whitespace rules without rewriting files."""

import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
# Maintained textual formats subject to UTF-8, LF, final-newline and trailing-whitespace checks.
TEXT_SUFFIXES = {
    '.c',
    '.cpp',
    '.m',
    '.h',
    '.hpp',
    '.swift',
    '.py',
    '.sh',
    '.ps1',
    '.cmd',
    '.command',
    '.md',
    '.json',
    '.yml',
    '.yaml',
    '.dsl',
    '.strings',
}

# Source formats that must name their license in an SPDX tag within the first lines.
LICENSED_SUFFIXES = {'.c', '.cpp', '.m', '.h', '.hpp', '.swift', '.py', '.sh', '.ps1', '.cmd', '.command', '.dsl'}
# GPL-2.0-only covers the project; the other identifiers belong to upstream files that keep their own terms.
ALLOWED_LICENSES = {'GPL-2.0-only', 'GPL-2.0-or-later'}
SPDX_LINES = 5


# Return the license violation for a source file, or None when its SPDX tag names an allowed license.
def license_violation(text):
    for line in text.splitlines()[:SPDX_LINES]:
        _, found, identifier = line.partition('SPDX-License-Identifier:')
        if found:
            return None if identifier.strip() in ALLOWED_LICENSES else f'unexpected license {identifier.strip()}'
    return f'missing SPDX-License-Identifier in the first {SPDX_LINES} lines'


# Return UTF-8/LF/final-newline/trailing-whitespace violations without changing data.
def violations(data):
    try:
        text = data.decode('utf-8')
    except UnicodeDecodeError:
        return ['not valid UTF-8']
    errors = []
    if '\r' in text:
        errors.append('use LF line endings')
    if text and not text.endswith('\n'):
        errors.append('missing final newline')
    for number, line in enumerate(text.splitlines(), 1):
        if line.rstrip(' \t') != line:
            errors.append(f'{number}: trailing whitespace')
    return errors


# Check maintained tracked and unignored source/text files; print all failures and return 1 if any.
def main():
    result = subprocess.run(
        ['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'],
        cwd=ROOT,
        check=True,
        capture_output=True,
    )
    checked = 0
    failures = []
    for name in sorted(set(result.stdout.decode('utf-8').split('\0')) - {''}):
        path = ROOT / name
        if not path.is_file() or path.suffix not in TEXT_SUFFIXES:
            continue
        checked += 1
        data = path.read_bytes()
        errors = violations(data)
        if path.suffix in LICENSED_SUFFIXES and 'not valid UTF-8' not in errors:
            license_error = license_violation(data.decode('utf-8'))
            if license_error:
                errors.append(license_error)
        failures.extend(f'{name}: {error}' for error in errors)
    for failure in failures:
        print(failure, file=sys.stderr)
    print(f'Format: {checked} files, {len(failures)} violations')
    return bool(failures)


if __name__ == '__main__':
    raise SystemExit(main())
