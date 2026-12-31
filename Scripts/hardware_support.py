#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""ReYoga hardware discovery and ACPI export. No EC writes or installation."""

import argparse
import ctypes
import datetime
import hashlib
import json
import os
import pathlib
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.request
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
# HID devices report only identity and transport; their serial numbers stay out of the report.
HID_KEYS = {'VendorID', 'ProductID', 'Product', 'Transport', 'MaxFeatureReportSize', 'PrimaryUsagePage', 'PrimaryUsage'}
# Binary properties above this size (WMI BMF blobs) are left out; the ACPI tables are exported as files.
MAX_PROPERTY_BYTES = 4096
# Table copies and the driver log the app exports on request; the report keeps the driver state only.
EXPORTED_PROPERTIES = {'ExportedACPITables', 'ExportedDSDT', 'ExportedDriverLog'}
# Dependency cache is per-user and separate from exported tables and repository sources.
CACHE = pathlib.Path.home() / '.cache' / 'reyoga' / 'acpica'


def profiles():
    """Return only profiles with a complete reviewed read-only bridge definition."""
    result = []
    for path in sorted((ROOT / 'HardwareProfiles').glob('*.json')):
        item = json.loads(path.read_text(encoding='utf-8'))
        if item.get('schema_version') != 1 or item.get('kind') != 'acpi':
            continue
        if (
            not item.get('required_patterns')
            or not item.get('native_telemetry')
            or not item.get('lighting_owner_field')
        ):
            continue
        result.append(item)
    return result


# Per-file and combined DSL ceiling in bytes; also bounds normalized source hashing.
MAX_DSL_BYTES = 16 * 1024 * 1024


# Read at most 16 MiB of DSL, rejecting larger input before parsing.
# Invalid UTF-8 is retained as replacement characters for diagnostic inspection.
def read_dsl(path):
    with path.open('rb') as stream:
        data = stream.read(MAX_DSL_BYTES + 1)
    if len(data) > MAX_DSL_BYTES:
        raise ValueError('DSL input exceeds 16 MiB')
    return data.decode('utf-8', errors='replace')


# Hash DSL after removing comments and whitespace outside quoted strings.
# This is source comparison metadata, not a firmware identity or write authorization.
def normalized_hash(source):
    if len(source) > MAX_DSL_BYTES or len(source.encode('utf-8')) > MAX_DSL_BYTES:
        raise ValueError('DSL input exceeds 16 MiB')
    tokens = []
    i = 0
    while i < len(source):
        if source.startswith('/*', i):
            end = source.find('*/', i + 2)
            if end < 0:
                raise ValueError('Unterminated DSL comment')
            i = end + 2
        elif source.startswith('//', i):
            end = source.find('\n', i + 2)
            i = len(source) if end < 0 else end
        elif source[i] == '"':
            start = i
            i += 1
            while i < len(source):
                if source[i] == '\\':
                    i += 2
                elif source[i] == '"':
                    i += 1
                    break
                else:
                    i += 1
            else:
                raise ValueError('Unterminated DSL string')
            tokens.append(source[start:i])
        else:
            if not source[i].isspace():
                tokens.append(source[i])
            i += 1
    return hashlib.sha256(''.join(tokens).encode()).hexdigest()


# Require exactly one profile whose reviewed declaration patterns all match source.
# Raise ValueError for zero or multiple matches instead of guessing a device.
def match_profile(source, candidates):
    matches = []
    for p in candidates:
        if not all(re.search(pattern, source) for pattern in p['required_patterns']):
            continue
        matches.append(p)
    if len(matches) != 1:
        raise ValueError('No unique reviewed firmware profile matched. The report is ready for a device-support issue.')
    return matches[0]


# Blank out comments while keeping line numbers and offsets.
def strip_comments(source):
    return re.sub(r'/\*.*?\*/|//[^\n]*', lambda match: re.sub(r'[^\n]', ' ', match.group()), source, flags=re.S)


# Return (start, end, path) for every braced block, with the absolute path of its nearest named ACPI object.
def scopes(clean):
    tokens = re.compile(
        r'"(?:\\.|[^"\\\n])*"'
        r'|\b(?:Scope|Device|Method|PowerResource|Processor|ThermalZone)\s*\(\s*([\\^]*[\w.]*)[^{}()]*\)\s*\{|[{}]'
    )
    spans, stack = [], []
    for token in tokens.finditer(clean):
        if token.group().startswith('"'):
            continue
        if token.group() == '}':
            if stack:
                start, path = stack.pop()
                spans.append((start, token.start(), path))
            continue
        path, name = stack[-1][1] if stack else '\\', token.group(1)
        if name:
            while name.startswith('^'):
                path, name = path.rpartition('.')[0] or '\\', name[1:]
            if name.startswith('\\'):
                path = name
            elif name:
                path = path + ('' if path == '\\' else '.') + name
        stack.append((token.end(), path))
    return spans


def scope_at(spans, position):
    return max((span for span in spans if span[0] <= position < span[1]), default=(0, 0, '\\'))[2]


