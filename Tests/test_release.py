# SPDX-License-Identifier: GPL-2.0-only
import hashlib
import json
import importlib.util
import pathlib
import plistlib
import tempfile
import unittest
import zipfile
import subprocess
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('release', ROOT / 'Scripts/release.py')
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseTests(unittest.TestCase):
    def test_source_snapshot_detects_changed_and_untracked_inputs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=root, text=True, stderr=subprocess.DEVNULL).strip()

            git('init')
            (root / '.gitignore').write_text('/build/\n')
            (root / 'driver.cpp').write_text('int initial;')
            git('add', '.')
            git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-m', 'baseline')
            with patch.object(release, 'ROOT', root):
                release.require_clean_source()
                snapshot = release.source_snapshot()
                output = root / 'build/source.json'
                output.parent.mkdir()
                output.write_text(json.dumps(snapshot))
                self.assertEqual(release.verify_snapshot(output), snapshot)
                (root / 'driver.cpp').write_text('int changed;')
                with self.assertRaisesRegex(ValueError, 'Source changed'):
                    release.verify_snapshot(output)
                with self.assertRaisesRegex(ValueError, 'uncommitted'):
                    release.require_clean_source()
                (root / 'driver.cpp').write_text('int initial;')
                (root / 'new.cpp').write_text('int untracked;')
                with self.assertRaisesRegex(ValueError, 'Source changed'):
                    release.verify_snapshot(output)
                with self.assertRaisesRegex(ValueError, 'uncommitted'):
                    release.require_clean_source()

    def test_semantic_bump_precedence(self):
        self.assertEqual(release.bump('2.0.0', ['fix(driver): bound EC reads']), '2.0.1')
        self.assertEqual(release.bump('2.0.0', ['fix: bounds', 'feat(app): keyboard controls']), '2.1.0')
        self.assertEqual(release.bump('2.0.0', ['feat: controls', 'refactor(driver)!: change protocol']), '3.0.0')
        self.assertEqual(release.bump('2.0.0', ['fix: protocol\n\nBREAKING CHANGE: new selectors']), '3.0.0')

    def test_shipped_changes_only(self):
        for path in [
            'ReYogaSMC/WMI.cpp',
            'ReYogaSMCApp/Views/Controls/HardwareControlsView.swift',
            'ReYogaSMCFanHelper/main.m',
            'ReYogaSMCUpdateInstaller/main.swift',
            'Scripts/dependencies.json',
            'en.lproj/InfoPlist.strings',
            'vi.lproj/InfoPlist.strings',
            'zh-Hans.lproj/InfoPlist.strings',
            'zh-Hans.lproj/Localizable.strings',
            'it.lproj/InfoPlist.strings',
            'it.lproj/Localizable.strings',
        ]:
            self.assertTrue(release.shipped(path), path)
        for path in [
            'README.md',
            'Tests/test_release.py',
            '.github/workflows/main.yml',
            'HardwareProfiles/README.md',
            'Scripts/release.py',
            'Scripts/check_format.py',
            'Scripts/test-support.sh',
        ]:
            self.assertFalse(release.shipped(path), path)

    def test_changelog_body_is_release_body(self):
        source = '# Releases\n\n## Unreleased\n\n- Add controls.\n\n## 1.5.3\n\n- Upstream release.\n'
        changed, notes = release.prepare(source, '2.0.0')
        self.assertEqual(notes, '- Add controls.\n')
        self.assertEqual(release.section(changed, '2.0.0'), notes.strip())
        self.assertEqual(release.prepare(changed, '2.0.0'), (changed, notes))

    def test_empty_notes_are_rejected(self):
        with self.assertRaisesRegex(ValueError, 'separate stable release notes for 2.1.0'):
            release.prepare('# Releases\n', '2.1.0')

    def test_project_versions_must_agree(self):
        with self.assertRaises(ValueError):
            release.project_version('CURRENT_PROJECT_VERSION = 2.1.0; CURRENT_PROJECT_VERSION = 2.2.0;')

    def test_asset_manifest_requires_all_packages(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            with self.assertRaises(ValueError):
                release.verify_assets(root, '2.0.0')
            manifest = release.package_manifest('2.0.0')
            expected = {
                f'{mode}/{product}-2.0.0-{mode.upper()}.zip'
                for mode in ('Debug', 'Release')
                for product in ('ReYogaSMC', 'ReYogaSMC-App')
            }
            self.assertEqual(set(manifest), expected)
            for name, required in manifest.items():
                archive_path = root / name
                archive_path.parent.mkdir(exist_ok=True)
                with zipfile.ZipFile(archive_path, 'w') as archive:
                    for member in required:
                        archive.writestr(
                            member,
                            (
                                plistlib.dumps({'CFBundleShortVersionString': '2.0.0'})
                                if member.endswith('/Info.plist')
                                else b'content'
                            ),
                        )
            release.verify_assets(root, '2.0.0')

            provenance = {'revision': 'fixture-sha', 'files': {'driver.cpp': 'fixture-hash'}}
            for mode in ('Debug', 'Release'):
                (root / mode / 'source-manifest.json').write_text(json.dumps(provenance))
            release.verify_assets(root, '2.0.0', require_provenance=True)
            emitted = json.loads((root / 'BUILD_PROVENANCE.json').read_text())
            self.assertEqual(len(emitted['artifacts']), 4)
            self.assertEqual(emitted['sources']['Debug'], provenance)
            (root / 'Release/source-manifest.json').write_text(
                json.dumps({**provenance, 'revision': 'different-revision'})
            )
            with self.assertRaisesRegex(ValueError, 'different source snapshots'):
                release.verify_assets(root, '2.0.0', require_provenance=True)
            (root / 'Release/source-manifest.json').write_text(json.dumps(provenance))
            release.verify_assets(root, '2.0.0', require_provenance=True, expected_source=provenance)
            for changed in ({'revision': 'current-revision'}, {'files': {'driver.cpp': 'current-hash'}}):
                with self.subTest(changed=changed), self.assertRaisesRegex(ValueError, 'checked-out source'):
                    release.verify_assets(
                        root, '2.0.0', require_provenance=True, expected_source={**provenance, **changed}
                    )
            (root / 'Release/source-manifest.json').write_text(
                json.dumps({**provenance, 'files': {'driver.cpp': 'different'}})
            )
            with self.assertRaisesRegex(ValueError, 'different source snapshots'):
                release.verify_assets(root, '2.0.0', require_provenance=True)
            checksum_lines = (root / 'SHA256SUMS.txt').read_text(encoding='utf-8').splitlines()
            self.assertEqual(len(checksum_lines), 4)
            for line in checksum_lines:
                _, name = line.split('  ')
                self.assertNotIn('/', name)
                self.assertNotIn('\\', name)
            with zipfile.ZipFile(root / next(iter(manifest)), 'a') as archive:
                archive.writestr('README.txt', 'extra')
            with self.assertRaisesRegex(ValueError, 'Unexpected packaged content'):
                release.verify_assets(root, '2.0.0')
            (root / 'ReYogaSMC-tool-Release.zip').write_bytes(b'extra')
            with self.assertRaises(ValueError):
                release.verify_assets(root, '2.0.0')

    def test_verify_assets_flat_checksum_download_layout(self):
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as flat_dir:
            root = pathlib.Path(directory)
            flat = pathlib.Path(flat_dir)
            manifest = release.package_manifest('2.0.0')
            expected_basenames = {pathlib.Path(name).name for name in manifest}
            self.assertEqual(len(expected_basenames), 4)

            for name, required in manifest.items():
                archive_path = root / name
                archive_path.parent.mkdir(parents=True, exist_ok=True)
                with zipfile.ZipFile(archive_path, 'w') as archive:
                    for member in required:
                        if member.endswith('/Info.plist'):
                            archive.writestr(member, plistlib.dumps({'CFBundleShortVersionString': '2.0.0'}))
                        else:
                            archive.writestr(member, f'payload-for-{archive_path.name}-{member}'.encode('utf-8'))

            release.verify_assets(root, '2.0.0')

            sums_content = (root / 'SHA256SUMS.txt').read_text(encoding='utf-8')
            (flat / 'SHA256SUMS.txt').write_text(sums_content, encoding='utf-8')
            for zip_path in root.rglob('*.zip'):
                (flat / zip_path.name).write_bytes(zip_path.read_bytes())

            lines = [line.strip() for line in sums_content.splitlines() if line.strip()]
            self.assertEqual(len(lines), 4)

            listed_names = []
            for line in lines:
                parts = line.split('  ', 1)
                self.assertEqual(len(parts), 2, f'Malformed SHA256SUMS line: {line}')
                expected_hash, filename = parts
                self.assertNotIn('/', filename)
                self.assertNotIn('\\', filename)
                self.assertEqual(filename, pathlib.Path(filename).name)

                target = flat / filename
                self.assertTrue(target.is_file(), f'Missing file in flat download layout: {filename}')
                actual_hash = hashlib.sha256(target.read_bytes()).hexdigest()
                self.assertEqual(actual_hash, expected_hash, f'Hash mismatch for {filename}')
                listed_names.append(filename)

            self.assertEqual(len(listed_names), len(set(listed_names)))
            self.assertEqual(set(listed_names), expected_basenames)

    def test_verify_assets_rejects_duplicate_basenames(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            collision_manifest = {
                'Debug/ReYogaSMC-2.0.0.zip': [
                    'ReYogaSMC.kext/Contents/MacOS/ReYogaSMC',
                    'ReYogaSMC.kext/Contents/Info.plist',
                ],
                'Release/ReYogaSMC-2.0.0.zip': [
                    'ReYogaSMC.kext/Contents/MacOS/ReYogaSMC',
                    'ReYogaSMC.kext/Contents/Info.plist',
                ],
            }
            for name, required in collision_manifest.items():
                archive_path = root / name
                archive_path.parent.mkdir(parents=True, exist_ok=True)
                with zipfile.ZipFile(archive_path, 'w') as archive:
                    for member in required:
                        archive.writestr(
                            member,
                            (
                                plistlib.dumps({'CFBundleShortVersionString': '2.0.0'})
                                if member.endswith('/Info.plist')
                                else b'content'
                            ),
                        )
            with patch.object(release, 'package_manifest', return_value=collision_manifest):
                with self.assertRaisesRegex(ValueError, 'Package basenames must be unique'):
                    release.verify_assets(root, '2.0.0')

    def test_mixed_package_versions_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            for name, required in release.package_manifest('2.0.0').items():
                path = root / name
                path.parent.mkdir(exist_ok=True)
                with zipfile.ZipFile(path, 'w') as archive:
                    for member in required:
                        archive.writestr(
                            member,
                            (
                                plistlib.dumps({'CFBundleShortVersionString': '1.5.3'})
                                if member.endswith('/Info.plist')
                                else b'content'
                            ),
                        )
            with self.assertRaisesRegex(ValueError, 'Packaged version mismatch'):
                release.verify_assets(root, '2.0.0')

    def test_plan_ignores_docs_and_bumps_source_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=root, text=True, stderr=subprocess.DEVNULL)

            git('init')
            git('config', 'user.name', 'Test')
            git('config', 'user.email', 'test@example.invalid')
            (root / release.PROJECT).parent.mkdir(parents=True)
            (root / release.PROJECT).write_text('CURRENT_PROJECT_VERSION = 1.5.3;', encoding='utf-8')
            source = root / 'ReYogaSMC/driver.cpp'
            source.parent.mkdir()
            source.write_text('int value = 1;', encoding='utf-8')
            git('add', release.PROJECT.as_posix(), 'ReYogaSMC/driver.cpp')
            git('commit', '-m', 'fix(driver): initial state')
            git('tag', 'v1.5.3')
            (root / release.PROJECT).write_text('CURRENT_PROJECT_VERSION = 2.0.0;', encoding='utf-8')
            source.write_text('int value = 2;', encoding='utf-8')
            git('add', release.PROJECT.as_posix(), 'ReYogaSMC/driver.cpp')
            git('commit', '-m', 'feat(driver): start ReYogaSMC')
            with patch.object(release, 'ROOT', root):
                self.assertEqual(release.plan()['version'], '2.0.0')
                git('tag', 'v2.0.0')
                self.assertTrue(release.plan()['publish'])
                (root / 'README.md').write_text('Documentation', encoding='utf-8')
                git('add', 'README.md')
                git('commit', '-m', 'docs: installation')
                self.assertFalse(release.plan()['publish'])
                source.write_text('int value = 3;', encoding='utf-8')
                git('add', 'ReYogaSMC/driver.cpp')
                git('commit', '-m', 'feat(driver): add control')
                self.assertEqual(release.plan()['version'], '2.1.0')
                (root / release.PROJECT).write_text('CURRENT_PROJECT_VERSION = 2.0.1;', encoding='utf-8')
                with patch.object(
                    release.os,
                    'environ',
                    dict(release.os.environ, GITHUB_REF='refs/tags/v9.9.9-beta.1', PRERELEASE_CHANNEL='beta'),
                ):
                    self.assertEqual(
                        release.plan()['version'],
                        '2.0.1',
                        'An explicit patch version must override automatic feature bumps',
                    )

    def test_prerelease_validation_planning_and_notes(self):
        for valid in ('', 'alpha.1', 'beta.1', 'beta.12', 'rc.1'):
            self.assertEqual(release.validate_prerelease(valid), valid)
        for invalid in ('beta', 'beta.0', 'beta.-1', 'dev.1', '2.2.2-beta.1', 'alpha.01'):
            with self.assertRaises(ValueError, msg=invalid):
                release.validate_prerelease(invalid)
        self.assertEqual(release.parse_prerelease_ref('refs/tags/v2.2.2-beta.1'), ('2.2.2', 'beta.1'))
        self.assertIsNone(release.parse_prerelease_ref('refs/tags/v2.2.2'))
        self.assertIsNone(release.parse_prerelease_ref('refs/heads/develop'))

        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=root, text=True, stderr=subprocess.DEVNULL).strip()

            git('init')
            git('config', 'user.name', 'Test')
            git('config', 'user.email', 'test@example.invalid')
            (root / release.PROJECT).parent.mkdir(parents=True)
            (root / release.PROJECT).write_text('CURRENT_PROJECT_VERSION = 2.2.1;', encoding='utf-8')
            source = root / 'ReYogaSMC/driver.cpp'
            source.parent.mkdir()
            source.write_text('int value = 1;', encoding='utf-8')
            git('add', release.PROJECT.as_posix(), 'ReYogaSMC/driver.cpp')
            git('commit', '-m', 'fix(driver): release 2.2.1')
            git('tag', 'v2.2.1')
            (root / release.PROJECT).write_text('CURRENT_PROJECT_VERSION = 2.2.2;', encoding='utf-8')
            source.write_text('int value = 2;', encoding='utf-8')
            git('add', release.PROJECT.as_posix(), 'ReYogaSMC/driver.cpp')
            git('commit', '-m', 'feat(app): add monitoring')

            with patch.object(release, 'ROOT', root):
                first = release.plan(ref='refs/heads/develop', prerelease_channel='beta', prerelease_number='')
                self.assertEqual(first['version'], '2.2.2')
                self.assertEqual(first['prerelease'], 'beta.1')
                self.assertEqual(first['tag'], 'v2.2.2-beta.1')
                self.assertTrue(first['publish'])

                git('tag', 'v2.2.2-beta.1')
                second = release.plan(ref='refs/heads/develop', prerelease_channel='beta', prerelease_number='')
                self.assertEqual(second['prerelease'], 'beta.2')
                self.assertEqual(second['tag'], 'v2.2.2-beta.2')

                rc = release.plan(ref='refs/heads/develop', prerelease_channel='rc', prerelease_number='')
                self.assertEqual(rc['prerelease'], 'rc.1')
                self.assertEqual(rc['tag'], 'v2.2.2-rc.1')

                from_tag = release.plan(ref='refs/tags/v2.2.2-beta.1', prerelease_channel='', prerelease_number='')
                self.assertEqual(from_tag['version'], '2.2.2')
                self.assertEqual(from_tag['prerelease'], 'beta.1')
                self.assertEqual(from_tag['tag'], 'v2.2.2-beta.1')
                self.assertTrue(from_tag['publish'])

                source.write_text('int value = 3;', encoding='utf-8')
                git('add', 'ReYogaSMC/driver.cpp')
                git('commit', '-m', 'fix(app): polish monitoring')
                with self.assertRaisesRegex(ValueError, 'already points to a different commit'):
                    release.plan(ref='refs/heads/develop', prerelease_channel='beta', prerelease_number='1')
                with self.assertRaisesRegex(ValueError, 'exceed latest stable release'):
                    release.plan(ref='refs/tags/v2.2.1-beta.1', prerelease_channel='', prerelease_number='')
                with self.assertRaisesRegex(ValueError, 'does not match planned version'):
                    release.plan(ref='refs/tags/v9.9.9-beta.1', prerelease_channel='', prerelease_number='')
                with self.assertRaisesRegex(ValueError, 'PRERELEASE_NUMBER requires PRERELEASE_CHANNEL'):
                    release.plan(ref='refs/heads/develop', prerelease_channel='', prerelease_number='2')

        changelog = '# Releases\n\n## 2.2.2-beta.1\n\n### Added\n\n- Live monitoring.\n'
        notes = release.prepare_prerelease(changelog, '2.2.2', 'beta.1', 'v2.2.2-beta.1', 'abcdef1234567890')
        self.assertIn('> [!WARNING]', notes)
        self.assertIn('`v2.2.2-beta.1`', notes)
        self.assertIn('`abcdef1`', notes)
        self.assertIn('- Live monitoring.', notes)

    def test_release_notes_are_isolated_per_version(self):
        changelog = (
            '# Releases\n\n## 2.2.2\n\n- Final stable summary.\n\n'
            '## 2.2.2-beta.2\n\n- Second beta only.\n\n'
            '## 2.2.2-beta.1\n\n- First beta only.\n'
        )
        beta = release.prepare_prerelease(changelog, '2.2.2', 'beta.2', 'v2.2.2-beta.2', 'abc1234')
        self.assertIn('Second beta only.', beta)
        self.assertNotIn('First beta only.', beta)
        self.assertNotIn('Final stable summary.', beta)
        _, stable = release.prepare(changelog, '2.2.2')
        self.assertEqual(stable, '- Final stable summary.\n')
        self.assertNotIn('beta', stable)
        with self.assertRaisesRegex(ValueError, 'tag does not match'):
            release.prepare_prerelease(changelog, '2.2.2', 'beta.2', 'v2.2.2-beta.1', 'abc1234')
        with self.assertRaisesRegex(ValueError, 'missing for 2.2.2-beta.3'):
            release.prepare_prerelease(changelog, '2.2.2', 'beta.3', 'v2.2.2-beta.3', 'abc1234')
        with self.assertRaisesRegex(ValueError, 'separate stable release notes'):
            release.prepare('# Releases\n\n## 2.2.2-beta.2\n\n- Beta change.\n', '2.2.2')
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            project = root / release.PROJECT
            project.parent.mkdir(parents=True)
            original_project = 'CURRENT_PROJECT_VERSION = 2.2.1;\n'
            project.write_text(original_project)
            (root / release.CHANGELOG).write_text('# Releases\n\n## 2.2.2-beta.2\n\n- Beta change.\n')
            (root / 'build').mkdir()
            (root / 'build/release-plan.json').write_text(
                json.dumps({'version': '2.2.2', 'revision': 'fixture-revision', 'messages': ['fix: unrelated']})
            )
            with patch.object(release, 'ROOT', root), patch.object(release, 'require_clean_source'), patch.object(
                release, 'git', return_value='fixture-revision'
            ), patch('sys.argv', ['release.py', 'prepare']):
                with self.assertRaisesRegex(ValueError, 'separate stable release notes'):
                    release.main()
            self.assertEqual(project.read_text(), original_project)
            self.assertFalse((root / 'build/release-notes.md').exists())

    def test_prerelease_asset_verification(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            manifest = release.package_manifest('2.2.2', 'beta.1')
            expected = {
                f'{mode}/{product}-2.2.2-beta.1-{mode.upper()}.zip'
                for mode in ('Debug', 'Release')
                for product in ('ReYogaSMC', 'ReYogaSMC-App')
            }
            self.assertEqual(set(manifest), expected)
            for name, required in manifest.items():
                archive_path = root / name
                archive_path.parent.mkdir(parents=True, exist_ok=True)
                with zipfile.ZipFile(archive_path, 'w') as archive:
                    for member in required:
                        if member == 'ReYogaSMC.app/Contents/Info.plist':
                            archive.writestr(
                                member,
                                plistlib.dumps(
                                    {
                                        'CFBundleShortVersionString': '2.2.2',
                                        'ReYogaPrereleaseTag': 'beta.1',
                                    }
                                ),
                            )
                        elif member.endswith('/Info.plist'):
                            archive.writestr(member, plistlib.dumps({'CFBundleShortVersionString': '2.2.2'}))
                        else:
                            archive.writestr(member, b'content')
            release.verify_assets(root, '2.2.2', prerelease='beta.1')

            app_zip = root / 'Release/ReYogaSMC-App-2.2.2-beta.1-RELEASE.zip'
            with zipfile.ZipFile(app_zip, 'w') as archive:
                for member in manifest['Release/ReYogaSMC-App-2.2.2-beta.1-RELEASE.zip']:
                    if member.endswith('/Info.plist'):
                        archive.writestr(member, plistlib.dumps({'CFBundleShortVersionString': '2.2.2'}))
                    else:
                        archive.writestr(member, b'content')
            with self.assertRaisesRegex(ValueError, 'Packaged prerelease mismatch'):
                release.verify_assets(root, '2.2.2', prerelease='beta.1')

        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            manifest = release.package_manifest('2.2.2')
            for name, required in manifest.items():
                archive_path = root / name
                archive_path.parent.mkdir(parents=True, exist_ok=True)
                with zipfile.ZipFile(archive_path, 'w') as archive:
                    for member in required:
                        if member == 'ReYogaSMC.app/Contents/Info.plist':
                            archive.writestr(
                                member,
                                plistlib.dumps(
                                    {
                                        'CFBundleShortVersionString': '2.2.2',
                                        'ReYogaPrereleaseTag': 'beta.1',
                                    }
                                ),
                            )
                        elif member.endswith('/Info.plist'):
                            archive.writestr(member, plistlib.dumps({'CFBundleShortVersionString': '2.2.2'}))
                        else:
                            archive.writestr(member, b'content')
            with self.assertRaisesRegex(ValueError, 'Packaged prerelease mismatch'):
                release.verify_assets(root, '2.2.2')
