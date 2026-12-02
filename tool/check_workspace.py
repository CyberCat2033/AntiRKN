#!/usr/bin/env python3
"""Fast architecture, source integrity and localization checks; no network."""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
errors = []
expected_base = 'f20fc58fce6c4bb1a53d82a2070ad3d4aea2e663d0c1489af23e5b5aa8495ce4'
if hashlib.sha256((ROOT / 'base.yml').read_bytes()).hexdigest() != expected_base:
    errors.append('base.yml changed: review the source-template policy and fixture baseline')

# A runner source edit changes its release hash. Require an explicit version
# bump and a reviewed release lock instead of silently shipping a second build
# under the same server directory name.
runner_lock = json.loads((ROOT / 'schemas/runner-release-lock.json').read_text())
runner_unit = (ROOT / 'server/runner/tunhub-runner.service').read_text()
runner_version = re.search(r'/tunhub-runner/v(\d+)/runner\.py daemon', runner_unit)
if runner_version is None or int(runner_version.group(1)) != runner_lock['version']:
    errors.append('runner service version differs from the release lock')
elif set(re.findall(r'/tunhub-runner/v(\d+)/', runner_unit)) != {runner_version.group(1)}:
    errors.append('runner service names more than one runner directory')
runner_hashes = {
    name: hashlib.sha256((ROOT / 'server/runner' / name).read_bytes()).hexdigest()
    for name in runner_lock['hashes']
}
runner_release = hashlib.sha256(json.dumps(runner_hashes, sort_keys=True).encode()).hexdigest()
if runner_hashes != runner_lock['hashes'] or runner_release != runner_lock['release']:
    errors.append('runner source differs from the release lock: bump its version and register the predecessor')
runner_bundle = (ROOT / 'packages/ssh_transport/lib/src/runner_bundle.g.dart').read_text()
if f"const runnerRelease =\n    '{runner_lock['release']}';" not in runner_bundle:
    errors.append('bundled runner release differs from the release lock')

# One Mihomo release everywhere: go.mod pins the version, the build stamp
# names its upstream tag commit, and the worker, client and runner repeat both.
def mihomo_value(path, pattern):
    found = re.search(pattern, (ROOT / path).read_text(), re.M)
    return found.group(1) if found else None
mihomo_version = mihomo_value('native/mihomo/go.mod', r'github\.com/metacubex/mihomo v(\S+)$')
mihomo_revision = mihomo_value('tool/build_mihomo.py', r"^REVISION = '([0-9a-f]{40})'")
for path, pattern, expected in [
    ('tool/build_mihomo.py', r"^VERSION = '([^']+)'", mihomo_version),
    ('native/mihomo/validator/validate.go', r'^const Version = "([^"]+)"', mihomo_version),
    ('native/mihomo/validator/validate.go', r'^const Revision = "([^"]+)"', mihomo_revision),
    ('native/mihomo/README.md', r'mihomo/tree/v(\S+)$', mihomo_version),
    ('native/mihomo/README.md', r'^Revision: ([0-9a-f]{40})', mihomo_revision),
    ('packages/mihomo_runtime/lib/tunhub_mihomo_runtime.dart', r"^const mihomoVersion = '([^']+)'", mihomo_version),
    ('packages/mihomo_runtime/lib/tunhub_mihomo_runtime.dart', r"^const mihomoRevision = '([^']+)'", mihomo_revision),
    ('packages/profile_compiler/lib/src/compiler.dart', r"targetCore = 'mihomo-v([^']+)'", mihomo_version),
    ('server/runner/xray_transaction.py', r"payload\['core'\]!='([0-9a-f]{40})'", mihomo_revision),
]:
    if mihomo_version is None or mihomo_revision is None or mihomo_value(path, pattern) != expected:
        errors.append(f'{path}: Mihomo version or revision differs from go.mod and tool/build_mihomo.py')

arb_root = ROOT / 'apps/manager/lib/l10n'
catalogs = {lang: json.loads((arb_root / f'app_{lang}.arb').read_text()) for lang in ['en', 'ru']}
keys = lambda c: {k for k in c if not k.startswith('@')}
if keys(catalogs['en']) != keys(catalogs['ru']):
    errors.append('RU/EN localization keys differ')
for key in keys(catalogs['en']) & keys(catalogs['ru']):
    for lang in catalogs:
        if not isinstance(catalogs[lang][key], str) or not catalogs[lang][key].strip():
            errors.append(f'{lang}: empty or invalid translation for {key}')
    placeholders = lambda text: set(re.findall(r'\{(\w+)\}', text))
    if placeholders(catalogs['en'][key]) != placeholders(catalogs['ru'][key]):
        errors.append(f'Translation placeholders differ: {key}')

allowed = {
    'mihomo_runtime': {'tunhub_domain', 'flutter', 'crypto', 'yaml', 'path_provider'},
    'domain': set(),
    'network_inventory': {'tunhub_domain'},
    'profile_compiler': {'tunhub_domain', 'crypto', 'yaml', 'yaml_edit'},
    'design_system': {'flutter', 'animations'},
    'storage': {'tunhub_domain', 'tunhub_integrations', 'shared_preferences', 'file_selector', 'url_launcher', 'flutter', 'cryptography', 'flutter_secure_storage', 'path_provider', 'sqlite3', 'sqlite3_flutter_libs'},
    'integrations': {'tunhub_domain', 'cryptography'},
    'sync': {'tunhub_domain', 'cryptography'},
    'app_update': {'tunhub_domain', 'cryptography', 'ffi'},
    'ssh_transport': {'tunhub_domain', 'tunhub_network_inventory', 'dartssh2'},
}
for package, dependencies in allowed.items():
    for path in (ROOT / 'packages' / package / 'lib').rglob('*.dart'):
        for target in re.findall(r"(?:import|export)\s+['\"]([^'\"]+)['\"]", path.read_text()):
            if target.startswith('package:') and target[8:].split('/')[0] not in dependencies:
                errors.append(f'{path.relative_to(ROOT)}: forbidden dependency {target}')
            if package in {'domain', 'profile_compiler', 'network_inventory', 'sync'} and target in {'dart:io', 'dart:ui'}:
                errors.append(f'{path.relative_to(ROOT)}: domain layer cannot import {target}')

# The product was renamed; the old name is allowed only in the hashes of runner
# releases already installed on servers and on hand-written transition lines
# that carry the marker (removed together with this exception).
old_name = re.compile(rb'anti[-_ ]?rkn', re.IGNORECASE)
old_name_allowed = re.compile(r'schemas/runner-predecessor(-v\d+)?\.json|tool/rebrand\.py')
try:
    tracked = subprocess.run(['git', 'ls-files', '-z'], cwd=ROOT, check=True,
                             capture_output=True, timeout=60).stdout.decode().split('\0')
except (OSError, subprocess.SubprocessError):
    tracked = []  # not a Git checkout: nothing to compare against
for name in tracked:
    path = ROOT / name
    if not name or old_name_allowed.fullmatch(name) or not path.is_file():
        continue
    if old_name.search(name.encode()):
        errors.append(f'{name}: old product name in the path')
    for number, line in enumerate(path.read_bytes().splitlines(), 1):
        if old_name.search(line) and b'rebrand-legacy' not in line:
            errors.append(f'{name}:{number}: old product name')

for error in errors:
    print(error, file=sys.stderr)
if errors:
    sys.exit(1)
print(f'Architecture boundaries, base.yml SHA-256 and {len(keys(catalogs["en"]))} RU/EN messages: OK')