# The bridge reads fields below ec_path, so one DSDT with the profile's OEM table ID must declare each of them there.
def declares_bridge_fields(source, profile):
    clean = strip_comments(source)
    tables = re.findall(
        r'DefinitionBlock\s*\(\s*"[^"]*"\s*,\s*"DSDT"\s*,\s*\w+\s*,\s*"[^"]*"\s*,\s*"([^"]*)"', clean
    )
    if [table.strip() for table in tables] != profile['oem_table_ids']:
        return False
    spans = scopes(clean)
    declared = set()
    for block in re.finditer(r'\b(?:Index|Bank)?Field\s*\([^{}]+?\)\s*\{([^}]+)\}', clean):
        if scope_at(spans, block.start()) == profile['ec_path']:
            declared.update(split_terms(block.group(1)))
    return {profile['lighting_owner_field'], *(item['field'] for item in profile['native_telemetry'])} <= declared


# True when an ACPI embedded controller device declares the standard data and command ports as its own resources.
def declares_standard_ec(source):
    clean = strip_comments(source)
    spans = scopes(clean)
    descriptors = [
        (scope_at(spans, match.start()), int(match.group(1), 16))
        for match in re.finditer(r'\b(?:IO\s*\(\s*\w+\s*,|FixedIO\s*\()\s*0x([0-9A-Fa-f]+)', clean)
    ]
    for device in re.finditer(r'\bName\s*\(\s*_HID\s*,\s*(?:EisaId\s*\(\s*)?"PNP0C09"', clean):
        path = scope_at(spans, device.start())
        ports = {port for scope, port in descriptors if scope == path or scope.startswith(path + '.')}
        if {0x62, 0x66} <= ports:
            return True
    return False


# Substitute a reviewed profile into the read-only named-field bridge template.
# Reject retired raw-access keys and unresolved placeholders before returning DSL.
def render(profile):
    for retired_key in ('verified_writes', 'offsets', 'ec_base', 'ec_size', 'bridge_kind'):
        if retired_key in profile:
            raise ValueError(
                f"Retired bridge key '{retired_key}' is not supported; only read-only named-field bridges are allowed"
            )
    values = dict(profile, profile_name=profile['name'])
    source = (ROOT / 'HardwareProfiles' / 'SSDT-ReYoga-readonly.template.dsl').read_text(encoding='utf-8')
    for key, value in values.items():
        source = source.replace('{{' + key + '}}', str(value))
    if '{{' in source:
        raise ValueError('Profile template has unresolved fields')
    return source


# Run one process for at most 180 seconds and return its status plus decoded output.
# Launch/timeout exceptions remain visible to the caller; nonzero exit is not an exception.
def run(command, cwd=None):
    result = subprocess.run([str(x) for x in command], cwd=cwd, capture_output=True, timeout=180, check=False)
    return {
        'command': [str(x) for x in command],
        'status': result.returncode,
        'stdout': result.stdout.decode('utf-8', errors='replace'),
        'stderr': result.stderr.decode('utf-8', errors='replace'),
    }


# Reuse only checksum-matching cache entries; otherwise fetch at most 32 MiB.
# Validate the pinned SHA-256 before replacing destination; network timeout is 60 seconds.
def download(item, destination):
    if destination.exists() and hashlib.sha256(destination.read_bytes()).hexdigest() == item['sha256']:
        return
    with urllib.request.urlopen(item['url'], timeout=60) as response:
        data = response.read(32 * 1024 * 1024 + 1)
    if len(data) > 32 * 1024 * 1024 or hashlib.sha256(data).hexdigest() != item['sha256']:
        raise ValueError('ACPICA download failed checksum or size validation')
    destination.write_bytes(data)


# Prefer iasl on PATH; otherwise obtain the platform build pinned in acpica.json.
# Offline mode forbids downloads. Downloaded Windows/macOS executables are rechecked per use.
def compiler(offline=False):
    existing = shutil.which('iasl')
    if existing:
        return pathlib.Path(existing)
    lock = json.loads((ROOT / 'Scripts/acpica.json').read_text(encoding='utf-8'))
    directory = CACHE / lock['release'] / platform.system()
    directory.mkdir(parents=True, exist_ok=True)
    executable = directory / ('iasl.exe' if platform.system() == 'Windows' else 'iasl')
    # Cached downloaded executables are checked on every use.
    if platform.system() in ('Windows', 'Darwin'):
        item = lock[platform.system()]['iasl']
        if executable.exists():
            if hashlib.sha256(executable.read_bytes()).hexdigest() != item['sha256']:
                raise ValueError('Cached iasl checksum mismatch')
        elif offline:
            raise ValueError('iasl unavailable in offline mode')
        else:
            download(item, executable)
        if platform.system() == 'Darwin':
            executable.chmod(0o700)
        return executable
    if executable.exists():
        return executable
    if offline:
        raise ValueError('iasl unavailable in offline mode')
    if not shutil.which('make') or not (shutil.which('cc') or shutil.which('gcc')):
        raise ValueError(
            'Install the system C build tools once, or put iasl on PATH. The report can still be exported.'
        )
    archive = directory / 'source.tar.gz'
    download(lock['source'], archive)
    with tarfile.open(archive) as bundle:
        for member in bundle.getmembers():
            target = (directory / member.name).resolve()
            if not target.is_relative_to(directory.resolve()) or not (member.isfile() or member.isdir()):
                raise ValueError('Unsafe ACPICA archive entry')
        bundle.extractall(directory)
    sources = list(directory.glob('acpica-*/generate/unix'))
    if len(sources) != 1:
        raise ValueError('ACPICA source layout changed')
    result = run(['make', 'iasl', '-j2'], cwd=sources[0])
    (directory / 'build.log').write_text(result['stdout'] + result['stderr'], encoding='utf-8')
    if result['status']:
        raise ValueError('ACPICA build failed; see ' + str(directory / 'build.log'))
    shutil.copy2(sources[0] / 'bin/iasl', executable)
    return executable


