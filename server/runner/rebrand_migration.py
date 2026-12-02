"""One-off move of a server from the product's old name to TunHub.

rebrand-legacy: the installer of the first TunHub runner calls migrate() while
the old worker is stopped. Every step is repeatable and keys off the old name
still being present, so an interrupted install is simply run again. Removed in
stage D of docs/rebrand-tunhub.md together with the other transition code.

The new code is the old code with the name replaced, so the server state is
the old state with the same replacement, except for values derived from a
name (the TrustTunnel metrics address) and the stored SHA-256 of every file
whose content changes: both are remapped here."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import sqlite3
import stat
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))

OLD = 'antirkn'  # rebrand-legacy
# Only the names the runner itself makes. User data (an XHTTP path, a
# certificate of one's own, a username) keeps whatever it says.
STEMS = ('runner', 'components', 'certificates', 'certificate-removed-', 'awg', 'tt', 'trusttunnel',
         'client-egress', 'x-ui-bootstrap', 'relay-direct', 'probe-', 'ssh-', 'harden', 'sshd', 'tmp',
         'apt-', 'reboot-', 'xray-', 'upgrade-', 'owner', 'versions', 'webpath')
PAIRS = tuple((('%s-%s' % (OLD, stem)).encode(), ('tunhub-' + stem).encode()) for stem in STEMS) + tuple(
    (old.replace('@', OLD).encode(), new.encode()) for old, new in (
        ('99-@-', '99-tunhub-'), ('x-ui-@-', 'x-ui-tunhub-'), ('.@_backup', '.tunhub_backup'),
        ('_@_no_clients', '_tunhub_no_clients'), ('ANTIRKN_EGRESS', 'TUNHUB_EGRESS'),  # rebrand-legacy
        ('AntiRKN:', 'TunHub:'), ('AntiRKN SSH ', 'TunHub SSH '),  # rebrand-legacy
        ('Description=AntiRKN ', 'Description=TunHub '), ('# AntiRKN SSH access policy', '# TunHub SSH access policy')))  # rebrand-legacy
UNITS = Path('/etc/systemd/system')
LEGACY_LIB = Path('/usr/local/lib/' + OLD + '-runner')
LEGACY_UNIT = OLD + '-runner.service'
STATE = Path('/var/lib/tunhub-runner')
PLAN = LEGACY_LIB / 'rebrand-plan.json'
RENAMED = tuple((Path(p.format(OLD)), Path(p.format('tunhub'))) for p in (
    '/var/lib/{}-runner', '/etc/{}-runner', '/etc/{}-components', '/usr/local/lib/{}-components', '/etc/{}-certificates'))
TREES = tuple(new for _, new in RENAMED)
# Directories whose own entries (not subdirectories) may carry the old name.
JAILS = Path('/etc/fail2ban/jail.d')
FLAT = (UNITS, UNITS / 'ssh.socket.d', Path('/etc/sudoers.d'), Path('/etc/x-ui'), Path('/usr/local/x-ui'), JAILS,
        Path('/etc'), Path('/usr/local/bin'), Path('/usr/local/lib'))
# Directories whose own entries (and *.d drop-ins) may name it in their content.
CONTENT = (UNITS, UNITS / 'ssh.socket.d', Path('/etc/x-ui'), Path('/usr/local/x-ui'), JAILS, Path('/usr/local/bin'))
FILES = (Path('/etc/ssh/sshd_config'),)
UFW_RULES = (Path('/etc/ufw/user.rules'), Path('/etc/ufw/user6.rules'))
RUNNER_PATH = re.compile(rb'/usr/local/lib/' + OLD.encode() + rb'-runner/v[0-9]{1,6}/')
HEX = re.compile(r'[0-9a-f]{64}')


def has_old(value):
    value = value.encode() if isinstance(value, str) else value
    return any(old in value for old, _ in PAIRS)


def any_old(value):
    """The old name in any form: only for the final check and the firewall."""
    return OLD in value.lower()


def rename_text(value):
    raw = value.encode() if isinstance(value, str) else value
    for old, new in PAIRS:
        raw = raw.replace(old, new)
    return raw.decode() if isinstance(value, str) else raw


def run(argv, check=True, timeout=120, input=None):
    from sysutil import run as bounded
    return bounded(argv, check=check, timeout=timeout, input=input, error=OSError('rebrand_command'))


def systemctl(*args, check=True):
    return run(['/usr/bin/systemctl', *args], check=check)


class Migration:
    def __init__(self, version):
        self.version = version.encode()
        self.hashes = {}   # sha256 before -> after, of every rewritten file
        self.extra = []    # name-derived byte pairs (metrics addresses)

    # Units ---------------------------------------------------------------
    def plan(self):
        """Old units that run or are enabled, recorded before the first stop."""
        if PLAN.is_file():
            return json.loads(PLAN.read_text())
        listed = systemctl('list-units', '--all', '--plain', '--no-legend', '--no-pager', OLD + '-*').stdout.decode()
        active = sorted(parts[0] for parts in (line.split() for line in listed.splitlines())
                        if len(parts) >= 3 and parts[2] in ('active', 'activating', 'reloading')
                        and parts[0] != LEGACY_UNIT)
        enabled = sorted(link.name for wants in UNITS.glob('*.wants') for link in wants.iterdir()
                         if link.name.startswith(OLD + '-') and link.name != LEGACY_UNIT)
        plan = dict(active=active, enabled=sorted(set(enabled)))
        from panel import atomic_file
        atomic_file(PLAN, json.dumps(plan).encode())
        return plan

    def stop(self, plan):
        # Old hooks (AWG PostDown, ...) still find the old paths here.
        for unit in sorted(plan['active'], key=lambda u: not u.endswith('.timer')):
            systemctl('stop', unit, check=False)
        # The template instances leave their slices (system-<old>\x2dawg.slice).
        slices = systemctl('list-units', '--all', '--plain', '--no-legend', '--no-pager', '--type=slice').stdout.decode()
        for line in slices.splitlines():
            if line.split() and any_old(line.split()[0]):
                systemctl('stop', line.split()[0], check=False)
        for unit in plan['enabled']:
            if (UNITS / unit).exists() or (UNITS / re.sub(r'@[^.]*\.', '@.', unit)).exists():
                systemctl('disable', unit, check=False)
        for wants in UNITS.glob('*.wants'):
            for link in wants.iterdir():
                if link.name.startswith(OLD + '-') and link.name != LEGACY_UNIT and link.is_symlink():
                    link.unlink()

    def start(self, plan):
        systemctl('daemon-reload')
        failed = []
        for unit in plan['enabled']:
            if systemctl('enable', rename_text(unit), check=False).returncode:
                failed.append(rename_text(unit))
        for unit in sorted(plan['active'], key=lambda u: u.endswith('.timer')):
            if systemctl('start', rename_text(unit), check=False).returncode:
                failed.append(rename_text(unit))
        return failed

    # Names ---------------------------------------------------------------
    def rename(self, path):
        target = path.with_name(rename_text(path.name))
        if os.path.lexists(str(target)):
            raise OSError('rebrand_conflict')
        os.rename(str(path), str(target))
        return target

    def rename_all(self):
        for old, new in RENAMED:
            if old.exists() and not old.is_symlink():
                if new.exists():
                    raise OSError('rebrand_conflict')
                os.rename(str(old), str(new))
        for tree in TREES:
            if tree.is_dir() and not tree.is_symlink():
                for directory, dirs, files in os.walk(str(tree), topdown=False):
                    for name in dirs + files:
                        if has_old(name):
                            self.rename(Path(directory) / name)
        touched = set()
        for directory in FLAT:
            if not directory.is_dir():
                continue
            for entry in directory.iterdir():
                if has_old(entry.name) and entry != LEGACY_LIB and entry.name != LEGACY_UNIT:
                    touched.add(directory)
                    self.rename(entry)
        if Path('/etc/sudoers.d') in touched:
            run(['/usr/sbin/visudo', '-c'])
        if JAILS in touched:
            # The same jail under its new file name: fail2ban reads it again.
            systemctl('reload-or-restart', 'fail2ban.service', check=False)

    # Content -------------------------------------------------------------
    def candidates(self):
        """Files and links whose content or target may name the old product."""
        for tree in TREES:
            if tree.is_dir() and not tree.is_symlink():
                for directory, dirs, files in os.walk(str(tree)):
                    # Build trees of component jobs (sources, Go toolchain) name nothing.
                    dirs[:] = [d for d in dirs if not d.startswith('component-')]
                    for name in files + [d for d in dirs if os.path.islink(os.path.join(directory, d))]:
                        yield Path(directory) / name
        for directory in CONTENT:
            if directory.is_dir():
                for entry in directory.iterdir():
                    if entry.is_symlink() or entry.is_file():
                        yield entry
                    elif entry.is_dir() and entry.name.endswith('.d'):
                        yield from (p for p in entry.iterdir() if p.is_file() or p.is_symlink())
        yield from (p for p in FILES if p.is_file())

    def transform(self, data):
        data = RUNNER_PATH.sub(b'/usr/local/lib/tunhub-runner/' + self.version + b'/', data)
        for old, new in self.extra:
            data = data.replace(old, new)
        return rename_text(data)

    def rewrite(self, path, change):
        meta = path.lstat()
        if stat.S_ISLNK(meta.st_mode):
            target = os.readlink(str(path))
            if has_old(target):
                temporary = path.with_name('.' + path.name + '.tunhub-link')
                if os.path.lexists(str(temporary)):
                    os.unlink(str(temporary))
                os.symlink(rename_text(target), str(temporary))
                os.rename(str(temporary), str(path))
            return
        if not stat.S_ISREG(meta.st_mode) or meta.st_size > 8 * 1024 * 1024 or path.name.startswith('jobs.sqlite'):
            return
        data = path.read_bytes()
        if b'\0' in data:
            return
        after = change(data)
        if after != data:
            from sysutil import replace_preserving
            replace_preserving(path, after)
            self.hashes[hashlib.sha256(data).hexdigest()] = hashlib.sha256(after).hexdigest()

    def remap(self, data):
        text = data.decode('utf-8', 'surrogateescape')
        text = HEX.sub(lambda m: self.hashes.get(m.group(0), m.group(0)), text)
        return text.encode('utf-8', 'surrogateescape')

    def metrics(self, db):
        """The metrics address of a TrustTunnel endpoint hashes the name."""
        import traffic
        for (rid,) in db.execute('SELECT id FROM tt_resources'):
            old = hashlib.sha256((OLD + '-tt-metrics/' + rid).encode()).digest()
            old_host = '127.%d.%d.%d:' % (old[0], old[1], 1 + old[2] % 254)
            new_host = '%s:' % traffic.metrics_address(rid)[0]
            self.extra.append((('"' + old_host).encode(), ('"' + new_host).encode()))

    def database(self, db):
        tables = [r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")]
        with db:
            for table in tables:
                for column in [r[1] for r in db.execute('PRAGMA table_info("%s")' % table)]:
                    rows = db.execute('SELECT rowid, "%s" FROM "%s" WHERE typeof("%s")=\'text\'' % (column, table, column)).fetchall()
                    for rowid, value in rows:
                        after = self.remap(rename_text(value).encode()).decode('utf-8', 'surrogateescape')
                        if after != value:
                            db.execute('UPDATE "%s" SET "%s"=? WHERE rowid=?' % (table, column), (after, rowid))

    # 3x-ui ---------------------------------------------------------------
    def panel(self, db):
        """Inbound remarks, Xray template tags and the managed login, through
        the panel API the runner uses anyway (no restart of the panel)."""
        from panel import DATABASE, access_for
        from panel_api import PanelApi
        from panel_discovery import external_access
        accesses = []
        owner = DATABASE / '.tunhub-owner'
        if owner.is_file():
            panel_id = owner.read_text().strip()
            row = db.execute("SELECT request FROM jobs WHERE id=? AND status='succeeded'", (panel_id,)).fetchone()
            if row is not None:
                accesses.append((access_for(panel_id, json.loads(row[0])['port']), True))
        external = external_access()
        if external:
            accesses.append((external, False))
        for access, managed in accesses:
            api = PanelApi(access['port'], access.get('basePath', '/'), tls=access.get('tls', False),
                           certificate=access.get('certificate'), host=access.get('host', '127.0.0.1'))
            legacy = False
            try:
                api.login(access['username'], access['password'])
            except ValueError:
                if not managed:
                    raise
                api.login(OLD, access['password'])
                legacy = True
            self.inbounds(api)
            self.template(api)
            if legacy:
                api.call('/panel/api/setting/updateUser', dict(oldUsername=OLD, oldPassword=access['password'],
                         newUsername=access['username'], newPassword=access['password']))

    def inbounds(self, api):
        from vless import digest, normal, normalize_3xui_inbound
        for row in api.call('/panel/api/inbounds/list'):
            if not has_old(row.get('remark', '')):
                continue
            wanted = {k: v for k, v in row.items() if k != 'clientStats'}
            wanted['remark'] = rename_text(row['remark'])
            api.call('/panel/api/inbounds/update/%d' % row['id'], wanted)
            after = next(r for r in api.call('/panel/api/inbounds/list') if r['id'] == row['id'])
            if after.get('remark') != wanted['remark']:
                raise ValueError('panel_api_failed')
            for form in (normal, normalize_3xui_inbound):
                self.hashes[digest(form(row))] = digest(form(after))

    def template(self, api):
        from client_egress import read_template, write_template
        from panel_api import restart_xray
        template, test_url = read_template(api)
        raw = json.dumps(template)
        if has_old(raw):
            write_template(api, json.loads(rename_text(raw)), test_url)
            restart_xray(api)

    # Firewall and SSH ----------------------------------------------------
    def firewall(self):
        for binary in ('/usr/sbin/iptables', '/usr/sbin/ip6tables'):
            if not Path(binary).exists():
                continue
            for table in ('filter', 'nat', 'mangle'):
                dump = run([binary + '-save', '-t', table], check=False).stdout.decode()
                for line in dump.splitlines():
                    if line.startswith('-A ') and any_old(line):
                        run([binary, '-w', '10', '-t', table, '-D', *shlex.split(line)[1:]], check=False)
                for line in dump.splitlines():
                    if line.startswith(':') and any_old(line):
                        chain = line[1:].split()[0]
                        run([binary, '-w', '10', '-t', table, '-F', chain], check=False)
                        run([binary, '-w', '10', '-t', table, '-X', chain], check=False)

    def ufw(self):
        """Only the comment of an SSH rule changes: ufw updates a rule that
        differs in its comment alone, so access never depends on a gap."""
        before = {p: p.read_bytes() for p in UFW_RULES if p.is_file()}
        done = set()
        for data in before.values():
            for line in data.decode('utf-8', 'replace').splitlines():
                match = re.match(r'### tuple ### allow (tcp|udp) ([0-9]+) \S+ \S+ \S+ in comment=([0-9a-f]+)$', line)
                if not match:
                    continue
                comment = bytes.fromhex(match.group(3)).decode('utf-8', 'replace')
                if has_old(comment) and (match.group(1), match.group(2)) not in done:
                    done.add((match.group(1), match.group(2)))
                    run(['/usr/sbin/ufw', 'allow', match.group(2) + '/' + match.group(1), 'comment', rename_text(comment)])
        for path, data in before.items():
            after = path.read_bytes()
            if after != data:
                self.hashes[hashlib.sha256(data).hexdigest()] = hashlib.sha256(after).hexdigest()

    def accounts(self):
        import pwd
        for user in pwd.getpwall():
            if user.pw_uid != 0 and has_old(user.pw_gecos):
                run(['/usr/sbin/usermod', '-c', rename_text(user.pw_gecos), user.pw_name])

    # ---------------------------------------------------------------------
    def migrate(self):
        plan = self.plan()
        self.stop(plan)
        self.rename_all()
        db = sqlite3.connect(str(STATE / 'jobs.sqlite'))
        try:
            self.metrics(db)
            for path in list(self.candidates()):
                self.rewrite(path, self.transform)
            self.ufw()
            self.accounts()
            failed = self.start(plan)
            self.panel(db)
            # A rewritten record may itself be hashed elsewhere: until stable.
            for _ in range(3):
                known = len(self.hashes)
                for path in list(self.candidates()):
                    self.rewrite(path, self.remap)
                if len(self.hashes) == known:
                    break
            self.database(db)
        finally:
            db.close()
        self.firewall()
        from panel import atomic_file
        atomic_file(PLAN, json.dumps(dict(plan, failed=failed)).encode())


def leftovers(roots=(Path('/etc'), Path('/var/lib'), Path('/usr/local'))):
    """Paths that still carry the old name, and firewall lines that do."""
    found = []
    for root in roots:
        for directory, dirs, files in os.walk(str(root)):
            dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(directory, d))
                       and os.path.join(directory, d) not in ('/var/lib/docker', '/var/lib/containerd')]
            found += [os.path.join(directory, n) for n in dirs + files if any_old(n)]
    for binary in ('/usr/sbin/iptables-save', '/usr/sbin/ip6tables-save'):
        if Path(binary).exists():
            found += ['firewall' for line in run([binary], check=False).stdout.decode().splitlines() if any_old(line)][:1]
    return found


def finish():
    """After the new worker runs: the old runner goes, the result stays."""
    from panel import atomic_file
    import shutil
    failed = json.loads(PLAN.read_text()).get('failed', []) if PLAN.is_file() else []
    if (UNITS / LEGACY_UNIT).exists():
        systemctl('disable', LEGACY_UNIT, check=False)
        (UNITS / LEGACY_UNIT).unlink()
        systemctl('daemon-reload')
    if LEGACY_LIB.exists():
        shutil.rmtree(str(LEGACY_LIB))
    found = leftovers()
    atomic_file(STATE / 'rebrand.json', json.dumps(dict(failedUnits=failed, leftovers=found[:200])).encode())
    if failed or found:
        sys.stderr.write('[runner] rebrand: %d units failed, %d leftovers\n' % (len(failed), len(found)))


if __name__ == '__main__':
    import os as _os
    _os.umask(0o077)
    try:
        if sys.argv[1:] == ['migrate']:
            Migration(Path(__file__).resolve().parent.name).migrate()
        elif sys.argv[1:] == ['finish']:
            finish()
        else:
            raise ValueError('invalid')
    except Exception as error:
        # Only the type: messages may quote panel replies or paths.
        sys.stderr.write('[runner] rebrand failed: %s\n' % type(error).__name__)
        sys.exit(1)
