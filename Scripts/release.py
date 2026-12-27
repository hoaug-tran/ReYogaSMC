# SPDX-License-Identifier: GPL-2.0-only
"""Plan versions, extract changelog notes and validate release packages."""

import argparse
import hashlib
import json
import os
import pathlib
import plistlib
import re
import subprocess
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
PROJECT = pathlib.Path('ReYogaSMC.xcodeproj/project.pbxproj')
CHANGELOG = pathlib.Path('Changelog.md')
# These two metadata paths may change during release preparation; all other source must be committed.
METADATA = (PROJECT.as_posix(), CHANGELOG.as_posix())


# Run Git in repository root and return trimmed UTF-8 output; propagate command failures.
def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, text=True, encoding='utf-8').strip()


# Parse a strict three-component decimal release version; reject prerelease text here.
def version_tuple(value):
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', value):
        raise ValueError('Expected a major.minor.patch version')
    return tuple(map(int, value.split('.')))


# Accept empty/stable or alpha.N, beta.N, rc.N with a positive, nonzero number.
def validate_prerelease(value):
    if not value:
        return ''
    if not re.fullmatch(r'(?:alpha|beta|rc)\.[1-9][0-9]*', value):
        raise ValueError('Expected prerelease tag like alpha.1, beta.1, or rc.1')
    return value


# Return version/prerelease for an exact v-prefixed tag ref, or None for other refs.
def parse_prerelease_ref(ref):
    match = re.fullmatch(r'refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)-((?:alpha|beta|rc)\.[1-9][0-9]*)', ref or '')
    return (match.group(1), match.group(2)) if match else None


# Choose one greater than the largest local sequence for this version/channel.
def next_prerelease_number(version, channel):
    if channel not in ('alpha', 'beta', 'rc'):
        raise ValueError('Expected prerelease channel alpha, beta, or rc')
    pattern = re.compile(r'v' + re.escape(version) + r'-' + re.escape(channel) + r'\.([1-9][0-9]*)')
    numbers = []
    for tag in git('tag', '-l', f'v{version}-{channel}.*').splitlines():
        match = pattern.fullmatch(tag.strip())
        if match:
            numbers.append(int(match.group(1)))
    return max(numbers, default=0) + 1


# Allow only project/changelog release metadata to differ from HEAD.
# Reject dirty or untracked source before release preparation.
def require_clean_source():
    changed = git('diff', '--name-only', 'HEAD').splitlines()
    untracked = git('ls-files', '--others', '--exclude-standard').splitlines()
    if any(path not in METADATA for path in changed + untracked):
        raise ValueError('Release source has uncommitted files; commit the reviewed source before preparing a release')


# Hash tracked and unignored files with the current Git revision for build provenance.
def source_snapshot():
    paths = git('ls-files', '--cached', '--others', '--exclude-standard', '-z').split('\0')
    files = {
        name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
        for name in sorted(set(paths))
        if name and (ROOT / name).is_file()
    }
    return {'revision': git('rev-parse', 'HEAD'), 'files': files}


# Compare recorded file hashes with the checkout; reject source drift after a build.
def verify_snapshot(path):
    snapshot = json.loads(pathlib.Path(path).read_text(encoding='utf-8'))
    if snapshot['files'] != source_snapshot()['files']:
        raise ValueError('Source changed after build; rebuild before packaging')
    return snapshot


# Require one CURRENT_PROJECT_VERSION shared by all Xcode configurations.
def project_version(text):
    values = set(re.findall(r'CURRENT_PROJECT_VERSION = ([0-9.]+);', text))
    if len(values) != 1:
        raise ValueError('Project configurations must use one version')
    value = values.pop()
    version_tuple(value)
    return value


# Apply conventional-commit major/minor/patch policy to the supplied release messages.
def bump(version, messages):
    major, minor, patch = version_tuple(version)
    if any(re.search(r'^[a-z]+(?:\([^\n]+\))?!:|^BREAKING[ -]CHANGE:', message, re.M) for message in messages):
        return f'{major + 1}.0.0'
    if any(re.match(r'feat(?:\([^\n]+\))?:', message) for message in messages):
        return f'{major}.{minor + 1}.0'
    return f'{major}.{minor}.{patch + 1}'


