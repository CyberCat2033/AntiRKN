"""Pinned server software lifecycle. Configuring endpoints/peers is separate.

One owned version directory and an atomic pointer; backups/checkpoints survive
SSH loss. Unknown installations and edits are never adopted automatically.
"""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import time
import zipfile

from component_releases import RELEASES
from panel import (DownloadError, PanelError, atomic_copy, atomic_file, digest, fetch_pinned, run,
                   safe_file, sync_directory)
from sysutil import run as sysutil_run

BASE = Path('/usr/local/lib/antirkn-components')
BIN = Path('/usr/local/bin')
CONFIG = Path('/etc/antirkn-components')
UNITS = Path('/etc/systemd/system')
STEPS = 6
PREPARE_STEPS = 3
# A prepared release nobody installed is dropped after this long.
CACHE_SECONDS = 7 * 86400
CACHE_FILES = 32
BUILD_PROCESSES = {}


class ComponentError(Exception):
    def __init__(self, code='component_conflict'):
        self.code = code


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':')).encode()


def process_identity(pid):
    """[boot id, start time] of a live process, or None. A PID alone may name
    another process after a restart or a reboot."""
    try:
        boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        raw = Path('/proc/%d/stat' % pid).read_text()
        # Field 22 (starttime); the fields after the parenthesised name start at 3.
        return [boot, int(raw[raw.rindex(')') + 2:].split()[19])]
    except (OSError, ValueError, IndexError, TypeError):
        return None


def same_process(pid, identity):
    """Only a process proven to be the recorded one is ever signalled."""
    return (type(pid) is int and pid > 1 and isinstance(identity, list)
            and process_identity(pid) == identity)


def release_hash(component, release=None):
    return hashlib.sha256(encode(release or RELEASES[component])).hexdigest()


def minimum_version(component):
    """The oldest release configuration code supports. It stays below the pin
    after the pin moves, so a server not yet updated keeps working (TrustTunnel
    1.1.0 while new installs get 1.3.1)."""
    pinned = RELEASES[component]
    return pinned.get('minimumVersion', pinned['version'])


# X.Y.Z, and for TrustTunnel an upstream pre-release X.Y.Z-alpha|beta|rc[.N]
# that the person chose explicitly (the app offers only stable ones as updates).
VERSION = re.compile(r'([0-9]{1,4})\.([0-9]{1,4})\.([0-9]{1,10})(?:-(alpha|beta|rc)(?:\.([0-9]{1,4}))?)?')


def version_key(text):
    """Order of a version: a pre-release comes before its release
    (1.3.2-beta.1 < 1.3.2-rc.1 < 1.3.2). ValueError when it is not one."""
    match = VERSION.fullmatch(text) if isinstance(text, str) else None
    if match is None:
        raise ValueError('version')
    major, minor, patch = (int(match.group(i)) for i in (1, 2, 3))
    if match.group(4) is None:
        return (major, minor, patch, 1, '', 0)
    return (major, minor, patch, 0, match.group(4), int(match.group(5) or 0))


def usable(component, record):
    """Configuration code may use this AntiRKN install: the supported minimum
    or a newer release of the same generation (the pin, a checked update).
    Requiring exactly the pinned version made every update break AWG/TT edits.
    """
    if not record:
        return False
    pinned = RELEASES[component]
    try:
        for key in (('version', 'toolsVersion') if component == 'amneziawg' else ('version',)):
            have = version_key(record[key])
            want = version_key(minimum_version(component) if key == 'version' else pinned[key])
            if have[0] != want[0] or have < want:
                return False
    except (KeyError, TypeError, ValueError, AttributeError):
        return False
    return True


def split_payload(payload):
    """(chosen release or None, deviceCheck or None) of a component_install
    payload: a release the app chose, the device's checks of an update
    (upgrade_checks), both, or nothing (the pinned release, unchecked)."""
    if not payload:
        return None, None
    try:
        value = json.loads(payload) if isinstance(payload, str) else payload
    except ValueError:
        raise ComponentError('component_incompatible')
    if not isinstance(value, dict):
        raise ComponentError('component_incompatible')
    choice = {k: v for k, v in value.items() if k != 'deviceCheck'}
    return choice or None, value.get('deviceCheck')


def release_for(component, payload=None):
    """The pinned release, or a newer upstream one the app chose (stable, or a
    TrustTunnel pre-release chosen explicitly with a warning).

    Only the version and its archive change; the source of the archive is
    fixed per component and its size and SHA-256 are checked on download.
    """
    base = RELEASES[component]
    choice, _ = split_payload(payload)
    if choice is None:
        return base
    version, archive = choice.get('version'), choice.get('archive')
    match = VERSION.fullmatch(version) if isinstance(version, str) else None
    if (match is None or match.group(4) is not None and component != 'trusttunnel'
            or not isinstance(archive, dict) or set(archive) != {'url', 'bytes', 'sha256'}
            or type(archive['bytes']) is not int or not 0 < archive['bytes'] <= 100 * 1024 * 1024
            or not isinstance(archive['sha256'], str) or not re.fullmatch('[a-f0-9]{64}', archive['sha256'])):
        raise ComponentError('component_incompatible')
    release = json.loads(json.dumps(base))
    release['version'] = version
    if component == 'amneziawg':
        commit = choice.get('commit')
        if not isinstance(commit, str) or not re.fullmatch('[a-f0-9]{40}', commit) or archive['url'] != (
                'https://codeload.github.com/amnezia-vpn/amneziawg-go/tar.gz/' + commit):
            raise ComponentError('component_incompatible')
        release['commit'] = commit
        release['archives']['source'] = dict(archive)
    elif component == 'trusttunnel':
        if archive['url'] != ('https://github.com/TrustTunnel/TrustTunnel/releases/download/v%s/'
                              'trusttunnel-v%s-linux-x86_64.tar.gz' % (version, version)):
            raise ComponentError('component_incompatible')
        # Per-file hashes are unknown for a release AntiRKN did not pin; the
        # archive hash covers them and the programs are taken by name.
        release['archives']['endpoint'] = dict(archive)
    else:
        raise ComponentError('component_incompatible')
    release['chosen'] = True
    return release


