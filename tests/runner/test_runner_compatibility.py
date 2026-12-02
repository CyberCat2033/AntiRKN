"""The released v44 variants must upgrade, while unknown variants stay blocked."""

import hashlib
import json
import re
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
MANIFESTS = json.loads((ROOT / 'schemas/runner-predecessor-v44.json').read_text())


class RunnerCompatibilityTests(unittest.TestCase):
    def _inspect(self, manifest, *, old_limit_files=frozenset(), version='v44', tamper=None):
        generated = (ROOT / 'packages/ssh_transport/lib/src/runner_bundle.g.dart').read_text()
        source = generated.split("const runnerInspector = r'''", 1)[1].split("''';", 1)[0]
        scope = {}
        exec(source, scope)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            # Versions before the rename stay under the old name until the
            # first TunHub runner moves them (rebrand-legacy).
            legacy = scope['LEGACY_SERVICE'] in manifest['hashes']
            base = root / ('legacy-runner' if legacy else 'runner')
            installed = base / version
            installed.mkdir(parents=True)
            unit = root / (scope['LEGACY_SERVICE'] if legacy else 'tunhub-runner.service')
            fixtures = {}
            for name, expected in manifest['hashes'].items():
                content = ('released-fixture:' + name).encode()
                if name != tamper:
                    fixtures[content] = expected
                path = unit if name in ('tunhub-runner.service', scope['LEGACY_SERVICE']) else installed / name
                path.write_bytes(content)
            # This exercises trust in registered manifests, independently of
            # future source edits. The release-lock gate verifies current bytes.
            actual_sha256 = hashlib.sha256
            scope['hashlib'] = SimpleNamespace(sha256=lambda data: (
                SimpleNamespace(hexdigest=lambda: fixtures[data]) if data in fixtures
                else actual_sha256(data)))
            (installed / 'manifest.json').write_text(json.dumps(manifest))
            scope['BASE'] = root / 'runner'
            scope['UNIT'] = root / 'tunhub-runner.service'
            scope['LEGACY_BASE'] = root / 'legacy-runner'
            scope['LEGACY_UNIT'] = root / scope['LEGACY_SERVICE']
            original_lstat = Path.lstat

            def root_owned(path):
                meta = original_lstat(path)
                if path == root or root in path.parents:
                    return SimpleNamespace(st_uid=0, st_mode=meta.st_mode, st_size=meta.st_size)
                return meta

            with patch.object(Path, 'lstat', root_owned):
                return scope['inspect_runner']()

    def test_the_current_release_reads_back_as_installed(self):
        # install.py confirms an upgrade by this read-back. A stale manifest
        # path (v75 reading v74/manifest.json, 2026-11-26) made every upgrade
        # time out and roll back, then showed the server as incompatible.
        lock = json.loads((ROOT / 'schemas/runner-release-lock.json').read_text())
        manifest = dict(release=lock['release'], hashes=lock['hashes'])
        actual = self._inspect(manifest, version='v%d' % lock['version'])
        self.assertEqual(actual['state'], 'installed')
        self.assertEqual(actual['release'], lock['release'])

    def test_both_released_v44_variants_are_upgradeable(self):
        self.assertEqual(len(MANIFESTS), 2)
        for index, manifest in enumerate(MANIFESTS):
            with self.subTest(release=manifest['release']):
                old_files = {'vless.py', 'inbound_remove.py'} if index == 0 else set()
                actual = self._inspect(manifest, old_limit_files=old_files)
                self.assertEqual(actual['state'], 'installed')
                self.assertEqual(actual['release'], manifest['release'])
                self.assertTrue(actual['upgradable'])














































    def test_every_registered_predecessor_is_upgradeable(self):
        """Each variant of every version the inspector trusts, with its file
        set taken from the manifest alone."""
        def number(path):
            found = re.fullmatch(r'runner-predecessor(?:-v([0-9]+))?\.json', path.name)
            return int(found.group(1) or 1)
        lock = json.loads((ROOT / 'schemas/runner-release-lock.json').read_text())
        paths = sorted((ROOT / 'schemas').glob('runner-predecessor*.json'), key=number)
        self.assertEqual([number(p) for p in paths], list(range(1, lock['version'])))
        checked = 0
        for path in paths:
            data = json.loads(path.read_text())
            for manifest in data if isinstance(data, list) else [data]:
                with self.subTest(version=number(path), release=manifest['release']):
                    actual = self._inspect(manifest, version='v%d' % number(path))
                    self.assertEqual(actual['state'], 'installed')
                    self.assertEqual(actual['release'], manifest['release'])
                    self.assertTrue(actual['upgradable'])
                checked += 1
        self.assertGreaterEqual(checked, 108)

    def test_a_changed_predecessor_file_is_a_conflict(self):
        manifest = json.loads((ROOT / 'schemas/runner-predecessor-v91.json').read_text())
        actual = self._inspect(manifest, version='v91', tamper='traffic.py')
        self.assertEqual(actual['state'], 'conflict')
        self.assertFalse(actual['upgradable'])

    def test_unknown_v44_variant_remains_blocked(self):
        manifest = json.loads(json.dumps(MANIFESTS[1]))
        manifest['hashes']['vless.py'] = MANIFESTS[0]['hashes']['vless.py']
        manifest['release'] = hashlib.sha256(
            json.dumps(manifest['hashes'], sort_keys=True).encode()
        ).hexdigest()
        actual = self._inspect(manifest, old_limit_files={'vless.py'})
        self.assertEqual(actual['state'], 'conflict')
        self.assertFalse(actual['upgradable'])


if __name__ == '__main__':
    unittest.main()