# Supplement registry ACPI tables with GetSystemFirmwareTable output, deduplicated by hash.
# Only DSDT/SSDT are exported; the Windows API cannot enumerate duplicate SSDT signatures.
def windows_tables(directory):
    import windows_support

    registry = windows_support.registry_tables(directory)
    # GetSystemFirmwareTable reads firmware through Windows; no physical-memory driver.
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    enum = kernel.EnumSystemFirmwareTables
    get = kernel.GetSystemFirmwareTable
    enum.argtypes = [ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32]
    get.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32]
    enum.restype = get.restype = ctypes.c_uint32
    provider = int.from_bytes(b'ACPI', 'big')
    size = enum(provider, None, 0)
    if not size or size > 1024 * 1024 or size % 4:
        if registry:
            return registry
        raise OSError('Windows could not enumerate ACPI tables: ' + str(ctypes.get_last_error()))
    buffer = ctypes.create_string_buffer(size)
    if enum(provider, buffer, size) != size:
        raise OSError('ACPI table inventory changed; retry')
    files = list(registry)
    seen = set()
    hashes = {hashlib.sha256(p.read_bytes()).hexdigest() for p in files}
    for offset in range(0, size, 4):
        identifier = int.from_bytes(buffer.raw[offset : offset + 4], 'little')
        if identifier in seen:
            continue
        seen.add(identifier)
        length = get(provider, identifier, None, 0)
        if not 36 <= length <= 16 * 1024 * 1024:
            continue
        table = ctypes.create_string_buffer(length)
        if get(provider, identifier, table, length) != length:
            continue
        signature = table.raw[:4].decode('ascii', errors='replace')
        if signature not in ('DSDT', 'SSDT'):
            continue
        digest = hashlib.sha256(table.raw).hexdigest()
        if digest in hashes:
            continue
        hashes.add(digest)
        path = directory / f'{signature}-{len(files):02d}.aml'
        path.write_bytes(table.raw)
        files.append(path)
    return files


# Return passive OS/registry discovery plus optional reviewed Windows getter results.
# No probe result grants model-specific control or write permission.
def inventory(windows_live=False):
    report = {'platform': platform.system(), 'release': platform.release(), 'probes': {}, 'services': []}
    if platform.system() == 'Windows':
        import windows_support

        report['privileges'] = windows_support.privileges()
        report['windows'] = windows_support.inventory(live=windows_live)
    elif platform.system() == 'Darwin':
        report['probes']['os'] = run(['sw_vers'])

        # Context probes are optional: a missing tool or unset variable is recorded, not fatal.
        def context(command):
            try:
                return run(command)
            except (OSError, subprocess.SubprocessError) as error:
                return {'command': command, 'status': None, 'reason': str(error)}

        report['probes']['hardware'] = context(['sysctl', 'hw.model', 'machdep.cpu.brand_string'])
        # boot-args and the OpenCore version; Lilu, VirtualSMC and ReYogaSMC load state and versions.
        report['probes']['boot_args'] = context(['nvram', 'boot-args'])
        report['probes']['opencore_version'] = context(
            ['nvram', '4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:opencore-version']
        )
        loaded = context(['kmutil', 'showloaded', '--list-only'])
        loaded['stdout'] = '\n'.join(
            line for line in loaded.get('stdout', '').splitlines() if re.search(r'Lilu|VirtualSMC|ReYoga', line)
        )
        report['probes']['loaded_kexts'] = loaded
        # Every ReYogaSMC service derives from ReYogaBaseService; depth 1 leaves out user clients.
        services = [('ReYogaBaseService', None), ('IOHIDDevice', HID_KEYS)]
        for name, keys in services:
            raw = subprocess.run(['ioreg', '-a', '-r', '-d', '1', '-c', name], capture_output=True, timeout=30)
            if raw.returncode or not raw.stdout.strip():
                report['probes'][name] = {'status': raw.returncode, 'reason': raw.stderr.decode(errors='replace')}
                continue
            for entry in plistlib.loads(raw.stdout):
                properties = {
                    key: value
                    for key, value in entry.items()
                    if (key in keys if keys else key not in EXPORTED_PROPERTIES)
                    and not (isinstance(value, bytes) and len(value) > MAX_PROPERTY_BYTES)
                }
                report['services'].append(
                    {'query': name, 'class': entry.get('IOObjectClass', name), 'properties': properties}
                )
    return report