def names(component):
    """Programs every release of the component ships."""
    return ('trusttunnel_endpoint',) if component == 'trusttunnel' else ('amneziawg-go', 'awg', 'awg-quick')


def optional_names(component):
    """Programs only some releases ship: TrustTunnel 1.3 moved setup_wizard
    into the endpoint (`trusttunnel_endpoint --setup-wizard`)."""
    return ('setup_wizard',) if component == 'trusttunnel' else ()


def programs(component):
    return tuple(names(component)) + optional_names(component)


def unit_name(component):
    return 'antirkn-trusttunnel.service' if component == 'trusttunnel' else 'antirkn-awg@.service'


def unit_source(component):
    if component == 'trusttunnel':
        body = ('Type=simple\nWorkingDirectory=/etc/antirkn-components/trusttunnel\n'
            'ExecStart=/usr/local/bin/trusttunnel_endpoint vpn.toml hosts.toml\n'
            'Restart=on-failure\nRestartSec=3\n')
    else:
        body = ('Type=oneshot\nRemainAfterExit=yes\n'
            'Environment=PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n'
            'Environment=WG_QUICK_USERSPACE_IMPLEMENTATION=/usr/local/bin/amneziawg-go\n'
            'ExecStart=/usr/local/bin/awg-quick up /etc/antirkn-components/amneziawg/%i.conf\n'
            'ExecStop=/usr/local/bin/awg-quick down /etc/antirkn-components/amneziawg/%i.conf\n')
    return ('[Unit]\nDescription=AntiRKN ' + component + '\nAfter=network-online.target\n'
        'Wants=network-online.target\n[Service]\nUMask=0077\n' + body +
        '[Install]\nWantedBy=multi-user.target\n').encode()


def active_units(component):
    patterns = ['antirkn-trusttunnel.service', 'antirkn-tt@*.service'] if component == 'trusttunnel' else ['antirkn-awg@*.service']
    result = run(['/usr/bin/systemctl', 'list-units', '--state=active,activating',
        '--type=service', '--no-legend', '--plain', *patterns], timeout=20)
    if result.returncode:
        raise ComponentError('component_prerequisites')
    units = [line.split()[0] for line in result.stdout.decode().splitlines() if line.strip()]
    if any(not re.fullmatch(r'antirkn-trusttunnel\.service|antirkn-tt@[a-f0-9]{32}\.service|antirkn-awg@[A-Za-z0-9_=+.-]{1,15}\.service', u) for u in units):
        raise ComponentError()
    return sorted(units)


def config_snapshot(component):
    root = CONFIG / component
    if not root.exists() and not root.is_symlink():
        return {}
    safe_directory(CONFIG)
    safe_directory(root)
    result = {}
    for p in root.rglob('*'):
        if len(result) >= 10000:
            raise ComponentError()
        if p.is_symlink():
            raise ComponentError()
        if p.is_dir():
            safe_directory(p)
        else:
            safe_file(p, 1024 * 1024)
        result[str(p.relative_to(root))] = snapshot(p)
    return result


def safe_directory(path):
    st = path.lstat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != 0 or st.st_mode & 0o022:
        raise ComponentError()


def snapshot(path):
    if not path.exists() and not path.is_symlink():
        return None
    st = path.lstat()
    if stat.S_ISLNK(st.st_mode):
        return ['link', os.readlink(path)]
    if stat.S_ISREG(st.st_mode):
        if st.st_size > 32 * 1024 * 1024:
            raise ComponentError()
        return ['file', st.st_uid, st.st_mode, digest(path)]
    return ['directory', st.st_uid, st.st_mode, st.st_ino]


def installed(component):
    root = BASE / component
    if not root.exists() and not root.is_symlink():
        return None
    safe_directory(BASE)
    safe_directory(root)
    pointer = root / 'current'
    if not pointer.is_symlink():
        # An interrupted first install has no committed public version yet.
        return None
    target = os.readlink(pointer)
    if not re.fullmatch(r'versions/[a-f0-9]{64}', target):
        raise ComponentError()
    version = root / target
    safe_directory(root / 'versions')
    safe_directory(version)
    safe_file(version / 'manifest.json')
    record = json.loads((version / 'manifest.json').read_text())
    if record['component'] != component or record['release'] != target.split('/')[1]:
        raise ComponentError()
    for name, expected in record['files'].items():
        if not re.fullmatch(r'[A-Za-z0-9_.-]+', name):
            raise ComponentError()
        safe_file(version / name, 100 * 1024 * 1024)
        if digest(version / name) != expected:
            raise ComponentError()
    if not set(names(component)) <= set(record['files']):
        raise ComponentError()
    return record


def external_paths(component):
    if component == 'trusttunnel':
        return [Path(p) for p in ('/opt/trusttunnel', '/etc/trusttunnel',
            '/etc/systemd/system/trusttunnel.service', '/lib/systemd/system/trusttunnel.service',
            '/usr/bin/trusttunnel_endpoint')]
    return [Path(p) for p in ('/usr/bin/awg', '/usr/bin/amneziawg-go', '/usr/bin/awg-quick',
        '/opt/amnezia', '/etc/amnezia', '/etc/amneziawg', '/sys/module/amneziawg',
        '/etc/systemd/system/awg-quick@.service', '/lib/systemd/system/awg-quick@.service')]


