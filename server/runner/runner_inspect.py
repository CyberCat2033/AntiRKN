# Shared read-only preflight; known predecessor manifests are bundled.
import hashlib
import json
import os
from pathlib import Path
import platform
import sqlite3
import stat
import subprocess
import sys

BASE = Path('/usr/local/lib/tunhub-runner')
UNIT = Path('/etc/systemd/system/tunhub-runner.service')
# Files of this release; RUNNER_VERSION and the verified predecessor
# manifests (_ALL_PREDECESSORS) are prepended by tool/generate_runner.py from
# the service unit and schemas/runner-predecessor*.json.
PROGRAMS = ('runner.py', 'contract.py', 'panel.py', 'panel_api.py', 'panel_release.py', 'vless.py', 'vless_contract.py', 'components.py', 'component_releases.py', 'panel_discovery.py', 'apt.py', 'observed_inbounds.py', 'panel_update.py', 'panel_update_release.py', 'awg.py', 'awg_contract.py', 'awg_network.py', 'awg_external.py', 'tt.py', 'tt_common.py', 'tt_external.py', 'tt_certificates.py', 'tt_contract.py', 'tt_tomli_parser.py', 'tt_tomli_re.py', 'tt_tomli_types.py', 'tt_tomli_LICENSE', 'client_revocations.py', 'protocol_remove.py', 'ssh_harden.py', 'inbound_remove.py', 'managed_existing.py', 'managed_vless.py', 'managed_awg.py', 'managed_tt.py', 'connectivity_probe.py', 'xray_transaction.py', 'xray_upgrade_release.py', 'server_reboot.py', 'panel_clients.py', 'client_egress.py', 'egress_config.py', 'egress_network.py', 'egress_probe.py', 'egress_access.py', 'component_upgrade.py', 'upgrade_probe.py', 'sysutil.py', 'relay_inbound.py', 'upgrade_checks.py', 'traffic.py', 'runner_incidents.py', 'ssh_guard.py', 'tls_search.py', 'rebrand_migration.py')
SERVICE = 'tunhub-runner.service'
# rebrand-legacy: predecessors up to v107 were installed under the old name.
LEGACY_SERVICE = 'antirkn-runner.service'  # rebrand-legacy
LEGACY_BASE = Path('/usr/local/lib/antirkn-runner')  # rebrand-legacy
LEGACY_UNIT = UNIT.with_name(LEGACY_SERVICE)


def service_hash(manifest):
    hashes = manifest['hashes']
    return hashes[SERVICE] if SERVICE in hashes else hashes[LEGACY_SERVICE]


def verified_predecessors():
    """Each verified predecessor version, oldest first, with its known
    manifest variants. Their files are those the manifests list."""
    def number(item):
        return int(item[0][1:])
    return [(version, data if isinstance(data, list) else [data])
            for version, data in sorted(_ALL_PREDECESSORS.items(), key=number)]