# Recognize only literal ASL integers, Zero and One; return None for expressions.
def constant(text):
    text = text.strip()
    if text in ('Zero', 'One'):
        return 0 if text == 'Zero' else 1
    if re.fullmatch(r'0x[0-9A-Fa-f]+|[0-9]+', text):
        return int(text, 16 if text.startswith('0x') else 10)
    return None


# Split comma-separated ASL terms outside parentheses; this is not a full ASL parser.
def split_terms(text):
    terms, start, depth = [], 0, 0
    for index, char in enumerate(text):
        if char == '(':
            depth += 1
        elif char == ')':
            depth -= 1
        elif char == ',' and depth == 0:
            terms.append(text[start:index].strip())
            start = index + 1
    terms.append(text[start:].strip())
    return terms


# Describe static Field declarations in bits and bytes using literal offsets/widths.
# Dynamic widths suspend offset inference; declared SystemMemory addresses are evidence only.
def scan_fields(clean, regions):
    fields = []
    for block in re.finditer(r'(?<![\w])Field\s*\(([^{}]+?)\)\s*\{([^}]+)\}', clean):
        region = block.group(1).split(',')[0].strip()
        candidates = [r for r in regions if r['name'] == region]
        base = (
            constant(candidates[0]['base_expression'])
            if len(candidates) == 1 and candidates[0]['space'] == 'SystemMemory'
            else None
        )
        bit_offset = 0
        terms = split_terms(block.group(2))
        index = 0
        while index < len(terms):
            term = terms[index]
            offset = re.fullmatch(r'Offset\s*\(([^)]+)\)', term)
            if offset:
                value = constant(offset.group(1))
                bit_offset = value * 8 if value is not None else None
                index += 1
                continue
            if term.startswith(('AccessAs', 'Connection', 'ExtendedAccess')):
                index += 1
                continue
            if index + 1 >= len(terms):
                break
            width = constant(terms[index + 1])
            if re.fullmatch(r'[A-Z_][A-Z0-9_]{0,3}', term):
                item = {
                    'name': term,
                    'region': region,
                    'bit_offset': bit_offset,
                    'bit_width': width,
                    'declaration_line': clean[: block.start()].count('\n') + 1,
                }
                if bit_offset is not None:
                    item['byte_offset'] = bit_offset // 8
                    item['bit_in_byte'] = bit_offset % 8
                    if base is not None:
                        item['declared_memory_address'] = hex(base + bit_offset // 8)
                fields.append(item)
            # Dynamic lengths stop relative offset inference until a literal Offset.
            bit_offset = bit_offset + width if bit_offset is not None and width is not None else None
            index += 2
    return fields


# Decode literal WMI _WDG buffers as 20-byte entries with little-endian GUID fields.
# Flags 0x02/0x08 identify methods/events; incomplete or dynamic buffers stay unparsed.
def decode_wdg(buffers):
    entries = []
    for index, text in enumerate(buffers):
        tokens = [x.strip() for x in text.split(',') if x.strip()]
        values = [constant(x) for x in tokens]
        if any(x is None or x > 255 for x in values) or len(values) % 20:
            entries.append({'buffer': index, 'reason': 'Nonliteral or incomplete WDG buffer; inspect source'})
            continue
        data = bytes(values)
        for offset in range(0, len(data), 20):
            row = data[offset : offset + 20]
            flags = row[19]
            entries.append(
                {
                    'buffer': index,
                    'guid': str(uuid.UUID(bytes_le=row[:16])),
                    'object_id_hex': row[16:18].hex(),
                    'object_id': row[16:18].decode('ascii', errors='replace') if not flags & 8 else None,
                    'instance_count': row[18],
                    'flags': flags,
                    'method': bool(flags & 2),
                    'event': bool(flags & 8),
                }
            )
    return entries


# Extract static declarations without executing AML or inferring hardware units.
# Aliases, banked/indexed fields and dynamic expressions still require manual review.
def scan(source):
    clean = strip_comments(source)
    regions = [
        {'name': m[0], 'space': m[1], 'base_expression': m[2].strip(), 'length_expression': m[3].strip()}
        for m in re.findall(r'OperationRegion\s*\(\s*([\\\w.]+)\s*,\s*(\w+)\s*,\s*([^,\n]+),\s*([^\)\n]+)\)', clean)
    ]
    wdg = re.findall(r'Name\s*\(\s*_WDG\s*,\s*Buffer[^\{]*\{([^}]+)\}', clean)
    return {
        'methods': [
            {'name': m[0], 'arguments': int(m[1])} for m in re.findall(r'Method\s*\(\s*([\\\w.]+)\s*,\s*([0-7])', clean)
        ],
        'regions': regions,
        'fields': scan_fields(clean, regions),
        'wmi_guids': decode_wdg(wdg),
        'device_ids': sorted(set(re.findall(r'(?:PNP|LEN|VPC|ITE)[0-9A-Fa-f]{4}', clean))),
        'wmi_buffers': wdg,
        'field_blocks': re.findall(r'Field\s*\([^\{]+\{[^}]+\}', clean),
        'limits': 'Static declarations only. Namespace aliases, banked/indexed fields, dynamic expressions and units require review. Declared addresses are not control instructions.',
    }


# Inspect the first 8 KiB for an ASL DefinitionBlock, or return the binary signature.
def table_signature(path):
    with path.open('rb') as stream:
        header = stream.read(8192)
    if path.suffix.lower() == '.dsl':
        text = header.decode('utf-8', errors='replace')
        match = re.search(r'DefinitionBlock\s*\(\s*"[^"]*"\s*,\s*"(DSDT|SSDT)"', text)
        return match.group(1) if match else None
    return header[:4].decode('ascii', errors='replace')


# Parse CLI inputs; only an interactive macOS terminal prompts for an optional dump path.
def parse_arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--acpi', type=pathlib.Path, help='Directory of AML/DAT/DSL tables, or a single table')
    parser.add_argument('--dsdt', type=pathlib.Path, help='Alias for a DSDT input')
    parser.add_argument(
        '--output',
        type=pathlib.Path,
        default=pathlib.Path('ReYoga-report-' + datetime.datetime.now().strftime('%Y%m%d-%H%M%S')),
        help='New export directory',
    )
    parser.add_argument('--model', default='', help='Model label for generated SSDT filename')
    parser.add_argument('--compile', action='store_true', help='Request compiler setup even for source input')
    parser.add_argument('--source-only', action='store_true', help='Export a matched bridge without compiling it')
    parser.add_argument('--offline', action='store_true', help='Disable dependency downloads')
    parser.add_argument('--iasl', type=pathlib.Path, help='Use a specific iasl executable')
    parser.add_argument('--ec-read', action='store_true', help='Collect a live unbanked EC snapshot on Windows/Linux')
    parser.add_argument('--windows-live', action='store_true', help='Run reviewed Windows getter probes; no setters')
    parser.add_argument('--windows-report', type=pathlib.Path, help='Attach a previously collected Windows JSON report')
    args = parser.parse_args(argv)
    if not (args.acpi or args.dsdt) and platform.system() == 'Darwin' and sys.stdin.isatty():
        path = input('ACPI dump directory or DSDT path (blank for runtime report only): ').strip().strip('"\'')
        if path:
            args.acpi = pathlib.Path(path).expanduser()
    return args


# Copy supplied DSDT/SSDT or collect platform tables into the isolated export directory.
# Record individual failures in report; never modify input tables or install AML.
def collect_tables(args, tables, report):
    inputs = []
    input_path = args.acpi or args.dsdt
    if input_path:
        try:
            inputs = sorted(input_path.iterdir()) if input_path.is_dir() else [input_path]
            inputs = [p for p in inputs if p.suffix.lower() in ('.aml', '.dat', '.dsl')]
            for index, path in enumerate(inputs):
                try:
                    if table_signature(path) not in ('DSDT', 'SSDT'):
                        report['excluded_tables'].append(
                            {'file': path.name, 'reason': 'Only DSDT and SSDT are needed for this workflow'}
                        )
                        continue
                    shutil.copy2(path, tables / f'{index:03d}-{path.name}')
                except OSError as error:
                    report['errors'].append({'stage': 'input', 'file': path.name, 'reason': str(error)})
        except OSError as error:
            report['errors'].append({'stage': 'input', 'reason': str(error)})
        inputs = sorted(tables.iterdir())
    elif platform.system() == 'Windows':
        try:
            inputs = windows_tables(tables)
            report['windows_acpi_limit'] = (
                'Registry tables supplement the firmware API, which returns only the first table for duplicate SSDT signatures. A complete dump is still needed if tables are missing.'
            )
        except OSError as error:
            report['errors'].append({'stage': 'firmware_dump', 'reason': str(error)})
    elif platform.system() == 'Linux':
        for path in sorted(pathlib.Path('/sys/firmware/acpi/tables').glob('*')):
            if path.name.startswith(('DSDT', 'SSDT')) and path.is_file():
                try:
                    target = tables / (path.name + '.aml')
                    target.write_bytes(path.read_bytes())
                    inputs.append(target)
                except OSError as error:
                    report['errors'].append({'stage': 'firmware_dump', 'reason': str(error)})
    return inputs


# Resolve iasl when needed and try one cross-table disassembly. Firmware often ships SSDTs that define the same
# names for different configurations, which stops -da; each table is then disassembled with the others loaded as
# external references (-e), and alone only when that fails too. Errors stay in the report.
def disassemble_tables(args, binaries, tables, report):
    iasl = None
    if binaries or args.compile:
        try:
            iasl = args.iasl.resolve() if args.iasl else compiler(args.offline)
            report['compiler'] = run([iasl, '-v'])
            if binaries:
                result = run([iasl, '-da', *binaries], cwd=tables)
                report['disassembly'] = result
                if result['status']:
                    fallback = []
                    for path in binaries:
                        others = [other.name for other in binaries if other != path]
                        item = run([iasl, '-e', *others, '-d', path.name], cwd=tables) if others else {'status': 1}
                        item['external_references'] = item['status'] == 0
                        if item['status']:
                            item = run([iasl, '-d', path.name], cwd=tables)
                            item['external_references'] = False
                        fallback.append(item)
                    report['disassembly']['individual_tables'] = fallback
                    resolved = sum(item['external_references'] for item in fallback)
                    report['disassembly']['cross_table_resolution'] = (
                        f'combined disassembly failed; {resolved} of {len(fallback)} tables resolved against the others'
                    )
                    if any(item['status'] for item in fallback):
                        report['errors'].append(
                            {
                                'stage': 'disassembly',
                                'reason': 'Some tables failed individual disassembly; inspect the retained compiler results',
                            }
                        )
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            iasl = None
            report['errors'].append({'stage': 'compiler', 'reason': str(error)})
    return iasl


# Record AML header evidence and bounded DSL declaration analysis; the table checksum is not required.
# The combined DSL limit is 16 MiB; return sources and combined text.
def analyze_tables(binaries, tables, report):
    for path in binaries:
        data = path.read_bytes()
        valid = len(data) >= 36 and int.from_bytes(data[4:8], 'little') == len(data)
        report['acpi'].append({'file': path.name, 'sha256': hashlib.sha256(data).hexdigest(), 'valid_header': valid})
    sources = sorted(p for p in tables.iterdir() if p.suffix.lower() == '.dsl')
    combined_parts = []
    combined_size = 0
    for path in sources:
        source = read_dsl(path)
        combined_size += len(source.encode('utf-8')) + 1
        if combined_size > MAX_DSL_BYTES:
            raise ValueError('Combined DSL input exceeds 16 MiB')
        report['acpi'].append(
            {'file': path.name, 'normalized_sha256': normalized_hash(source), 'declarations': scan(source)}
        )
        combined_parts.append(source)
    combined = '\n'.join(combined_parts)
    return sources, combined


# Try combined declaration evidence first, then each source independently.
# Return None when no source yields a unique reviewed profile, or when machine or bios, the identity Windows
# reports for the computer the tables came from, names another laptop.
def select_bridge_profile(combined, sources, machine='', bios=''):
    candidates = [
        profile
        for profile in profiles()
        if (not machine or machine in profile['machine_types']) and (not bios or bios in profile['bios_families'])
    ]
    for source in (combined, *map(read_dsl, sources)):
        try:
            profile = match_profile(source, candidates)
        except ValueError:
            continue
        if declares_bridge_fields(source, profile):
            return profile
    return None


# Write matched read-only DSL and optionally compile it with iasl.
# Record compilation failures; successful source export alone is not compiled AML.
def export_bridge(args, profile, output, iasl, report):
    if not profile:
        return iasl
    label = re.sub(r'[^A-Za-z0-9]+', '-', args.model or profile['id']).strip('-')[:32] or 'device'
    bridge = output / f'SSDT-ReYoga-{label}.dsl'
    bridge.write_text(render(profile), encoding='utf-8')
    report['generation'] = {
        'status': 'generated',
        'profile': profile['id'],
        'source': bridge.name,
        'validation': profile['validation'],
        'read_only': True,
    }
    if not args.source_only and not iasl:
        try:
            iasl = args.iasl.resolve() if args.iasl else compiler(args.offline)
            report['compiler'] = run([iasl, '-v'])
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            iasl = None
            report['errors'].append({'stage': 'compiler', 'reason': str(error)})
    if not args.source_only and iasl:
        try:
            result = run([iasl, '-tc', bridge], cwd=output)
        except (OSError, subprocess.SubprocessError) as error:
            result = {'status': None, 'reason': str(error)}
        report['generation']['compile'] = result
        if result['status'] != 0:
            report['errors'].append({'stage': 'compile', 'reason': 'Compilation failed; do not install the AML'})
    return iasl


# Count collected and failed Windows WMI work; access denials are errors, unsupported methods are not.
def windows_results(report):
    windows = (report.get('inventory') or {}).get('windows') or {}
    probes = windows.get('probes') or []
    instances = windows.get('instances') or []

    def tally(items):
        collected = sum(item.get('status') == 'collected' for item in items)
        denied = sum('denied' in str(item.get('reason', '')).lower() for item in items)
        return {'collected': collected, 'failed': len(items) - collected, 'denied': denied, 'total': len(items)}

    return {
        'classes': len(windows.get('classes') or []),
        'instances': tally(instances),
        'getters': tally(probes),
        'computer': windows.get('computer') or {},
        'bios': windows.get('bios') or {},
    }


# One line per collected area, for the console and device-support.md.
def summary_lines(report):
    lines = []
    inventory = report.get('inventory', {})
    if inventory.get('platform') == 'Windows':
        result = windows_results(report)
        computer, bios = result['computer'], result['bios']
        lines.append(
            'Model: {} {}, BIOS {}, EC firmware {}.{}'.format(
                computer.get('Manufacturer', '?'),
                computer.get('Model', '?'),
                bios.get('SMBIOSBIOSVersion', '?'),
                bios.get('EmbeddedControllerMajorVersion', '?'),
                bios.get('EmbeddedControllerMinorVersion', '?'),
            )
        )
        privileges = inventory.get('privileges', {})
        lines.append(
            'Administrator: {}, PawnIO installed: {}'.format(
                'yes' if privileges.get('administrator') else 'no', 'yes' if privileges.get('pawnio_installed') else 'no'
            )
        )
        lines.append(
            'WMI: {} classes, {}/{} instances read, {}/{} getter calls answered'.format(
                result['classes'],
                result['instances']['collected'],
                result['instances']['total'],
                result['getters']['collected'],
                result['getters']['total'],
            )
        )
    elif inventory.get('platform') == 'Darwin':
        probes = inventory.get('probes', {})
        version = re.search(r'ProductVersion:\s*(\S+)', probes.get('os', {}).get('stdout', ''))
        model = re.search(r'hw\.model:\s*(\S+)', probes.get('hardware', {}).get('stdout', ''))
        lines.append(
            'macOS {}, model {}'.format(version.group(1) if version else '?', model.group(1) if model else '?')
        )
        kexts = re.findall(r'([A-Za-z][\w.-]+)\s+\(([^)\s]+)\)', probes.get('loaded_kexts', {}).get('stdout', ''))
        lines.append('Loaded: ' + (', '.join(f'{name} {version}' for name, version in kexts) or 'no Lilu, VirtualSMC or ReYogaSMC'))
        services = sorted(
            {
                service['class']
                for service in inventory.get('services', [])
                if service.get('query') == 'ReYogaBaseService'
            }
        )
        lines.append('ReYogaSMC services: ' + (', '.join(services) or 'none'))
    else:
        lines.append('Platform: {} {}'.format(inventory.get('platform', '?'), inventory.get('release', '')))
    disassembly = report.get('disassembly', {})
    lines.append(
        'ACPI tables: {} ({})'.format(
            report.get('coverage', {}).get('table_count', 0),
            disassembly.get('cross_table_resolution', 'combined disassembly succeeded')
            if disassembly
            else 'not disassembled',
        )
    )
    ec = report.get('ec', {})
    lines.append('EC snapshot: ' + ec.get('status', 'not_requested') + (': ' + ec['reason'] if ec.get('reason') else ''))
    lines.append('Bridge SSDT: ' + report['generation']['status'])
    return lines


# Write JSON/Markdown evidence and ZIP the completed export directory.
# Return nonzero when report contains errors; generated AML still needs user review.
def write_report(output, report):
    (output / 'report.json').write_text(json.dumps(report, indent=2, default=str) + '\n', encoding='utf-8')
    summary = (
        '# ReYoga device support\n\n'
        + 'Generation: '
        + report['generation']['status']
        + '\n\n'
        + 'Attach report.json and the ACPI tables after checking them for private data.\n\n'
        + '## Collected\n\n'
        + '\n'.join('* ' + line for line in summary_lines(report))
        + '\n\n'
        + '## Observed behavior\n\nModel / BIOS:\nmacOS / bootloader:\nFeature / expected / actual:\nSteps to reproduce:\nSleep and AC/battery behavior:\n\n'
        + '## Review needed\n\n'
        + '\n'.join('* ' + x for x in report['coverage']['requires_review'])
        + '\n'
    )
    (output / 'device-support.md').write_text(summary, encoding='utf-8')
    shutil.make_archive(str(output), 'zip', root_dir=output)
    for line in summary_lines(report):
        print(line)
    print('Report: ' + str(output / 'report.json'))
    print('Export: ' + str(output) + '.zip')
    if report['generation']['status'] == 'generated':
        print('Bridge: ' + report['generation']['source'])
        if report['generation'].get('compile', {}).get('status') == 0:
            print('AML compiled; review it before adding it to your bootloader.')
    for error in report['errors']:
        print(error['stage'] + ': ' + error['reason'], file=sys.stderr)
    if report['generation']['status'] == 'unmatched':
        print('Unknown firmware: export is ready; an SSDT needs a reviewed profile.')
    return 1 if report['errors'] else 0


# Create a fresh export directory, collect evidence and optionally produce a read-only bridge.
# Existing directories/ZIPs are rejected; live EC and Windows getter probes require explicit flags.
def main(argv=None):
    import ec_reader

    args = parse_arguments(argv)
    output = args.output.resolve()
    # Keep exports isolated so source files and prior reports cannot be overwritten.
    if pathlib.Path(str(output) + '.zip').exists():
        raise ValueError('Export ZIP already exists; choose a new output directory')
    output.mkdir(parents=True, exist_ok=False)
    tables = output / 'tables'
    tables.mkdir()
    report = {
        'schema_version': 1,
        'tool': 'ReYoga',
        'errors': [],
        'excluded_tables': [],
        'acpi': [],
        'generation': {'status': 'unmatched'},
    }
    try:
        report['inventory'] = inventory(args.windows_live)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        report['errors'].append({'stage': 'inventory', 'reason': str(error)})
    privileges = report.get('inventory', {}).get('privileges', {})
    if (args.windows_live or args.ec_read) and privileges and not privileges.get('administrator'):
        report['errors'].append(
            {
                'stage': 'privileges',
                'reason': 'Not running as administrator, so Windows denies WMI getter calls and EC reads. Run Scripts\\ReYoga.cmd, which asks for administrator rights',
            }
        )
    if args.ec_read and privileges and not privileges.get('pawnio_installed'):
        report['errors'].append(
            {'stage': 'pawnio', 'reason': 'PawnIO is not installed, so the EC snapshot is skipped. Install it from https://pawnio.eu'}
        )
    windows = report.get('inventory', {}).get('windows', {})
    if windows.get('status') == 'failed' or windows.get('process_status'):
        report['errors'].append(
            {
                'stage': 'windows_inventory',
                'reason': windows.get('reason')
                or f"PowerShell exited with status {windows['process_status']}; inventory.windows may be incomplete",
            }
        )
    if args.windows_live and windows:
        denied = windows_results(report)['getters']['denied']
        if denied:
            report['errors'].append(
                {'stage': 'windows_probes', 'reason': f'Windows denied {denied} WMI getter calls; see inventory.windows.probes'}
            )
    if args.windows_report:
        try:
            imported = json.loads(args.windows_report.read_text(encoding='utf-8-sig'))
            report['windows_evidence'] = {
                'source_sha256': hashlib.sha256(args.windows_report.read_bytes()).hexdigest(),
                'data': imported,
                'live_wmi_present': bool(
                    imported.get('live_wmi_results')
                    or imported.get('probes')
                    or windows_results(imported)['getters']['collected']
                ),
                'live_ec_present': bool(
                    imported.get('live_ec_dump') or (imported.get('ec') or {}).get('status') == 'collected'
                ),
            }
        except (OSError, ValueError) as error:
            report['errors'].append({'stage': 'windows_report', 'reason': str(error)})
    inputs = collect_tables(args, tables, report)
    binaries = [path for path in inputs if path.suffix.lower() != '.dsl']
    iasl = disassemble_tables(args, binaries, tables, report)
    sources, combined = analyze_tables(binaries, tables, report)
    # Supplied tables can come from another computer, so they prove neither this model nor its EC ports.
    local = not (args.acpi or args.dsdt)
    firmware = windows_results(report)
    profile = select_bridge_profile(
        combined,
        sources,
        machine=(firmware['computer'].get('Model') or '') if local else '',
        bios=(firmware['bios'].get('SMBIOSBIOSVersion') or '')[:4] if local else '',
    )
    iasl = export_bridge(args, profile, output, iasl, report)
    report['ec'] = ec_reader.collect(
        output, args.ec_read and local and declares_standard_ec(combined), args.ec_read, args.offline
    )
    if args.ec_read and report['ec']['status'] in ('unavailable', 'partial'):
        report['errors'].append(
            {
                'stage': 'ec',
                'reason': report['ec'].get(
                    'reason', 'Snapshot stopped after an EC transaction failure; inspect the per-byte failures'
                ),
            }
        )
    collected = {
        'ACPI source declarations': sources,
        'table fingerprints': report['acpi'],
        'OS inventory': report.get('inventory'),
        'ReYogaSMC and HID service properties': report.get('inventory', {}).get('services'),
        'Windows getter results': firmware['getters']['collected'],
        'EC snapshot': report['ec']['status'] == 'collected',
        'partial EC snapshot': report['ec']['status'] == 'partial',
    }
    report['coverage'] = {
        'table_count': len(inputs),
        'source_count': len(sources),
        'profile_matched': profile is not None,
        'compiler_available': iasl is not None,
        'collected': [name for name, present in collected.items() if present],
        'requires_review': [
            'EC field meaning and units',
            'WMI method payloads',
            'USB HID protocol',
            'hotkey mapping',
            'fan-write safety',
        ],
        'reason': 'ACPI does not describe every firmware interface. The ACPI analysis is static and calls no firmware methods; --windows-live calls only the reviewed WMI getters. No EC registers are written. EC snapshots cover only the declared standard address space.',
    }
    return write_report(output, report)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print('ReYoga: ' + str(error), file=sys.stderr)
        sys.exit(1)