def same_release(component, record, release):
    """The installed release is the planned one. A version the app chose before
    it was pinned has another release hash but the same upstream programs: it
    is current, not an update to the same version."""
    if record['release'] == release_hash(component, release):
        return True
    pinned = {}
    for archive in release['archives'].values():
        pinned.update(archive.get('files', {}))
    files = record.get('files') or {}
    return (record.get('version') == release['version']
            and record.get('toolsVersion') == release.get('toolsVersion')
            and all(name in pinned and files.get(name) == pinned[name] for name in names(component)))


def component_plan(component, payload=None):
    if component not in RELEASES:
        raise ComponentError('component_incompatible')
    release = release_for(component, payload)
    record, conflict = None, False
    try:
        record = installed(component)
    except (ValueError, KeyError, TypeError, OSError, ComponentError, PanelError):
        conflict = True
    paths = external_paths(component) + [BIN / name for name in programs(component)]
    unit = UNITS / unit_name(component)
    if unit.exists() or unit.is_symlink():
        try:
            safe_file(unit)
            conflict |= unit.read_bytes() != unit_source(component) or record is None
        except (OSError, ValueError, PanelError):
            conflict = True
    observed = {str(p): snapshot(p) for p in paths}
    for path in paths:
        value = observed[str(path)]
        own_link = path in [BIN / name for name in programs(component)] and value == ['link', str(BASE / component / 'current' / path.name)]
        if value is not None and not own_link:
            conflict = True
    containers = []
    if shutil.which('docker'):
        result = sysutil_run(['docker', 'ps', '-a', '--format', '{{.Image}} {{.Names}}'], timeout=20)
        if result.returncode:
            conflict = True
        else:
            containers = sorted(line for line in result.stdout.decode().splitlines()
                if any(n in line.lower() for n in ('trusttunnel',) if component == 'trusttunnel')
                or component == 'amneziawg' and any(n in line.lower() for n in ('amnezia', 'amneziawg', 'awg')))
            conflict |= bool(containers)
    missing = []
    distro = dict(line.split('=', 1) for line in Path('/etc/os-release').read_text().splitlines() if '=' in line)
    if distro.get('ID', '').strip('"') != 'ubuntu' or platform.machine() != 'x86_64':
        missing.append('ubuntu_x64')
    if not Path('/etc/ssl/certs/ca-certificates.crt').exists():
        missing.append('ca_certificates')
    if component == 'amneziawg' and not Path('/dev/net/tun').exists():
        missing.append('tun')
    required = (2000 if component == 'amneziawg' else 150) * 1024 * 1024
    if min(shutil.disk_usage('/usr/local').free, shutil.disk_usage('/var/lib').free) < required:
        missing.append('disk_space')
    state = ('conflict' if conflict else 'missing' if record is None
             else 'current' if same_release(component, record, release) else 'update')
    # Never downgrade or cross an unknown generation with a generic updater.
    if state == 'update':
        try:
            have, want = version_key(record['version']), version_key(release['version'])
        except (KeyError, TypeError, ValueError):
            have = want = None
        if have is None or have[0] != want[0] or have > want:
            state = 'incompatible'
    if state == 'update' and component == 'amneziawg' and (
            not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', record.get('toolsVersion') or '')
            or record['toolsVersion'].split('.')[0] != release['toolsVersion'].split('.')[0]
            or tuple(map(int, record['toolsVersion'].split('.'))) > tuple(map(int, release['toolsVersion'].split('.')))):
        state = 'incompatible'
    data = dict(component=component, state=state, supported=not missing,
        prerequisites=missing, version=release['version'], toolsVersion=release.get('toolsVersion'),
        installedVersion=record['version'] if record else None, release=release_hash(component, release),
        chosen=bool(release.get('chosen')),
        archives=release['archives'], previous=record, paths=observed, containers=containers,
        activeUnits=active_units(component), unit=snapshot(unit), config=config_snapshot(component))
    data['fingerprint'] = hashlib.sha256(encode(data)).hexdigest()
    return data


def cache_root(directory):
    """Releases a component_prepare job downloaded, built and checked."""
    return Path(directory) / 'component-cache'


def cache_entry(directory, component, release):
    return cache_root(directory) / component / release_hash(component, release)


def cached_files(directory, component, release):
    """{file: sha256} of an intact prepared copy of exactly this release (its
    commit and archive digests) built on this machine, else None."""
    entry = cache_entry(directory, component, release)
    try:
        if entry.is_symlink() or not entry.is_dir():
            return None
        for path in (cache_root(directory), entry.parent, entry):
            safe_directory(path)
        safe_file(entry / 'manifest.json')
        record = json.loads((entry / 'manifest.json').read_text())
        files = record['files']
        if (record['component'] != component or record['release'] != entry.name
                or record['machine'] != platform.machine() or not isinstance(files, dict)
                or len(files) > CACHE_FILES or not set(names(component)) <= set(files)):
            return None
        for name, expected in files.items():
            if not re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]*', name):
                return None
            safe_file(entry / name, 100 * 1024 * 1024)
            if digest(entry / name) != expected:
                return None
        return files
    except (OSError, ValueError, KeyError, TypeError, AttributeError, ComponentError, PanelError):
        return None