# Classify paths that affect release version planning; Markdown and test-only changes do not ship.
def shipped(path):
    if path.endswith('.md'):
        return False
    if path.startswith(
        (
            'ReYogaSMC/',
            'ReYogaSMCApp/',
            'ReYogaSMCHelper/',
            'ReYogaSMCFanHelper/',
            'ReYogaSMCUpdateInstaller/',
            'HardwareProfiles/',
        )
    ):
        return True
    localizations = {
        f'{language}.lproj/{name}.strings'
        for language in ('en', 'vi', 'zh-Hans', 'it')
        for name in ('Localizable', 'InfoPlist')
    }
    return (
        path in localizations
        or path == PROJECT.as_posix()
        or (
            path.startswith('Scripts/')
            and pathlib.PurePosixPath(path).name
            not in ('release.py', 'generate_firmware_profiles.py', 'check_format.py', 'test-support.sh')
        )
    )


# Return one exact level-two changelog section, excluding neighboring release sections.
def section(text, heading):
    match = re.search(r'^## ' + re.escape(heading) + r'\s*\n(.*?)(?=^## |\Z)', text, re.M | re.S)
    return match.group(1).strip() if match else ''


# Use exact stable-release notes, or promote Unreleased; return revised changelog and notes.
# Prerelease notes cannot silently stand in for a missing stable section.
def prepare(changelog, version, messages):
    existing = section(changelog, version)
    pending = section(changelog, 'Unreleased')
    if existing:
        if pending:
            raise ValueError('Move pending changes to the versioned changelog section')
        return changelog, existing + '\n'
    if not pending and re.search(
        r'^## ' + re.escape(version) + r'-(?:alpha|beta|rc)\.[1-9][0-9]*\s*$', changelog, re.M
    ):
        raise ValueError(f'Add separate stable release notes for {version}')
    notes = pending or '\n'.join('- ' + message.splitlines()[0] for message in messages)
    if not notes:
        raise ValueError('Release notes are empty')
    if pending:
        changelog = re.sub(r'^## Unreleased\s*$', '## ' + version, changelog, count=1, flags=re.M)
    else:
        changelog = changelog.replace('# Releases\n', '# Releases\n\n## ' + version + '\n\n' + notes + '\n', 1)
    if section(changelog, version) != notes:
        raise ValueError('Changelog section could not be created')
    return changelog, notes + '\n'


# Require notes for the exact version/channel/number and matching tag.
# Return those notes with commit provenance; do not merge older prerelease sections.
def prepare_prerelease(changelog, version, prerelease, tag, revision):
    version_tuple(version)
    prerelease = validate_prerelease(prerelease)
    if not prerelease:
        raise ValueError('Pre-release notes require a prerelease tag')
    heading = f'{version}-{prerelease}'
    if tag != 'v' + heading:
        raise ValueError('Pre-release tag does not match the changelog version')
    body = section(changelog, heading)
    if not body:
        raise ValueError(f'Release notes are missing for {heading}')
    short_sha = revision[:7]
    header = (
        '> [!WARNING]\n'
        f'> Pre-release build (`{tag}`, commit `{short_sha}`). '
        'Test before deploying to a daily-driver EFI and report issues with an exported diagnostics archive.\n\n'
    )
    return header + body + '\n'


# Calculate version/tag/publish intent from reachable stable tags and shipped source changes.
# Validate requested prerelease identity and reject a tag already owned by another revision.
def plan(ref='', prerelease_channel='', prerelease_number=''):
    ref = (ref or '').strip()
    prerelease_channel = (prerelease_channel or '').strip()
    prerelease_number = (prerelease_number or '').strip()
    current = project_version((ROOT / PROJECT).read_text(encoding='utf-8'))
    tags = [tag for tag in git('tag', '--merged', 'HEAD').splitlines() if re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag)]
    latest = max(tags, key=lambda tag: version_tuple(tag[1:])) if tags else None
    revision = git('rev-parse', 'HEAD')
    span = latest + '..HEAD' if latest else 'HEAD'
    paths = git('diff', '--name-only', latest, 'HEAD').splitlines() if latest else git('ls-files').splitlines()
    changed = any(shipped(path) for path in paths)
    source_paths = sorted({path for path in paths + git('ls-files').splitlines() if shipped(path)})
    messages = [
        message.strip()
        for message in git('log', '--format=%B%x00', span, '--', *source_paths).split('\x00')
        if message.strip()
    ]
    version = current
    at_tag = latest is not None and git('rev-list', '-n', '1', latest) == revision
    if latest and changed:
        version = current if version_tuple(current) > version_tuple(latest[1:]) else bump(latest[1:], messages)
    tag_match = parse_prerelease_ref(ref)
    if tag_match:
        tag_version, prerelease = tag_match
        if latest is not None and version_tuple(tag_version) <= version_tuple(latest[1:]):
            raise ValueError(f'Pre-release version {tag_version} must exceed latest stable release {latest}')
        if tag_version not in (version, current):
            raise ValueError(f'Pre-release tag version {tag_version} does not match planned version {version}')
        version = tag_version
        tag = f'v{version}-{prerelease}'
        publish = True
    elif prerelease_channel:
        if prerelease_channel not in ('alpha', 'beta', 'rc'):
            raise ValueError('Expected prerelease channel alpha, beta, or rc')
        if latest is not None and version_tuple(version) <= version_tuple(latest[1:]):
            raise ValueError(f'Pre-release version {version} must exceed latest stable release {latest}')
        if prerelease_number:
            if not re.fullmatch(r'[1-9][0-9]*', prerelease_number):
                raise ValueError('Expected a positive integer prerelease number')
            candidate_tag = f'v{version}-{prerelease_channel}.{prerelease_number}'
            existing = git('tag', '-l', candidate_tag).splitlines()
            if existing and git('rev-list', '-n', '1', candidate_tag) != revision:
                raise ValueError(f'Pre-release tag {candidate_tag} already points to a different commit')
            prerelease = f'{prerelease_channel}.{prerelease_number}'
        else:
            prerelease = f'{prerelease_channel}.{next_prerelease_number(version, prerelease_channel)}'
        tag = f'v{version}-{prerelease}'
        publish = True
    else:
        if prerelease_number:
            raise ValueError('PRERELEASE_NUMBER requires PRERELEASE_CHANNEL')
        prerelease = ''
        tag = f'v{version}'
        publish = changed or at_tag
    return {
        'version': version,
        'prerelease': prerelease,
        'tag': tag,
        'publish': publish,
        'revision': revision,
        'messages': messages,
    }


