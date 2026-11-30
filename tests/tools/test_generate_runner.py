"""The runner version is named once, by the service unit; the generator
refuses a tree whose installer, inspector or predecessors disagree."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
COPIED = ['tool/generate_runner.py', 'schemas', 'server/runner',
          'packages/domain/lib/src', 'packages/ssh_transport/lib/src']


class GenerateRunnerVersionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in COPIED:
            source, target = ROOT / name, self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, target, ignore=shutil.ignore_patterns('__pycache__'))
            else:
                shutil.copy(source, target)

    def check(self):
        return subprocess.run([sys.executable, str(self.root / 'tool/generate_runner.py'), '--check'],
                              capture_output=True, text=True, timeout=300)

    def edit(self, name, old, new):
        path = self.root / name
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1))

    def test_the_committed_tree_is_consistent(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_directory_named_in_the_installer_is_refused(self):
        self.edit('server/runner/install.py', 'BASE / RUNNER_VERSION', "BASE / 'v93'")
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('install.py names a runner directory', result.stderr)

    def test_a_directory_named_in_the_inspector_is_refused(self):
        self.edit('server/runner/runner_inspect.py', 'current = BASE / RUNNER_VERSION', "current = BASE / 'v93'")
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('runner_inspect.py names a runner directory', result.stderr)

    def test_a_unit_naming_two_directories_is_refused(self):
        path = self.root / 'server/runner/antirkn-runner.service'
        unit = path.read_text()
        current = re.search(r'/v([0-9]+)/runner\.py', unit).group(1)
        path.write_text(unit.replace(f'/v{current}/runner_incidents.py', f'/v{int(current) - 1}/runner_incidents.py'))
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('names more than one runner directory', result.stderr)

    def test_an_unregistered_predecessor_is_refused(self):
        unit = (self.root / 'server/runner/antirkn-runner.service').read_text()
        current = int(re.search(r'/v([0-9]+)/runner\.py', unit).group(1))
        (self.root / f'schemas/runner-predecessor-v{current - 1}.json').unlink()
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('runner predecessors must be exactly', result.stderr)

    def test_a_predecessor_of_the_current_version_is_refused(self):
        unit = (self.root / 'server/runner/antirkn-runner.service').read_text()
        current = int(re.search(r'/v([0-9]+)/runner\.py', unit).group(1))
        shutil.copy(self.root / f'schemas/runner-predecessor-v{current - 1}.json',
                    self.root / f'schemas/runner-predecessor-v{current}.json')
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('runner predecessors must be exactly', result.stderr)


if __name__ == '__main__':
    unittest.main()