def publish_cache(directory, component, release, output, job_id):
    """The checked build of this release becomes the one prepared copy of the
    component (an older prepared release would never be installed now)."""
    root = cache_root(directory)
    folder = root / component
    for path in (root, folder):
        path.mkdir(mode=0o700, exist_ok=True)
        safe_directory(path)
    entry = folder / release_hash(component, release)
    staging = folder / ('.' + job_id)
    if staging.is_dir() and not staging.is_symlink():
        shutil.rmtree(str(staging))
    staging.mkdir(mode=0o700)
    files = {}
    for path in sorted(output.iterdir()):
        safe_file(path, 100 * 1024 * 1024)
        atomic_copy(path, staging / path.name, 0o700)
        files[path.name] = digest(staging / path.name)
    if len(files) > CACHE_FILES:
        raise ComponentError('component_archive_invalid')
    atomic_file(staging / 'manifest.json', encode(dict(component=component, release=entry.name,
        machine=platform.machine(), files=files, created=time.time())))
    sync_directory(staging)
    if entry.is_dir() and not entry.is_symlink():
        shutil.rmtree(str(entry))  # A damaged earlier copy of the same release.
    os.rename(str(staging), str(entry))
    for other in folder.iterdir():
        if other.name != entry.name and not other.name.startswith('.'):
            remove_tree(other)
    sync_directory(folder)