# Describe the exact Debug/Release kext/app archives and required executable/plist members.
def package_manifest(version, prerelease=''):
    version_tuple(version)
    prerelease = validate_prerelease(prerelease)
    archive_version = f'{version}-{prerelease}' if prerelease else version
    executables = {
        'ReYogaSMC': ['ReYogaSMC.kext/Contents/MacOS/ReYogaSMC', 'ReYogaSMC.kext/Contents/Info.plist'],
        'ReYogaSMC-App': [
            'ReYogaSMC.app/Contents/MacOS/ReYogaSMC',
            'ReYogaSMC.app/Contents/Library/LoginItems/ReYogaSMCHelper.app/Contents/MacOS/ReYogaSMCHelper',
            'ReYogaSMC.app/Contents/Info.plist',
            'ReYogaSMC.app/Contents/Library/LoginItems/ReYogaSMCHelper.app/Contents/Info.plist',
        ],
    }
    return {
        f'{mode}/{product}-{archive_version}-{mode.upper()}.zip': members
        for mode in ('Debug', 'Release')
        for product, members in executables.items()
    }


# Require exactly the planned ZIPs, bundle members, plist versions and valid ZIP checksums.
# Write SHA256SUMS; optional provenance requires identical Debug/Release source manifests.
def verify_assets(folder, version=None, prerelease='', require_provenance=False, expected_source=None):
    folder = pathlib.Path(folder)
    version = (
        version or os.environ.get('BUILD_VERSION') or project_version((ROOT / PROJECT).read_text(encoding='utf-8'))
    )
    prerelease = validate_prerelease(prerelease)
    manifest = package_manifest(version, prerelease)
    expected = set(manifest)
    actual = {path.relative_to(folder).as_posix() for path in folder.rglob('*.zip')}
    if actual != expected:
        raise ValueError(f'Package mismatch; missing={sorted(expected - actual)}, extra={sorted(actual - expected)}')
    if len({pathlib.Path(name).name for name in manifest}) != len(manifest):
        raise ValueError('Package basenames must be unique')
    lines = []
    for name, required in sorted(manifest.items()):
        path = folder / name
        if path.stat().st_size == 0:
            raise ValueError('Empty package: ' + name)
        with zipfile.ZipFile(path) as archive:
            bundle = required[0].split('/', 1)[0]
            if any(member.split('/', 1)[0] != bundle for member in archive.namelist()):
                raise ValueError('Unexpected packaged content: ' + name)
            for member in required:
                if member not in archive.namelist() or archive.getinfo(member).file_size == 0:
                    raise ValueError('Missing packaged file: ' + member)
            for member in required:
                if member.endswith('/Info.plist'):
                    metadata = plistlib.loads(archive.read(member))
                    if metadata.get('CFBundleShortVersionString') != version:
                        raise ValueError('Packaged version mismatch: ' + member)
                    if member == 'ReYogaSMC.app/Contents/Info.plist':
                        packaged_prerelease = (metadata.get('ReYogaPrereleaseTag') or '').strip()
                        if packaged_prerelease != prerelease:
                            raise ValueError('Packaged prerelease mismatch: ' + member)
            if archive.testzip() is not None:
                raise ValueError('Corrupt ZIP: ' + name)
        lines.append(hashlib.sha256(path.read_bytes()).hexdigest() + '  ' + path.name)
    (folder / 'SHA256SUMS.txt').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    if require_provenance:
        sources = {
            mode: json.loads((folder / mode / 'source-manifest.json').read_text(encoding='utf-8'))
            for mode in ('Debug', 'Release')
        }
        if sources['Debug'] != sources['Release']:
            raise ValueError('Debug and Release were built from different source snapshots')
        if expected_source is not None and sources['Debug'] != expected_source:
            raise ValueError('Packages were built from different checked-out source; rebuild before publishing')
        provenance = {
            'sources': sources,
            'artifacts': {line.split('  ', 1)[1]: line.split('  ', 1)[0] for line in lines},
        }
        (folder / 'BUILD_PROVENANCE.json').write_text(json.dumps(provenance, indent=2) + '\n', encoding='utf-8')