def inspect_runner():
    hashes, unsafe = {}, False
    predecessors_by_version = verified_predecessors()
    names_by_version = {version: sorted({name for manifest in variants for name in manifest['hashes']} - {SERVICE, LEGACY_SERVICE})
                        for version, variants in predecessors_by_version}
    # A server not yet moved to the new name keeps its predecessors there.
    old_base = LEGACY_BASE if LEGACY_BASE.is_dir() else BASE
    base_of = {version: old_base for version in names_by_version}
    names_by_version[RUNNER_VERSION] = PROGRAMS
    base_of[RUNNER_VERSION] = BASE
    directories = {BASE, old_base} | {base_of[version] / version for version in names_by_version}
    paths = [BASE, UNIT, LEGACY_UNIT] + ([old_base] if old_base != BASE else [])
    for version, names in names_by_version.items():
        paths += [base_of[version] / version, base_of[version] / version / 'manifest.json']
        paths += [base_of[version] / version / name for name in names]
    for path in paths:
        try:
            meta = path.lstat()
            safe = meta.st_uid == 0 and not meta.st_mode & 0o022 and not stat.S_ISLNK(meta.st_mode)
            if path in directories:
                safe = safe and stat.S_ISDIR(meta.st_mode)
                content = b'directory'
            else:
                safe = safe and stat.S_ISREG(meta.st_mode) and meta.st_size < 1048576
                content = path.read_bytes() if safe else b'unsafe'
            unsafe |= not safe
            hashes[str(path)] = hashlib.sha256(content).hexdigest()
        except FileNotFoundError:
            hashes[str(path)] = None
        except (OSError, ValueError):
            unsafe = True
            hashes[str(path)] = 'unreadable'
    release, state, upgradable = None, 'missing', False
    try:
        predecessors = []
        unit_hash = hashes[str(UNIT)] or hashes[str(LEGACY_UNIT)]
        for version, variants in predecessors_by_version:
            if hashes[str(old_base / version)]:
                manifest = json.loads((old_base / version / 'manifest.json').read_text())
                # One of the known variants of this version, byte for byte.
                matching = [e for e in variants if manifest.get('release') == e.get('release') and manifest.get('hashes') == e.get('hashes')]
                if not matching: raise ValueError()
                expected = matching[0]
                for name in set(expected['hashes']) - {SERVICE, LEGACY_SERVICE}:
                    if hashes[str(old_base / version / name)] != expected['hashes'][name]: raise ValueError()
                predecessors.append(manifest)
        current = BASE / RUNNER_VERSION
        if hashes[str(current)]:
            manifest = json.loads((current / 'manifest.json').read_text())
            if set(manifest) != {'release','hashes'} or set(manifest['hashes']) != set(PROGRAMS) | {SERVICE}: raise ValueError()
            for name in PROGRAMS:
                if hashes[str(current / name)] != manifest['hashes'][name]: raise ValueError()
            expected = hashlib.sha256(json.dumps(manifest['hashes'], sort_keys=True).encode()).hexdigest()
            if manifest['release'] != expected: raise ValueError()
            release = expected
            if unit_hash == manifest['hashes'][SERVICE]:
                state = 'installed'
            elif unit_hash is None or any(unit_hash == service_hash(old) for old in predecessors):
                state = 'partial'
            else: raise ValueError()
        elif predecessors:
            # The service may still point at any verified predecessor. This is
            # deliberately a set membership check: interrupted or manually
            # repeated upgrades can leave more than one old directory behind,
            # and the newest directory is not necessarily the active one.
            matching = predecessor_for_unit(predecessors, unit_hash)
            if matching is not None:
                release, state, upgradable = matching['release'], 'installed', True
            else:
                release, state, upgradable = predecessors[-1]['release'], 'partial', True
        elif any(hashes.values()): raise ValueError()
    except (ValueError, KeyError, TypeError, OSError):
        unsafe = True
    if unsafe:
        state, upgradable = 'conflict', False
    distro = dict(line.split('=',1) for line in Path('/etc/os-release').read_text().splitlines() if '=' in line)
    systemd = Path('/run/systemd/system').is_dir()
    if systemd:
        version_text = subprocess.check_output(['/usr/bin/systemctl','--version'],timeout=10,text=True)
        systemd = int(version_text.splitlines()[0].split()[1]) >= 235
    supported = distro.get('ID','').strip('"') == 'ubuntu' and platform.machine() == 'x86_64' and sys.version_info >= (3,8) and systemd
    active = systemd and any(subprocess.run(['/usr/bin/systemctl','is-active','--quiet',name],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10).returncode == 0
                             for name in (SERVICE, LEGACY_SERVICE))
    return dict(supported=supported,state=state,release=release,fingerprint=hashlib.sha256(json.dumps(hashes,sort_keys=True).encode()).hexdigest(),active=active,upgradable=upgradable)


def predecessor_for_unit(predecessors, unit_hash):
    return next((old for old in predecessors
                 if unit_hash == service_hash(old)), None)