def remove_tree(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(str(path), ignore_errors=True)
    else:
        path.unlink(missing_ok=True)


def sweep_cache(store, now=None):
    """Prepared releases go once installed (and no confirmation window may
    still roll back to a retry), after CACHE_SECONDS unused, or when they are
    not readable; a crashed job's staging copy goes once no job runs."""
    root = cache_root(store.directory)
    if root.is_symlink() or not root.is_dir():
        return
    safe_directory(root)
    now = time.time() if now is None else now
    running = {r[0] for r in store.db.execute("SELECT id FROM jobs WHERE status IN ('planned','running')")}
    from component_upgrade import window_open
    windows = any(window_open(store.directory, p.parent.name[len('upgrade-'):])
                  for p in Path(store.directory).glob('upgrade-*/deadman.json'))
    for folder in root.iterdir():
        if folder.name not in RELEASES or folder.is_symlink() or not folder.is_dir():
            remove_tree(folder)
            continue
        try:
            current = (installed(folder.name) or {}).get('release')
        except (OSError, ValueError, KeyError, TypeError, ComponentError, PanelError):
            current = None
        for entry in folder.iterdir():
            if entry.name.startswith('.'):
                stale = entry.name[1:] not in running
            else:
                try:
                    created = float(json.loads((entry / 'manifest.json').read_text())['created'])
                except (OSError, ValueError, KeyError, TypeError):
                    created = 0
                stale = created < now - CACHE_SECONDS or entry.name == current and not windows
            if stale:
                remove_tree(entry)


def extract(archive, destination, kind, maximum=600 * 1024 * 1024):
    """No links/devices/traversal/duplicate entries, including on Python 3.8."""
    destination.mkdir(mode=0o700, exist_ok=True)
    seen, total = set(), 0
    source = zipfile.ZipFile(archive) if kind == 'zip' else tarfile.open(archive, 'r:gz')
    try:
        entries = source.infolist() if kind == 'zip' else source.getmembers()
        if len(entries) > 30000:
            raise ComponentError('component_checksum_failed')
        for item in entries:
            name = item.filename if kind == 'zip' else item.name
            path = PurePosixPath(name)
            size = item.file_size if kind == 'zip' else item.size
            directory = item.is_dir() if kind == 'zip' else item.isdir()
            regular = not stat.S_ISLNK(item.external_attr >> 16) if kind == 'zip' else item.isfile() or directory
            total += size
            if path.is_absolute() or '..' in path.parts or '\\' in name or name in seen or not regular or total > maximum:
                raise ComponentError('component_checksum_failed')
            seen.add(name)
            target = destination.joinpath(*path.parts)
            target.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
            if directory:
                target.mkdir(mode=0o700, exist_ok=True)
            else:
                if target.is_symlink():
                    raise ComponentError()
                with (source.open(item) if kind == 'zip' else source.extractfile(item)) as src, target.open('wb') as dst:
                    shutil.copyfileobj(src, dst)
                target.chmod(0o755 if kind != 'zip' and item.mode & 0o111 else 0o600)
    finally:
        source.close()


class ComponentInstaller:
    def __init__(self, store, request):
        self.store, self.request = store, request
        self.component = request['component']
        self.payload = request.get('payload') or None
        self.release = release_for(self.component, self.payload)
        self.directory = store.directory / ('component-' + request['id'])
        self.root = BASE / self.component

    def checkpoint(self, number, code):
        with self.store.db:
            self.store.checkpoint(self.request['id'], number, code, STEPS)

    def device_checks(self):
        """(upgrade_checks, subject) when the device checks this update, else
        None. Imported here only: the plan inspector loads this module alone."""
        _, check = split_payload(self.payload)
        if check is None:
            return None
        import upgrade_checks
        subject = upgrade_checks.subject(self.request)
        return (upgrade_checks, subject) if upgrade_checks.checked(subject) else None

    def cancelled(self):
        return bool(self.store.db.execute('SELECT cancel FROM jobs WHERE id=?', (self.request['id'],)).fetchone()[0])

    def download(self, name, artifact):
        try:
            return fetch_pinned(artifact['url'], self.directory / (name + '.archive'),
                                artifact['bytes'], artifact['sha256'], self.cancelled)
        except DownloadError as error:
            raise ComponentError({'cancelled': 'cancelled', 'checksum': 'component_checksum_failed'}.get(
                error.reason, 'component_download_failed')) from None

    def from_cache(self):
        """Take the programs a component_prepare job built for this release:
        the build step then only checks them (`--version`). A checked update
        spends seconds here, not its leases on up to 20 minutes of Go build."""
        files = cached_files(self.store.directory, self.component, self.release)
        if files is None:
            return False
        entry = cache_entry(self.store.directory, self.component, self.release)
        output = self.directory / 'output'
        output.mkdir(mode=0o700, exist_ok=True)
        for name, expected in files.items():
            atomic_copy(entry / name, output / name, 0o700)
            if digest(output / name) != expected:
                raise ComponentError('component_checksum_failed')
        atomic_file(self.directory / '.build_prepared', b'ok')
        return True

    def verify(self, directory):
        for name, expected in (('trusttunnel_endpoint', self.release['version']),) if self.component == 'trusttunnel' else (
                ('amneziawg-go', self.release['version']), ('awg', self.release['toolsVersion'])):
            result = run([str(directory / name), '--version'], timeout=20)
            if result.returncode or expected not in result.stdout.decode(errors='replace'):
                raise ComponentError('component_check_failed')

    def build(self):
        output = self.directory / 'output'
        prepared = self.directory / '.build_prepared'
        if not prepared.exists():
            output.mkdir(mode=0o700, exist_ok=True)
            for name, artifact in self.release['archives'].items():
                extract(self.directory / (name + '.archive'), self.directory / name, 'zip' if name == 'tools' else 'tar')
                for filename, expected in artifact.get('files', {}).items():
                    matches = list((self.directory / name).glob('*/' + filename))
                    if len(matches) != 1 or digest(matches[0]) != expected:
                        raise ComponentError('component_checksum_failed')
                    shutil.copyfile(matches[0], output / filename)
                if self.release.get('chosen') and self.component == 'trusttunnel' and name == 'endpoint':
                    # The archive digest already matched; a missing or
                    # ambiguous program is a layout this runner cannot use.
                    for filename in programs(self.component):
                        matches = [m for m in (self.directory / name).rglob(filename) if m.is_file() and not m.is_symlink()]
                        if len(matches) > 1 or not matches and filename in names(self.component):
                            raise ComponentError('component_archive_invalid')
                        if matches:
                            shutil.copyfile(matches[0], output / filename)
            if self.component == 'amneziawg':
                source = self.directory / 'source' / ('amneziawg-go-' + self.release['commit'])
                (source / 'version.go').write_text('package main\nconst Version = "v' + self.release['version'] + '"\n')
            atomic_file(prepared, b'ok')

        if self.component == 'amneziawg':
            source = self.directory / 'source' / ('amneziawg-go-' + self.release['commit'])
            target_bin = output / 'amneziawg-go'
            state_file = self.directory / 'build_pid.json'
            job_id = self.request['id']

            if job_id not in BUILD_PROCESSES:
                if state_file.exists():
                    try:
                        info = json.loads(state_file.read_text())
                    except (OSError, ValueError):
                        info = {}
                    pid = info.get('pid') if isinstance(info, dict) else None
                    if same_process(pid, info.get('identity') if isinstance(info, dict) else None):
                        if self.cancelled() or time.time() > info.get('deadline', 0):
                            try:
                                os.killpg(pid, signal.SIGTERM)
                            except OSError:
                                pass
                            state_file.unlink(missing_ok=True)
                            raise ComponentError('cancelled' if self.cancelled() else 'component_build_failed')
                        return False
                    # The build ended while no worker watched it (restart or
                    # reboot), or the PID now names another process. Its exit
                    # status is unknown: discard its output, build again.
                    state_file.unlink(missing_ok=True)
                    target_bin.unlink(missing_ok=True)
                if not target_bin.is_file():
                    env = dict(PATH='/usr/bin:/bin', HOME=str(self.directory), CGO_ENABLED='0', GOOS='linux', GOARCH='amd64',
                        GOTOOLCHAIN='local', GOPROXY='https://proxy.golang.org', GOSUMDB='sum.golang.org',
                        GOCACHE=str(self.directory / 'go-cache'), GOPATH=str(self.directory / 'go-path'), GOMAXPROCS='2')
                    # No make/generate hooks; -mod=readonly preserves the upstream sums.
                    process = subprocess.Popen([str(self.directory / 'go/go/bin/go'), 'build', '-mod=readonly', '-trimpath',
                        '-buildvcs=false', '-o', str(target_bin), '.'], cwd=source, env=env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                    deadline = time.time() + 1200
                    BUILD_PROCESSES[job_id] = (process, deadline)
                    atomic_file(state_file, json.dumps(dict(pid=process.pid, deadline=deadline,
                        identity=process_identity(process.pid))).encode())
                    return False
            else:
                process, deadline = BUILD_PROCESSES[job_id]
                if self.cancelled() or time.time() > deadline:
                    try:
                        os.killpg(process.pid, signal.SIGTERM)
                        try:
                            process.wait(timeout=2)
                        except subprocess.TimeoutExpired:
                            os.killpg(process.pid, signal.SIGKILL)
                            process.wait(timeout=10)
                    except (OSError, subprocess.SubprocessError):
                        pass
                    BUILD_PROCESSES.pop(job_id, None)
                    state_file.unlink(missing_ok=True)
                    raise ComponentError('cancelled' if self.cancelled() else 'component_build_failed')

                ret = process.poll()
                if ret is None:
                    return False

                BUILD_PROCESSES.pop(job_id, None)
                state_file.unlink(missing_ok=True)
                if ret != 0:
                    raise ComponentError('component_build_failed')

        for name in programs(self.component):
            if name in names(self.component) or (output / name).is_file():
                (output / name).chmod(0o755)
        self.verify(output)
        for path in output.iterdir():
            with path.open('rb') as stream:
                os.fsync(stream.fileno())
        sync_directory(output)
        return True

    def link_programs(self, files):
        """Public links to the programs of the current version. A program the
        release does not ship gets no new link; an existing link of ours stays,
        so a rollback to a version that has it works again."""
        for name in programs(self.component):
            if name not in names(self.component) and name not in files:
                continue
            link = BIN / name
            expected = str(self.root / 'current' / name)
            if link.exists() or link.is_symlink():
                if not link.is_symlink() or os.readlink(link) != expected:
                    raise ComponentError()
            else:
                os.symlink(expected, link)
        sync_directory(BIN)

    def step(self, number):
        if number == 0:
            plan = component_plan(self.component, self.payload)
            if plan['fingerprint'] != self.request['fingerprint'] or plan['state'] not in ('missing', 'update'):
                raise ComponentError()
            if not plan['supported']:
                raise ComponentError('component_prerequisites')
            checks = self.device_checks()
            if checks:
                from component_upgrade import settle_other_windows
                checks[0].before_upgrade(self.store, self.request, checks[1])
                settle_other_windows(self.store, self.request['id'])
            self.directory.mkdir(mode=0o700, exist_ok=True)
            atomic_file(self.directory / 'plan.json', encode(plan))
            self.checkpoint(1, 'component_prepared')
            return True
        safe_directory(self.directory)
        safe_file(self.directory / 'plan.json')
        plan = json.loads((self.directory / 'plan.json').read_text())
        if plan['fingerprint'] != self.request['fingerprint']:
            raise ComponentError()
        if number == 1:
            if not self.from_cache():
                for name, artifact in self.release['archives'].items():
                    self.download(name, artifact)
            self.checkpoint(2, 'component_downloaded')
            return True
        elif number == 2:
            if not self.build():
                return False
            self.checkpoint(3, 'component_built')
            return True
        elif number == 3:
            # Revalidate before the first public effect. An interrupted staging
            # directory is private; the published pointer is still unchanged.
            if component_plan(self.component, self.payload)['fingerprint'] != plan['fingerprint']:
                raise ComponentError()
            checks = self.device_checks()
            if checks:
                # No switch the device's leases could not outlive.
                checks[0].before_switch(self.store, checks[1])
            backup = self.directory / 'config-backup'
            backup.mkdir(mode=0o700, exist_ok=True)
            for name, entry in plan['config'].items():
                if entry[0] == 'file':
                    dest = backup / name
                    dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                    atomic_copy(CONFIG / self.component / name, dest)
            for directory in (BASE, self.root, self.root / 'versions'):
                directory.mkdir(mode=0o755, exist_ok=True)
                safe_directory(directory)
            target = self.root / 'versions' / release_hash(self.component, self.release)
            staging = self.root / 'versions' / ('.' + self.request['id'])
            staging.mkdir(mode=0o755, exist_ok=True)
            hashes = {}
            for file in (self.directory / 'output').iterdir():
                safe_file(file, 100 * 1024 * 1024)
                atomic_copy(file, staging / file.name, 0o755 if file.name in programs(self.component) else 0o644)
                hashes[file.name] = digest(file)
            record = dict(component=self.component, version=self.release['version'],
                toolsVersion=self.release.get('toolsVersion'), release=release_hash(self.component, self.release), files=hashes)
            atomic_file(staging / 'manifest.json', encode(record), 0o644)
            if not (self.directory / 'probe-before.json').exists():
                atomic_file(self.directory / 'probe-before.json', encode(self.probe()))
            atomic_file(self.directory / 'target.json', encode(record))
            if not target.exists():
                os.rename(staging, target)
                sync_directory(target.parent)
            elif staging.exists():
                # The same immutable release is already published.
                shutil.rmtree(str(staging))
            if (target / 'manifest.json').read_bytes() != encode(record):
                raise ComponentError()
            self.checkpoint(4, 'component_staged')
            return True
        elif number == 4:
            safe_file(self.directory / 'target.json')
            target = json.loads((self.directory / 'target.json').read_text())
            current = installed(self.component)
            if current not in (plan['previous'], target):
                raise ComponentError()
            if active_units(self.component) != plan['activeUnits']:
                raise ComponentError()
            if config_snapshot(self.component) != plan['config']:
                raise ComponentError()
            # Check all public paths before the pointer change, and tolerate
            # only this operation's exact links when resuming after a crash.
            for path, before in plan['paths'].items():
                now = snapshot(Path(path))
                own = ['link', str(self.root / 'current' / Path(path).name)]
                if now != before and not (Path(path).parent == BIN and now == own):
                    raise ComponentError()
            unit = UNITS / unit_name(self.component)
            if snapshot(unit) != plan['unit']:
                safe_file(unit)
                if unit.read_bytes() != unit_source(self.component):
                    raise ComponentError()
            # Configurations and keys are untouched. The previous complete
            # immutable directory plus this journal is the software backup.
            pointer = self.root / 'current'
            temp = self.root / '.current-next'
            if temp.is_symlink():
                temp.unlink()
            os.symlink('versions/' + release_hash(self.component, self.release), temp)
            os.replace(temp, pointer)
            sync_directory(self.root)
            self.link_programs(target['files'])
            CONFIG.mkdir(mode=0o700, exist_ok=True)
            safe_directory(CONFIG)
            (CONFIG / self.component).mkdir(mode=0o700, exist_ok=True)
            atomic_file(unit, unit_source(self.component), 0o644)
            sysutil_run(['/usr/bin/systemctl', 'daemon-reload'], check=True, timeout=30, capture=False, stderr=False)
            self.checkpoint(5, 'component_switched')
            return True
        elif number == 5:
            record = installed(self.component)
            if record != json.loads((self.directory / 'target.json').read_text()):
                raise ComponentError()
            checks = self.device_checks()
            from component_upgrade import ComponentUpgradeError, arm_deadman, window_record
            if checks and window_record(self.store.directory, self.request['id']):
                # Armed before a crash: the window (or recover_deadmen) owns it now.
                return self.checked()
            try:
                self.verify(self.root / 'current')
                for unit in plan['activeUnits']:
                    sysutil_run(['/usr/bin/systemctl', 'restart', unit], check=True, timeout=90, capture=False, stderr=False)
                    sysutil_run(['/usr/bin/systemctl', 'is-active', '--quiet', unit], check=True, timeout=20)
                # With leases the traffic wait and the device's window share their time.
                self.connections_kept(checks[0].readiness_budget(self.store, checks[1]) if checks else None)
                if checks:
                    seconds = checks[0].window(self.store, self.request, checks[1])
                    arm_deadman(self.store, self.request, seconds, checked=True)
            except (ComponentError, ComponentUpgradeError, OSError, subprocess.SubprocessError) as error:
                if isinstance(error, ComponentUpgradeError):
                    cause = error.code
                elif isinstance(error, ComponentError) and error.code == 'upgrade_connectivity_failed':
                    cause = error.code
                else:
                    cause = 'component_check_failed'
                with self.store.db:
                    self.store.event(self.request['id'], cause, 5, STEPS)
                if plan['previous'] and self.restore_previous(plan):
                    self.close_window()
                    raise ComponentError('upgrade_rolled_back')
                raise
            return self.checked()

    def close_window(self):
        """A window armed before the failure (its timer never started)."""
        from component_upgrade import close_window, upgrade_lock, window_record
        if window_record(self.store.directory, self.request['id']):
            with upgrade_lock(self.store.directory, timeout=600):
                close_window(self.store.directory, self.request['id'])

    def checked(self):
        """Step 5 done; a checked update now waits for the device's checks
        (the same event as a checked component_upgrade_apply)."""
        with self.store.db:
            self.store.checkpoint(self.request['id'], 6, 'component_checked', STEPS)
            if self.device_checks():
                self.store.event(self.request['id'], 'upgrade_awaiting_checks', 6, STEPS)
        return True

    def probe(self):
        """Real connectivity of what this component serves ({} when unknown)."""
        try:
            from component_upgrade import probe_component
            return probe_component(self.component)
        except Exception:
            return {}

    def connections_kept(self, budget=None):
        """Endpoints/interfaces that worked before the switch work after it,
        within 30 s (less when the device's leases leave less)."""
        try:
            before = json.loads((self.directory / 'probe-before.json').read_text())
        except (OSError, ValueError):
            return
        if not any(before.values()):
            return
        deadline = time.monotonic() + (30 if budget is None else max(0, min(30, budget)))
        while True:
            after = self.probe()
            if not [k for k, ok in before.items() if ok and not after.get(k)]:
                return
            if time.monotonic() > deadline:
                raise ComponentError('upgrade_connectivity_failed')
            time.sleep(3)

    def restore_previous(self, plan, restart=True):
        """Point back to the previous immutable version and restart its units.

        False when there is no previous version to go back to. A unit that
        does not restart and become active again is not a clean rollback:
        ComponentError('upgrade_rollback_failed'), and target.json stays."""
        previous = self.root / 'versions' / plan['previous']['release']
        if not (previous / 'manifest.json').is_file():
            return False
        temp = self.root / '.current-next'
        if temp.is_symlink():
            temp.unlink()
        os.symlink('versions/' + plan['previous']['release'], temp)
        os.replace(temp, self.root / 'current')
        sync_directory(self.root)
        running = True
        for unit in plan['activeUnits'] if restart else ():
            try:
                sysutil_run(['/usr/bin/systemctl', 'restart', unit], check=True, timeout=90, capture=False, stderr=False)
                sysutil_run(['/usr/bin/systemctl', 'is-active', '--quiet', unit], check=True, timeout=20)
            except (OSError, subprocess.SubprocessError):
                running = False
        if not running:
            raise ComponentError('upgrade_rollback_failed')
        # Nothing of this operation remains public: the job ends as failed.
        (self.directory / 'target.json').unlink(missing_ok=True)
        return True

    def window_rollback(self):
        """The confirmation window of a checked update ended without a
        commit: back to the previous version. Repeating it after a crash
        (pointer already back) restarts the previous version again; any other
        pointer, or no previous version, needs a person."""
        plan = json.loads((self.directory / 'plan.json').read_text())
        pointer = self.root / 'current'
        current = os.readlink(pointer) if pointer.is_symlink() else None
        expected = {'versions/' + plan['previous']['release']} if plan.get('previous') else set()
        target = self.directory / 'target.json'
        if target.is_file():
            expected.add('versions/' + json.loads(target.read_text())['release'])
        if not plan.get('previous') or current not in expected or not self.restore_previous(plan):
            raise ComponentError('upgrade_rollback_failed')

    def abort(self):
        job_id = self.request['id']
        proc_entry = BUILD_PROCESSES.pop(job_id, None)
        if proc_entry:
            process = proc_entry[0] if isinstance(proc_entry, tuple) else proc_entry
            try:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait(timeout=10)
            except (OSError, subprocess.SubprocessError):
                pass
        state_file = self.directory / 'build_pid.json'
        if state_file.exists():
            try:
                info = json.loads(state_file.read_text())
                if isinstance(info, dict) and same_process(info.get('pid'), info.get('identity')):
                    os.killpg(info['pid'], signal.SIGTERM)
            except (OSError, ValueError):
                pass
            state_file.unlink(missing_ok=True)
        # A private, unpublished staging copy never outlives its job.
        staging = self.root / 'versions' / ('.' + job_id)
        if staging.is_dir() and not staging.is_symlink():
            shutil.rmtree(str(staging), ignore_errors=True)
        if (self.directory / 'target.json').exists():
            self.switch_back()
            if not (self.directory / 'target.json').exists():
                self.close_window()
        # Staging/pointer change may have completed without its checkpoint.
        return 'partially_applied' if (self.directory / 'target.json').exists() else 'cancelled'

    def switch_back(self):
        """Undo this job's pointer switch after a failure or cancel from step 4 on.

        Only when the pointer is exactly this job's target and the previous
        version is still complete; its units restart only from step 5 on (the
        new binary may have been started). Any doubt keeps target.json, so the
        job ends partially applied; a repeated call changes nothing."""
        try:
            plan = json.loads((self.directory / 'plan.json').read_text())
            target = json.loads((self.directory / 'target.json').read_text())
            pointer = self.root / 'current'
            if not plan.get('previous') or not pointer.is_symlink() or os.readlink(pointer) != 'versions/' + target['release']:
                return
            row = self.store.db.execute('SELECT checkpoint FROM jobs WHERE id=?', (self.request['id'],)).fetchone()
            self.restore_previous(plan, restart=row is not None and row[0] >= 5)
        except (ComponentError, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            sys.stderr.write(f'[runner] component switch back failed: {type(error).__name__}\n')


class ComponentPreparer(ComponentInstaller):
    """component_prepare: download, build and check a release into the cache
    (cache_root) without any effect on the server. The app runs it before it
    opens the device's checks of an update, so the checked component_install
    finds the programs ready (from_cache) and fits the leases' time."""

    def __init__(self, store, request):
        super().__init__(store, request)
        self.directory = store.directory / ('component-prepare-' + request['id'])

    def checkpoint(self, number, code):
        with self.store.db:
            self.store.checkpoint(self.request['id'], number, code, PREPARE_STEPS)

    def device_checks(self):
        return None

    def step(self, number):
        if number == 0:
            plan = component_plan(self.component, self.payload)
            if plan['state'] not in ('missing', 'update'):
                raise ComponentError('component_incompatible' if plan['state'] == 'incompatible' else 'component_conflict')
            if not plan['supported']:
                raise ComponentError('component_prerequisites')
            if cached_files(self.store.directory, self.component, self.release) is not None:
                self.checkpoint(PREPARE_STEPS, 'component_built')  # Prepared before.
                return True
            self.directory.mkdir(mode=0o700, exist_ok=True)
            self.checkpoint(1, 'component_prepared')
            return True
        safe_directory(self.directory)
        if number == 1:
            for name, artifact in self.release['archives'].items():
                self.download(name, artifact)
            self.checkpoint(2, 'component_downloaded')
            return True
        if not self.build():
            return False
        publish_cache(self.store.directory, self.component, self.release, self.directory / 'output', self.request['id'])
        self.checkpoint(PREPARE_STEPS, 'component_built')
        return True


def _job_records(store, component):
    """[(status, created, plan or None, target or None, id)] of this component's installs."""
    records = []
    for row in store.db.execute("SELECT id, request, status, created FROM jobs WHERE request LIKE ?",
                                ('%"kind":"component_install"%',)).fetchall():
        request = json.loads(row['request'])
        if request.get('kind') != 'component_install' or request.get('component') != component:
            continue
        work = store.directory / ('component-' + row['id'])
        found = []
        for name in ('plan.json', 'target.json'):
            path = work / name
            if path.is_symlink() or not path.is_file():
                found.append(None)
                continue
            safe_file(path)
            found.append(json.loads(path.read_text()))
        records.append((row['status'], row['created'], found[0], found[1], row['id']))
    return records


def prune_versions(store, component):
    """Keep the current version, the one it replaced (the software backup a
    rollback returns to) and any an unfinished or partly applied install may
    still switch to or back to. Each update used to leave every older version
    behind for good. Without the record of the install that published the
    current version nothing is removed."""
    root = BASE / component
    versions = root / 'versions'
    pointer = root / 'current'
    if not pointer.is_symlink() or versions.is_symlink() or not versions.is_dir():
        return
    target = os.readlink(pointer)
    if not re.fullmatch(r'versions/[a-f0-9]{64}', target):
        return
    safe_directory(root)
    safe_directory(versions)
    current = target.split('/', 1)[1]
    keep, staging, installer = {current}, set(), None
    for status, created, plan, record, job_id in _job_records(store, component):
        releases = {(plan or {}).get('previous') and plan['previous'].get('release'), (record or {}).get('release')}
        if status == 'succeeded':
            if record is not None and record.get('release') == current and (installer is None or created > installer[0]):
                installer = (created, plan)
        elif status not in ('cancelled', 'failed') or status == 'failed' and record is not None:
            keep |= releases
            staging.add('.' + job_id)
    if installer is None or installer[1] is None:
        return
    previous = installer[1].get('previous')
    if previous:
        keep.add(previous.get('release'))
    for entry in versions.iterdir():
        if entry.is_symlink() or not entry.is_dir():
            continue
        stale = (re.fullmatch(r'[a-f0-9]{64}', entry.name) and entry.name not in keep
                 or re.fullmatch(r'\.[a-f0-9]{32}', entry.name) and entry.name not in staging)
        if stale:
            shutil.rmtree(str(entry), ignore_errors=True)
    sync_directory(versions)


def sweep_versions(store):
    for component in RELEASES:
        prune_versions(store, component)