# Dispatch release planning/notes/source/package checks; publication remains a separate workflow step.
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        'command',
        choices=('plan', 'prepare', 'prepare-prerelease', 'verify-assets', 'verify-tag', 'snapshot', 'verify-snapshot'),
    )
    parser.add_argument('--snapshot', default='build/source-manifest.json')
    parser.add_argument('--plan', default='build/release-plan.json')
    parser.add_argument('--assets', default='build/packages')
    parser.add_argument('--version')
    parser.add_argument('--prerelease')
    args = parser.parse_args()
    if args.command in ('snapshot', 'verify-snapshot'):
        path = pathlib.Path(args.snapshot)
        if args.command == 'snapshot':
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(source_snapshot(), indent=2) + '\n', encoding='utf-8')
        else:
            verify_snapshot(path)
        return
    if args.command == 'plan':
        result = plan(
            ref=os.environ.get('GITHUB_REF', ''),
            prerelease_channel=os.environ.get('PRERELEASE_CHANNEL', ''),
            prerelease_number=os.environ.get('PRERELEASE_NUMBER', ''),
        )
        path = ROOT / args.plan
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
        if os.environ.get('GITHUB_OUTPUT'):
            with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
                output.write(
                    f"version={result['version']}\n"
                    f"prerelease={result['prerelease']}\n"
                    f"tag={result['tag']}\n"
                    f"publish={str(result['publish']).lower()}\n"
                )
        print(json.dumps({key: result[key] for key in ('version', 'prerelease', 'tag', 'publish', 'revision')}))
    elif args.command == 'verify-assets':
        prerelease = args.prerelease if args.prerelease is not None else os.environ.get('BUILD_PRERELEASE', '')
        verify_assets(
            ROOT / args.assets,
            args.version,
            prerelease=prerelease,
            require_provenance=True,
            expected_source=source_snapshot(),
        )
    else:
        require_clean_source()
        result = json.loads((ROOT / args.plan).read_text(encoding='utf-8'))
        version = result['version']
        version_tuple(version)
        if args.command == 'prepare-prerelease':
            if git('rev-parse', 'HEAD') != result['revision']:
                raise ValueError('Build revision changed')
            notes = prepare_prerelease(
                (ROOT / CHANGELOG).read_text(encoding='utf-8'),
                version,
                result.get('prerelease', ''),
                result.get('tag', ''),
                result['revision'],
            )
            (ROOT / 'build/release-notes.md').write_text(notes, encoding='utf-8')
        elif args.command == 'prepare':
            if git('rev-parse', 'HEAD') != result['revision']:
                raise ValueError('Build revision changed')
            changelog_path = ROOT / CHANGELOG
            changelog, notes = prepare(changelog_path.read_text(encoding='utf-8'), version, result['messages'])
            path = ROOT / PROJECT
            text = path.read_text(encoding='utf-8')
            text = re.sub(r'CURRENT_PROJECT_VERSION = [0-9.]+;', f'CURRENT_PROJECT_VERSION = {version};', text)
            path.write_text(text, encoding='utf-8')
            changelog_path.write_text(changelog, encoding='utf-8')
            (ROOT / 'build/release-notes.md').write_text(notes, encoding='utf-8')
        else:
            tag = 'v' + version
            paths = git('diff', '--name-only', result['revision'], tag).splitlines()
            if any(path not in METADATA for path in paths):
                raise ValueError('Existing tag contains different source')
            for path in METADATA:
                if git('show', tag + ':' + path) != (ROOT / path).read_text(encoding='utf-8').strip():
                    raise ValueError('Existing tag has different release metadata: ' + path)


if __name__ == '__main__':
    main()
