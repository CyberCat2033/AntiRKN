"""Release CI helpers (tool/ci): versions, defines, changelog, packaging, asset checks.

No network, Android SDK or Flutter build: bundles and APK metadata are fixtures.
"""
import base64
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import tarfile
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location('ci_' + name, ROOT / 'tool/ci' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


release_version = load('release_version')
google_defines = load('google_defines')
changelog_check = load('changelog_check')
package = load('package')
release_assets = load('release_assets')
android_release = load('android_release')
fetch_tool = load('fetch_tool')


def quiet(function, *args):
    with contextlib.redirect_stdout(io.StringIO()) as output, contextlib.redirect_stderr(io.StringIO()):
        code = function(*args)
    return code, output.getvalue()


class VersionTest(unittest.TestCase):
    def test_build_number(self):
        self.assertEqual(release_version.parse('v1.2.3'), ('1.2.3', 10203))
        self.assertEqual(release_version.parse('v0.10.0'), ('0.10.0', 1000))

    def test_rejects_non_stable_or_ambiguous_tags(self):
        for tag in ('1.2.3', 'v1.2', 'v1.2.3-beta', 'v1.100.0', 'v1.2.100', 'v01.2.3', 'v0.0.0', 'v1.2.3 '):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                release_version.parse(tag)

    def test_previous_tag_must_be_older(self):
        self.assertEqual(quiet(release_version.main, ['--tag', 'v1.2.4', '--previous-tag', 'v1.2.3'])[0], 0)
        self.assertEqual(quiet(release_version.main, ['--tag', 'v1.2.3', '--previous-tag', 'v1.2.3'])[0], 1)

    def test_pubspec(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'pubspec.yaml'
            path.write_text('name: x\nversion: 0.4.1+7\n')
            self.assertEqual(release_version.from_pubspec(path), ('0.4.1', 7))


class DefinesTest(unittest.TestCase):
    def test_project_required_for_release(self):
        with self.assertRaises(ValueError):
            google_defines.defines({}, allow_placeholder=False)
        self.assertEqual(google_defines.defines({}, True)['TUNHUB_GOOGLE_PROJECT_ID'], google_defines.PLACEHOLDER)

    def test_only_public_keys(self):
        values = google_defines.defines({'TUNHUB_GOOGLE_PROJECT_ID': 'tunhub-prod', 'TUNHUB_GOOGLE_PICKER_APP_ID': '123',
                                         'TUNHUB_GOOGLE_CLIENT_SECRET': 'x'}, False)
        self.assertEqual(sorted(values), ['TUNHUB_GOOGLE_PICKER_APP_ID', 'TUNHUB_GOOGLE_PROJECT_ID'])
        with self.assertRaises(ValueError):
            google_defines.defines({'TUNHUB_GOOGLE_PROJECT_ID': 'Bad_ID'}, False)

    def test_desktop_client(self):
        client = {'TUNHUB_GOOGLE_PROJECT_ID': 'tunhub-prod',
                  'TUNHUB_GOOGLE_DESKTOP_CLIENT_ID': '123-abc.apps.googleusercontent.com',
                  'TUNHUB_GOOGLE_DESKTOP_CLIENT_SECRET': 'GOCSPX-fixture'}
        # Android and other non-desktop builds never receive the desktop client.
        self.assertNotIn('TUNHUB_GOOGLE_DESKTOP_CLIENT_SECRET', google_defines.defines(client, False))
        values = google_defines.defines(client, False, desktop=True)
        self.assertEqual(values['TUNHUB_GOOGLE_DESKTOP_CLIENT_SECRET'], 'GOCSPX-fixture')
        self.assertEqual(values['TUNHUB_GOOGLE_DESKTOP_CLIENT_ID'], '123-abc.apps.googleusercontent.com')
        # Release desktop builds require it; fork check builds may go without.
        with self.assertRaises(ValueError):
            google_defines.defines({'TUNHUB_GOOGLE_PROJECT_ID': 'tunhub-prod'}, False, desktop=True)
        self.assertNotIn('TUNHUB_GOOGLE_DESKTOP_CLIENT_ID', google_defines.defines({}, True, desktop=True))
        for broken in ({'TUNHUB_GOOGLE_DESKTOP_CLIENT_SECRET': ''},
                       {'TUNHUB_GOOGLE_DESKTOP_CLIENT_ID': 'evil.example.com'},
                       {'TUNHUB_GOOGLE_PROJECT_ID': ''}):
            with self.assertRaises(ValueError) as caught:
                google_defines.defines(dict(client, **broken), True, desktop=True)
            self.assertNotIn('GOCSPX-fixture', str(caught.exception))

    def test_desktop_client_file(self):
        installed = {'project_id': 'tunhub-prod', 'client_id': '123-abc.apps.googleusercontent.com',
                     'client_secret': 'GOCSPX-fixture'}
        with tempfile.TemporaryDirectory() as temporary:
            client, out = Path(temporary) / 'client.json', Path(temporary) / 'defines.json'
            client.write_text(json.dumps({'installed': installed}))
            code, _ = quiet(google_defines.main, ['--desktop-client', str(client), '--out', str(out)])
            self.assertEqual(code, 0)
            values = json.loads(out.read_text())
            self.assertEqual(values['TUNHUB_GOOGLE_DESKTOP_CLIENT_SECRET'], 'GOCSPX-fixture')
            self.assertEqual(values['TUNHUB_GOOGLE_PROJECT_ID'], 'tunhub-prod')
            self.assertEqual(out.stat().st_mode & 0o777, 0o600)
            with self.assertRaises(ValueError):
                google_defines.desktop_client_environ(client, {'TUNHUB_GOOGLE_PROJECT_ID': 'other-project'})
            client.write_text('{}')
            code, output = quiet(google_defines.main, ['--desktop-client', str(client), '--out', str(out)])
            self.assertEqual(code, 1)
            self.assertNotIn('GOCSPX', output)


class ChangelogTest(unittest.TestCase):
    TEXT = '# Changelog\n\n## [Unreleased]\n\n## [1.2.0] - 2026-11-27\n\n### Added\n- Updates.\n\n## [1.1.0] - 2026-10-01\n- Old.\n'

    def write(self, directory, english=TEXT, russian=TEXT):
        (directory / 'CHANGELOG.md').write_text(english, encoding='utf-8')
        (directory / 'CHANGELOG.ru.md').write_text(russian, encoding='utf-8')

    def test_sections(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            self.write(directory)
            self.assertEqual(changelog_check.check(directory, '1.2.0', False), [])
            self.assertEqual(changelog_check.check(directory, 'Unreleased', True), [])
            self.assertTrue(changelog_check.check(directory, '1.3.0', False))
            self.assertTrue(changelog_check.check(directory, 'Unreleased', False))
            self.write(directory, russian='## [Unreleased]\n')
            self.assertEqual(len(changelog_check.check(directory, '1.2.0', False)), 1)
            code, output = quiet(changelog_check.main, ['--version', '1.2.0', '--dir', temporary])
            self.assertEqual(code, 1)
            self.assertIn('::error::CHANGELOG.ru.md', output)
            self.assertEqual(quiet(changelog_check.main, ['--version', '9.9.9', '--soft', '--dir', temporary])[0], 0)


def fake_bundle(directory, executable):
    (directory / 'lib').mkdir(parents=True)
    (directory / 'data/flutter_assets').mkdir(parents=True)
    (directory / executable).write_bytes(b'\x7fELF fake')
    os.chmod(str(directory / executable), 0o755)
    (directory / 'lib/tunhub-mihomo').write_bytes(b'core')
    os.chmod(str(directory / 'lib/tunhub-mihomo'), 0o755)
    (directory / 'data/flutter_assets/AssetManifest.bin').write_bytes(b'assets')
    return directory


class PackageTest(unittest.TestCase):
    def test_tarball_layout_marker_and_reproducibility(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = fake_bundle(Path(temporary) / 'bundle', 'tunhub')
            first = package.tarball(bundle, '1.2.0', Path(temporary) / 'a', 1700000000)
            second = package.tarball(bundle, '1.2.0', Path(temporary) / 'b', 1700000000)
            self.assertEqual(first.name, 'TunHub-v1.2.0-linux-x64.tar.gz')
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with tarfile.open(str(first)) as archive:
                top = 'TunHub-v1.2.0-linux-x64'
                self.assertEqual(archive.extractfile(top + '/install-kind').read(), b'linux-tarball\n')
                self.assertEqual(archive.getmember(top + '/tunhub').mode, 0o755)
                self.assertEqual(archive.getmember(top + '/lib/tunhub-mihomo').mode, 0o755)
                for name in ('LICENSE', 'DISCLAIMER.md'):
                    self.assertEqual(archive.extractfile(top + '/' + name).read(), (package.ROOT / name).read_bytes())
                self.assertTrue(all(name == top or name.startswith(top + '/') for name in archive.getnames()))
                # Per-user install for any distribution: script, menu entry, icon.
                self.assertEqual(archive.getmember(top + '/install.sh').mode, 0o755)
                self.assertIn(b'Exec=tunhub', archive.extractfile(top + '/org.tunhub.manager.desktop').read())
                self.assertTrue(archive.getmember(top + '/org.tunhub.manager.png').size > 0)

    def test_portable_zip(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = fake_bundle(Path(temporary) / 'bundle', 'tunhub.exe')
            target = package.portable(bundle, '1.2.0', Path(temporary) / 'out', 1700000000)
            self.assertEqual(target.name, 'TunHub-v1.2.0-windows-x64-portable.zip')
            with zipfile.ZipFile(str(target)) as archive:
                top = 'TunHub-v1.2.0-windows-x64-portable/'
                self.assertEqual(archive.read(top + 'install-kind'), b'windows-portable\n')
                self.assertIn(top + 'tunhub.exe', archive.namelist())
                self.assertIn(top + 'LICENSE', archive.namelist())
                self.assertIn(top + 'DISCLAIMER.md', archive.namelist())

    def test_deb_layout_control_and_reproducibility(self):
        def members(path):
            data, result, offset = path.read_bytes(), {}, 8
            self.assertEqual(data[:8], b'!<arch>\n')
            while offset < len(data):
                header = data[offset:offset + 60]
                self.assertEqual(header[58:60], b'`\n')
                name, size = header[:16].decode().strip(), int(header[48:58])
                result[name] = data[offset + 60:offset + 60 + size]
                offset += 60 + size + size % 2
            return result

        with tempfile.TemporaryDirectory() as temporary:
            bundle = fake_bundle(Path(temporary) / 'bundle', 'tunhub')
            first = package.deb(bundle, '1.2.0', Path(temporary) / 'a', 1700000000)
            second = package.deb(bundle, '1.2.0', Path(temporary) / 'b', 1700000000)
            self.assertEqual(first.name, 'TunHub-v1.2.0-linux-x64.deb')
            self.assertEqual(first.read_bytes(), second.read_bytes())
            parts = members(first)
            self.assertEqual(list(parts), ['debian-binary', 'control.tar.gz', 'data.tar.gz'])
            self.assertEqual(parts['debian-binary'], b'2.0\n')
            with tarfile.open(fileobj=io.BytesIO(parts['control.tar.gz'])) as archive:
                control = archive.extractfile('./control').read().decode()
                md5sums = archive.extractfile('./md5sums').read().decode()
            self.assertIn('Package: tunhub\n', control)
            self.assertIn('Version: 1.2.0\n', control)
            self.assertIn('Architecture: amd64\n', control)
            self.assertIn('Depends: libgtk-3-0t64 | libgtk-3-0, libsecret-1-0\n', control)
            with tarfile.open(fileobj=io.BytesIO(parts['data.tar.gz'])) as archive:
                names = archive.getnames()
                self.assertEqual(archive.getmember('./opt/tunhub/tunhub').mode, 0o755)
                self.assertEqual(archive.getmember('./opt/tunhub/lib/tunhub-mihomo').mode, 0o755)
                link = archive.getmember('./usr/bin/tunhub')
                self.assertTrue(link.issym())
                self.assertEqual(link.linkname, '/opt/tunhub/tunhub')
                self.assertTrue(all(m.uid == 0 and m.gid == 0 for m in archive.getmembers()))
            # Root-owned install: no marker, so the app only reports new versions.
            self.assertNotIn('./opt/tunhub/install-kind', names)
            for name in ('LICENSE', 'DISCLAIMER.md', 'data/flutter_assets/AssetManifest.bin'):
                self.assertIn('./opt/tunhub/' + name, names)
            self.assertIn('./usr/share/applications/org.tunhub.manager.desktop', names)
            self.assertIn('./usr/share/icons/hicolor/256x256/apps/org.tunhub.manager.png', names)
            self.assertIn('opt/tunhub/tunhub\n', md5sums)
            self.assertTrue(names.index('./opt/tunhub') < names.index('./opt/tunhub/tunhub'))

    def test_appdir(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = fake_bundle(Path(temporary) / 'bundle', 'tunhub')
            appdir = package.appdir(bundle, Path(temporary) / 'AppDir')
            self.assertEqual((appdir / 'install-kind').read_text(), 'linux-appimage\n')
            self.assertTrue(os.access(str(appdir / 'AppRun'), os.X_OK))
            desktop = (appdir / 'org.tunhub.manager.desktop').read_text()
            self.assertIn('Exec=tunhub', desktop)
            self.assertIn('Icon=org.tunhub.manager', desktop)
            self.assertTrue((appdir / 'org.tunhub.manager.png').is_file())
            self.assertTrue((appdir / 'LICENSE').is_file())
            self.assertTrue((appdir / 'DISCLAIMER.md').is_file())

    def test_rejects_existing_marker_and_symlinks(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = fake_bundle(Path(temporary) / 'bundle', 'tunhub')
            (bundle / 'install-kind').write_text('linux-tarball\n')
            with self.assertRaises(ValueError):
                package.tarball(bundle, '1.2.0', Path(temporary) / 'out', 0)
            (bundle / 'install-kind').unlink()
            os.symlink('/etc/passwd', str(bundle / 'lib/link'))
            with self.assertRaises(ValueError):
                package.tarball(bundle, '1.2.0', Path(temporary) / 'out', 0)

    def test_installer_marker_and_script(self):
        self.assertEqual((ROOT / 'packaging/windows/install-kind').read_text(), 'windows-installer\n')
        script = (ROOT / 'packaging/windows/tunhub.iss').read_text(encoding='utf-8')
        for line in ('PrivilegesRequired=lowest', 'AppId={{0FC969B4-C8FE-46B2-874F-1BDB9EBC56FA}',
                     'CloseApplications=yes', 'AppMutex=', 'OutputBaseFilename=TunHub-v{#AppVersion}-windows-x64-setup'):
            self.assertIn(line, script)
        self.assertNotIn('[UninstallDelete]\n', script)
        self.assertNotIn('{userappdata}', script)
        # Over-installs neither grow the uninstall log nor keep dropped files,
        # and never touch anything outside {app}.
        self.assertIn('UninstallLogMode=overwrite', script)
        deletes = script.split('[InstallDelete]\n', 1)[1].split('\n\n', 1)[0]
        names = [line.split('Name: ', 1)[1] for line in deletes.splitlines() if line.startswith('Type: ')]
        self.assertEqual(names, ['"{app}\\data"', '"{app}\\*.dll"'])


def sha(data):
    return hashlib.sha256(data).hexdigest()


class AssetsTest(unittest.TestCase):
    TAG, COMMIT, BUILD = 'v1.2.0', 'a' * 40, 10200
    CERT = 'b' * 64

    def test_download_table_links_every_asset(self):
        version = self.TAG[1:]
        table = release_assets.downloads(version, 'owner/repo')
        base = 'https://github.com/owner/repo/releases/download/%s/' % self.TAG
        for name in release_assets.expected(version):
            self.assertEqual(table.count('](%s%s)' % (base, name)), 1, name)
        self.assertIn('%sSHA256SUMS' % base, table)
        self.assertIn('img.shields.io/badge/APK-ARMv8-', table)
        self.assertIn('img.shields.io/badge/tar.gz-x64-', table)
        code, output = quiet(release_assets.main, ['downloads', '--version', version])
        self.assertEqual(code, 0)
        self.assertIn('CyberCat2033/TunHub/releases/download/%s/' % self.TAG, output)

    def fixture(self, directory):
        version = self.TAG[1:]
        names = release_assets.expected(version)
        meta = {'version': version, 'build': self.BUILD, 'certSha256': self.CERT, 'apks': {}}
        artifacts = []
        for name, (kind, arch) in sorted(names.items()):
            data = name.encode()
            (directory / name).write_bytes(data)
            item = {'kind': kind, 'arch': arch, 'fileName': name, 'size': len(data), 'sha256': sha(data),
                    'url': 'https://github.com/CyberCat2033/TunHub/releases/download/%s/%s' % (self.TAG, name)}
            if kind == 'android-apk':
                code = android_release.expected_code(arch, self.BUILD)
                meta['apks'][name] = {'arch': arch, 'versionCode': code}
                item.update(versionCode=code, certSha256=self.CERT)
            if kind not in release_assets.RELEASE_ONLY:
                artifacts.append(item)
        payload = {'schemaVersion': 1, 'appId': 'org.tunhub.manager', 'channel': 'stable', 'version': version,
                   'build': self.BUILD, 'tag': self.TAG, 'commit': self.COMMIT, 'minSupportedBuild': 1,
                   'releasedAt': '2026-11-27T00:00:00Z', 'notesUrl': 'https://github.com/x', 'artifacts': artifacts}
        return payload, meta

    def run_check(self, directory, payload, meta, manifest=None):
        work = directory.parent
        (work / 'payload.json').write_text(json.dumps(payload))
        (work / 'meta.json').write_text(json.dumps(meta))
        return release_assets.check(work / 'payload.json', directory, work / 'meta.json',
                                    self.TAG, self.COMMIT, self.BUILD, manifest)

    def test_check_accepts_consistent_payload_and_envelope(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / 'dist'
            directory.mkdir()
            payload, meta = self.fixture(directory)
            raw = json.dumps(payload).encode()
            envelope = Path(temporary) / 'app-update-stable.json'
            envelope.write_text(json.dumps({'format': 'tunhub-app-update', 'signatures': [{'keyId': 'k1', 'sig': 'x'}],
                                            'payload': base64.urlsafe_b64encode(raw).decode().rstrip('=')}))
            self.run_check(directory, payload, meta, envelope)
            lines = release_assets.sums(directory, '1.2.0', [])
            self.assertEqual(len(lines), 9)
            self.assertTrue(any(line.endswith('linux-x64.deb') for line in lines))

    def test_check_rejects_mismatches(self):
        mutations = [
            lambda p, m: p['artifacts'][0].update(sha256='0' * 64),
            lambda p, m: p['artifacts'][0].update(url='https://example.com/x'),
            lambda p, m: p['artifacts'].pop(),
            lambda p, m: p.update(build=1),
            lambda p, m: p.update(commit='c' * 40),
            lambda p, m: [a.update(versionCode=1) for a in p['artifacts'] if a['kind'] == 'android-apk'],
            lambda p, m: [a.update(certSha256='c' * 64) for a in p['artifacts'] if a['kind'] == 'android-apk'],
            # The .deb is a release asset only; old clients reject unknown kinds.
            lambda p, m: p['artifacts'].append(dict(p['artifacts'][-1], kind='linux-deb',
                                                    fileName='TunHub-v1.2.0-linux-x64.deb')),
        ]
        for index, mutate in enumerate(mutations):
            with self.subTest(index=index), tempfile.TemporaryDirectory() as temporary:
                directory = Path(temporary) / 'dist'
                directory.mkdir()
                payload, meta = self.fixture(directory)
                mutate(payload, meta)
                with self.assertRaises(release_assets.AssetError):
                    self.run_check(directory, payload, meta)

    def test_uploaded(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / 'dist'
            directory.mkdir()
            (directory / 'a.apk').write_bytes(b'apk')
            assets = Path(temporary) / 'assets.jsonl'
            assets.write_text(json.dumps({'name': 'a.apk', 'size': 3, 'state': 'uploaded', 'digest': 'sha256:' + sha(b'apk')}) + '\n')
            release_assets.uploaded(directory, assets)
            assets.write_text(json.dumps({'name': 'a.apk', 'size': 3, 'state': 'uploaded', 'digest': 'sha256:' + '0' * 64}) + '\n')
            with self.assertRaises(release_assets.AssetError):
                release_assets.uploaded(directory, assets)


class AndroidTest(unittest.TestCase):
    def test_version_codes(self):
        self.assertEqual(android_release.expected_code('universal', 10200), 102000)
        self.assertEqual(android_release.expected_code('armeabi-v7a', 10200), 102001)
        self.assertEqual(android_release.expected_code('arm64-v8a', 10200), 102002)
        self.assertEqual(android_release.expected_code('x86_64', 10200), 102003)
        # Every variant of the next build outranks every variant of this one.
        self.assertGreater(android_release.expected_code('universal', 10201),
                           android_release.expected_code('x86_64', 10200))
        top = release_version.MAX_BUILD
        self.assertLess(android_release.expected_code('x86_64', top), 2_100_000_000)
        with self.assertRaises(android_release.ReleaseError):
            android_release.expected_code('x86_64', top + 1)

    def test_largest_tag_fits(self):
        with self.assertRaises(ValueError):
            release_version.parse('v21000.0.0')
        version, build = release_version.parse('v20999.99.99')
        self.assertLess(android_release.expected_code('x86_64', build), 2_100_000_000)

    def manifest(self, directory, build, codes, cert='b' * 64, envelope='tunhub-app-update',
                 app=android_release.PACKAGE):
        payload = {'appId': app, 'build': build, 'artifacts': [{'kind': 'android-apk', 'arch': arch, 'versionCode': code, 'certSha256': cert}
                                                 for arch, code in codes.items()]}
        path = directory / 'previous.json'
        path.write_text(json.dumps({'format': envelope, 'signatures': [],
                                    'payload': base64.urlsafe_b64encode(json.dumps(payload).encode()).decode()}))
        return path

    def test_previous(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            meta = directory / 'meta.json'
            meta.write_text(json.dumps({'build': 10200, 'certSha256': 'b' * 64, 'apks': {
                'u.apk': {'arch': 'universal', 'versionCode': 102000},
                'a.apk': {'arch': 'arm64-v8a', 'versionCode': 102002}}}))
            android_release.previous(meta, None)
            android_release.previous(meta, self.manifest(directory, 10100, {'universal': 101000, 'x86_64': 101003}))
            # 0.1.x was another Android app: its codes and certificate bind nothing.
            android_release.previous(meta, self.manifest(directory, 106, {'universal': 999999}, 'c' * 64,
                                                         'old-app-update', 'org.example.old'))
            for envelope, app in (('other', android_release.PACKAGE), ('tunhub-app-update', None)):
                with self.subTest(envelope=envelope, app=app), self.assertRaises(android_release.ReleaseError):
                    android_release.previous(meta, self.manifest(directory, 10100, {'universal': 101000}, envelope=envelope, app=app))
            cases = ((10200, {'arm64-v8a': 101002}, 'b' * 64),     # build not greater
                     (10100, {'x86_64': 102001}, 'b' * 64),        # universal below the old maximum
                     (10100, {'arm64-v8a': 101002}, 'c' * 64))     # certificate changed
            for build, codes, cert in cases:
                with self.subTest(build=build, codes=codes), self.assertRaises(android_release.ReleaseError):
                    android_release.previous(meta, self.manifest(directory, build, codes, cert))

    def test_sign_requires_environment_without_echoing_it(self):
        with tempfile.TemporaryDirectory() as temporary:
            with self.assertRaises(android_release.ReleaseError) as raised:
                android_release.sign(Path(temporary), Path(temporary) / 'out', 'b' * 64, Path(temporary),
                                     {'TUNHUB_ANDROID_KEYSTORE_PASSWORD': 'hunter2'})
            self.assertNotIn('hunter2', str(raised.exception))

    def test_digest_normalization(self):
        self.assertEqual(android_release.normalize_digest(':'.join(['AB'] * 32)), 'ab' * 32)
        with self.assertRaises(android_release.ReleaseError):
            android_release.normalize_digest('abc')


class FetchTest(unittest.TestCase):
    def test_hash_mismatch_is_rejected(self):
        class Response(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *args):
                self.close()

        with tempfile.TemporaryDirectory() as temporary:
            target = Path(temporary) / 'tool'
            with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
                fetch_tool.fetch('appimagetool', target, opener=lambda url, timeout: Response(b'evil'))
            self.assertFalse(target.exists())
            self.assertEqual(list(Path(temporary).iterdir()), [])

    def test_pins_are_https_and_sha256(self):
        for name, (url, digest) in fetch_tool.PINS.items():
            self.assertTrue(url.startswith('https://github.com/'), name)
            self.assertRegex(digest, r'^[0-9a-f]{64}$')


if __name__ == '__main__':
    unittest.main()
