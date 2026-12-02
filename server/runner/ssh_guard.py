"""SSH password-guessing protection: fail2ban, installed and kept by the daemon.

Not a queue job: a new job kind would break older apps reading the job list,
hold the user's actions behind "installing" and wait in the FIFO queue behind
a busy apt lock. The daemon calls maintain() between job ticks instead. It
never raises into the loop and writes only error types to stderr.

The state is ssh-guard.json in the runner directory. Each phase is written
before its effect, so a restarted worker resumes without running apt twice.
apt-get runs in a transient unit (apt.start) that outlives the worker and
records its exit status. An installation starts only with an empty job queue
and free dpkg locks; queue jobs that use apt themselves wait while our unit
runs (apt_running).

fail2ban that was there before us is never touched (foreign). One the user
removed is not reinstalled until an explicit retry (removed). The person may
turn ours off (owner decision 2026-12-02: on by default, off from the app):
the jail is disabled in our file, the package stays, nothing repairs it. The jail bans
the SSH ports only: one .local file overrides the [sshd] jail of Ubuntu's
defaults-debian.conf, its ports follow sshd (sync on a timer and after an SSH
change).
"""
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ssh_harden  # noqa: E402 -- stdlib and sysutil only
from sysutil import run as sysutil_run  # noqa: E402

# The names left on the server share the runner's own prefix (<name>-runner).
NAME = ssh_harden.RUNNER_DIR.name.rsplit('-', 1)[0]
OS_RELEASE = Path('/etc/os-release')
SYSTEMD = Path('/run/systemd/system')
APT_GET = Path('/usr/bin/apt-get')
SYSTEMD_RUN = Path('/usr/bin/systemd-run')
CONFIG = Path('/etc/fail2ban')
JAIL_NAME = '99-' + NAME + '-sshd.local'
CLIENT = '/usr/bin/fail2ban-client'
SYSTEMCTL = '/usr/bin/systemctl'
DPKG_QUERY = '/usr/bin/dpkg-query'
SERVICE = 'fail2ban.service'
PACKAGE = 'fail2ban'
# Dependencies of our jail: python3-systemd is only a Recommends on 22.04,
# nft may be missing on minimal images. Installed only when absent (apt
# would otherwise mark them as manually installed).
HELPERS = ('python3-systemd', 'nftables')
STATE_FILE = 'ssh-guard.json'
RETRY_FLAG = 'ssh-guard.retry'
OFF_FLAG = 'ssh-guard.off'  # The person turned the guard off; absent: on.
SYNC_FLAG = 'ssh-guard.sync'
MARKER = 'ssh-guard-apt.started'
ENV = {'PATH': '/usr/sbin:/usr/bin:/sbin:/bin', 'LC_ALL': 'C'}

# Owner decision 2026-12-02: 5 failures in 10 minutes ban the address for 30
# minutes on the SSH ports only.
MAX_RETRY, FIND_TIME, BAN_TIME = 5, 600, 1800
BANACTION = 'nftables-multiport'
# " + " is OR. The unit is ssh.service on Ubuntu; OpenSSH >= 9.8 logs
# failures from sshd-session (checked on 22.04, 24.04, 26.04).
JOURNAL_MATCH = '_SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session'

STATES = ('unsupported', 'foreign', 'pending', 'installing', 'configuring', 'active', 'degraded', 'failed',
          'removed', 'disabled')
RETRYABLE = ('pending', 'failed', 'degraded', 'removed')
# The reply judges an active guard live: it may already say degraded or
# removed while the stored state, checked on a timer, still says active.
ACCEPTS_RETRY = RETRYABLE + ('active',)
# Pauses before the automatic repeats of a failed installation; after the
# last one the state stays failed until an explicit retry.
RETRY_DELAYS = (900, 3600, 21600)
LOOK = 3  # Seconds between looks of the daemon.
SYNC_INTERVAL = 60  # SSH ports and removal.
HEALTH_INTERVAL = 900  # The jail itself.
RECHECK_INTERVAL = 900  # foreign and unsupported.
VERIFY_WINDOW = 60  # After a restart, for the jail to answer.
MAX_LAUNCHES = 3  # Starts of one apt step whose end stays unknown.
RUNTIMES = {'update': 900, 'install': 1800}
# dpkg states without a working fail2ban: never installed, or removed with
# its configuration kept (`apt-get remove`).
NOT_INSTALLED = ('absent', 'config-files')
MAX_BANS = 100  # Addresses listed in one reply; `banned` counts them all.


class GuardError(Exception):
    def __init__(self, code='ssh_guard_failed'):
        self.code = code
        super().__init__(code)


def jail():
    return CONFIG / 'jail.d' / JAIL_NAME


def call(argv, timeout):
    """(exit status, stdout) of one bounded program run; status None when it
    did not finish. stderr is dropped: it may quote configuration."""
    try:
        result = sysutil_run(argv, timeout=timeout, stderr=False, max_output=1048576, env=dict(ENV))
    except (OSError, subprocess.SubprocessError):
        return None, ''
    return result.returncode, result.stdout.decode('utf-8', 'replace')


def package_status(name=PACKAGE):
    """installed, config-files, absent, or changing (dpkg is mid-way)."""
    status, out = call([DPKG_QUERY, '--show', '--showformat=${Status}', name], 30)
    if status is None:
        raise GuardError()
    words = out.split()
    if status != 0 or not words or words[-1] == 'not-installed':
        return 'absent'
    if words[-1] in ('installed', 'config-files'):
        return words[-1]
    return 'changing'


def supported():
    try:
        fields = dict(line.split('=', 1) for line in OS_RELEASE.read_text().splitlines() if '=' in line)
    except (OSError, ValueError):
        return False
    return (fields.get('ID', '').strip().strip('"') == 'ubuntu' and APT_GET.is_file() and SYSTEMD_RUN.is_file()
            and SYSTEMD.is_dir())


def ssh_ports():
    """SSH ports now: sshd -T and the ssh.socket listeners together (both
    listen while an SSH change is provisional). None when neither reads; never
    the strict checks of ssh_harden.host_state, which refuse custom setups."""
    ports = set()
    try:
        ports.update(int(port) for port in ssh_harden.effective()['port'])
    except Exception:
        pass
    try:
        if ssh_harden.is_socket_activation():
            ports.update(ssh_harden.split_address(address)[1] for address in ssh_harden.socket_listeners())
    except Exception:
        pass
    ports = sorted(port for port in ports if 0 < port < 65536)
    return ports or None


def render(ports, enabled=True):
    return ('# Kept by the server runner: ports follow sshd, the other values are fixed.\n'
            '[sshd]\n'
            'enabled = ' + ('true' if enabled else 'false') + '\n'
            'port = %s\n'
            'maxretry = %d\n'
            'findtime = %d\n'
            'bantime = %d\n'
            'backend = systemd\n'
            'journalmatch = %s\n'
            'banaction = %s\n'
            'ignoreip = 127.0.0.1/8 ::1\n') % (','.join(str(port) for port in ports), MAX_RETRY, FIND_TIME,
                                               BAN_TIME, JOURNAL_MATCH, BANACTION)


def read_jail():
    try:
        return jail().read_text()
    except (OSError, ValueError):
        return None


def write_jail(ports, enabled=True):
    """Write our jail file if it differs; never through a link."""
    data = render(ports, enabled)
    if read_jail() == data:
        return
    for directory in (CONFIG, jail().parent):
        try:
            meta = os.lstat(str(directory))
        except FileNotFoundError:
            os.mkdir(str(directory), 0o755)
            os.chmod(str(directory), 0o755)  # The runner's umask is 077.
            continue
        if not stat.S_ISDIR(meta.st_mode):
            raise GuardError('ssh_guard_config_failed')
    from panel import atomic_file
    atomic_file(jail(), data.encode(), mode=0o644)


def verify(ports):
    """(ok, code): the jail answers with our values and ports."""
    status, _ = call([CLIENT, 'status', 'sshd'], 10)
    if status != 0:
        return False, 'ssh_guard_service_failed'
    for key, value in (('maxretry', MAX_RETRY), ('findtime', FIND_TIME), ('bantime', BAN_TIME)):
        status, out = call([CLIENT, 'get', 'sshd', key], 10)
        if status != 0 or out.strip() != str(value):
            return False, 'ssh_guard_config_failed'
    status, out = call([CLIENT, 'get', 'sshd', 'action', BANACTION, 'port'], 10)
    if status != 0 or out.strip() != ','.join(str(port) for port in ports):
        return False, 'ssh_guard_config_failed'
    return True, None


def queue_busy(store):
    return store.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running') LIMIT 1").fetchone() is not None


def apt_busy():
    """Another apt or dpkg run holds the locks, or a scheduled one runs."""
    import apt
    return (any(apt.lock_busy(path) for path in apt.LOCKS)
            or any(apt.is_unit_active(unit) for unit in apt.SCHEDULED_UNITS))


def unit_running(unit):
    """True or False; None when systemd did not answer."""
    import apt
    properties = apt.unit_properties(unit)
    if not properties.get('ActiveState'):
        return None
    return properties['ActiveState'] in apt.RUNNING_STATES


def load(directory):
    try:
        data = json.loads((Path(directory) / STATE_FILE).read_text())
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) and data.get('state') in STATES else None


_timers = {}
_next_look = {}
_last_error = [None]


class Guard:
    """One look of the daemon at the protection."""

    def __init__(self, store, now):
        self.store, self.directory, self.now = store, Path(store.directory), now
        self.state = load(self.directory)
        self.saved = None if self.state is None else json.dumps(self.state, sort_keys=True)

    def save(self):
        encoded = json.dumps(self.state, sort_keys=True)
        if encoded != self.saved:
            from panel import atomic_file
            atomic_file(self.directory / STATE_FILE, encoded.encode())
            self.saved = encoded

    def due(self, name, interval):
        key = (str(self.directory), name)
        last = _timers.get(key)
        if last is not None and 0 <= self.now - last < interval:
            return False
        _timers[key] = self.now
        return True

    def expire(self, name):
        _timers.pop((str(self.directory), name), None)

    def become(self, phase, **fields):
        """A new phase: the lasting fields stay, the per-phase ones go."""
        kept = {key: self.state[key] for key in ('owned', 'installed', 'attempts', 'ports')
                if self.state and key in self.state}
        self.state = dict(owned=False, installed=False, attempts=0, ports=[])
        self.state.update(kept)
        self.state.update(dict(dict(code=None, nextAttempt=None), state=phase, **fields))
        self.save()

    def run(self):
        retry = (self.directory / RETRY_FLAG).exists()
        sync = (self.directory / SYNC_FLAG).exists()
        off = (self.directory / OFF_FLAG).exists()
        if sync:
            # Taken before the look: a request written during it stays.
            (self.directory / SYNC_FLAG).unlink(missing_ok=True)
        if self.state is None:
            self.discover()
        if off and self.state['state'] in ('foreign', 'unsupported'):
            # Not ours to turn off (asked before the first look found it).
            (self.directory / OFF_FLAG).unlink(missing_ok=True)
            off = False
        if off:
            (self.directory / RETRY_FLAG).unlink(missing_ok=True)
            if self.state['state'] != 'disabled':
                self.turn_off()
            return
        if self.state['state'] == 'disabled':
            # Turned on again: as a retry, installed if it is missing.
            self.become('pending', owned=True, attempts=0, requested=True)
        if retry:
            if self.state['state'] in ACCEPTS_RETRY:
                self.become('pending', owned=True, attempts=0, requested=True)
            (self.directory / RETRY_FLAG).unlink(missing_ok=True)
        phase = self.state['state']
        if phase == 'pending':
            self.pending()
        elif phase == 'installing':
            self.installing()
        elif phase == 'configuring':
            self.configuring()
        elif phase in ('active', 'degraded'):
            self.keep(sync)
        elif phase in ('foreign', 'unsupported') and self.due('recheck', RECHECK_INTERVAL):
            self.recheck()

    def turn_off(self):
        state = self.state
        if (state['state'] == 'installing' and state.get('launched') and state.get('unit')
                and unit_running(state['unit']) is not False):
            return  # apt runs: dpkg is never cut off, the guard goes off after it.
        installed = package_status() == 'installed'
        # Before our file exists the package's own [sshd] runs once it is
        # installed (its postinst starts the service): ours overrides it. A
        # file the person removed stays removed.
        if jail().is_file() or installed and state['state'] != 'removed':
            write_jail(state.get('ports') or ssh_ports() or [22], enabled=False)
            if installed:
                # Drops the jail and its firewall rules; other jails stay. A
                # stopped service reads the file when it starts.
                status, _ = call([CLIENT, 'reload'], 60)
                if status != 0 and unit_running(SERVICE) is not False:
                    return  # Still banning: tried again at the next look.
        (self.directory / MARKER).unlink(missing_ok=True)
        self.become('disabled', owned=True)

    def discover(self):
        self.state = None
        if not supported():
            self.become('unsupported')
        elif jail().is_file():
            # Our file of an earlier install. Without its package the user
            # removed ours: it is not brought back without a retry.
            if package_status() in NOT_INSTALLED:
                self.become('removed', owned=True)
            else:
                self.become('pending', owned=True)
        elif package_status() not in NOT_INSTALLED:
            self.become('foreign', owned=False)
        elif os.path.lexists(str(CONFIG)):
            self.become('removed', owned=False)  # Removed before us, its configuration left.
        else:
            self.become('pending', owned=True)

    def recheck(self):
        if self.state['state'] == 'unsupported':
            if supported():
                self.discover()
        elif package_status() in NOT_INSTALLED:
            # The foreign fail2ban is gone: ours may be installed on request.
            self.become('removed', owned=False)

    def fail(self, code, final=False):
        attempts = max(self.state.get('attempts', 0), 1)
        if final or attempts > len(RETRY_DELAYS):
            self.become('failed', code=code)
        else:
            self.become('pending', code=code, nextAttempt=int(self.now + RETRY_DELAYS[attempts - 1]))

    def pending(self):
        if self.now < (self.state.get('nextAttempt') or 0) or queue_busy(self.store):
            return
        if not supported():
            return self.become('unsupported')
        import apt
        if apt_busy():
            return
        if not self.state.get('requested'):
            # Between attempts the user may have removed ours or installed
            # their own: neither is overridden without an explicit retry.
            status = package_status()
            if status == 'changing':
                return
            if self.state.get('installed') and status != 'installed':
                return self.become('removed', owned=True)
            if not self.state.get('installed') and status not in NOT_INSTALLED and not jail().is_file():
                return self.become('foreign', owned=False)
        self.state.update(attempts=self.state.get('attempts', 0) + 1, owned=True)
        missing = [name for name in (PACKAGE,) + HELPERS if package_status(name) != 'installed']
        if missing:
            if apt.dpkg_interrupted():
                # Only `dpkg --configure -a` completes it, an administrator's call.
                return self.fail('apt_dpkg_interrupted', final=True)
            try:
                apt.check_disk_and_memory()
            except apt.AptError as error:
                return self.fail(error.code)
            self.become('installing', step='update', packages=missing, launched=False, launches=0, unit=None)
            return self.installing()
        self.become('configuring', step='write', installed=True)
        return self.configuring()

    def installing(self):
        import apt
        state, marker = self.state, self.directory / MARKER
        if state.get('launched'):
            if state.get('unit') and unit_running(state['unit']) is not False:
                return  # Running, or unknown: never start it twice.
            status = apt.recorded(marker)
            if status != 0 and apt.dpkg_interrupted():
                marker.unlink(missing_ok=True)
                return self.fail('apt_dpkg_interrupted', final=True)
            if status is None or status == apt.INTERRUPTED:
                if state.get('launches', 0) < MAX_LAUNCHES:
                    status = 'relaunch'
                elif state['step'] == 'install':
                    marker.unlink(missing_ok=True)
                    self.note_installed()
                    return self.fail('apt_interrupted')
            if status != 'relaunch':
                marker.unlink(missing_ok=True)
                if state['step'] == 'update':
                    # Stale or partly failing indexes may still install it.
                    self.become('installing', step='install', packages=state['packages'], launched=False,
                                launches=0, unit=None)
                    return self.installing()
                if status != 0:
                    self.note_installed()
                    return self.fail('apt_failed')
                self.become('configuring', step='write', installed=True)
                return self.configuring()
        if queue_busy(self.store) or apt_busy():
            return
        try:
            apt.check_disk_and_memory()
        except apt.AptError as error:
            return self.fail(error.code)
        marker.unlink(missing_ok=True)
        step = state['step']
        unit = '%s-ssh-guard-%s-%s' % (NAME, step, secrets.token_hex(4))
        state.update(launched=True, launches=state.get('launches', 0) + 1, unit=unit)
        self.save()
        args = ['update'] if step == 'update' else ['--assume-yes', '--no-install-recommends', 'install',
                                                     *state['packages']]
        try:
            apt.start(args, unit, marker, RUNTIMES[step])
        except (apt.AptError, OSError, subprocess.SubprocessError):
            # The unit may still have started (systemd-run timed out): stay
            # launched, so queue jobs keep waiting for it and the next look
            # judges it by the unit and its recorded exit, as after a restart.
            return

    def note_installed(self):
        """An apt run that failed may still have installed fail2ban (a helper
        or a postinst failed): ours, not a foreign one, at the next attempt."""
        try:
            if package_status() == 'installed':
                self.state['installed'] = True
        except GuardError:
            pass

    def configuring(self):
        state = self.state
        if package_status() != 'installed':
            return self.fail('apt_failed')
        if state.get('step') in ('restarting', 'restarted'):
            ok, code = verify(state.get('ports') or [])
            if ok:
                return self.activate()
            if state['step'] == 'restarted':
                if self.now < state.get('deadline', 0):
                    return
                return self.fail(code)
            # Stopped between recording and the restart: restart once more.
        ports = ssh_ports() or state.get('ports') or [22]
        write_jail(ports)
        status, _ = call([CLIENT, '-t'], 30)
        if status != 0:
            return self.fail('ssh_guard_config_failed')
        status, _ = call([SYSTEMCTL, 'enable', '--quiet', SERVICE], 30)  # Disabled after install on 22.04.
        if status != 0:
            return self.fail('ssh_guard_service_failed')
        state.update(step='restarting', ports=ports)
        self.save()
        started = time.monotonic()
        status, _ = call([SYSTEMCTL, 'restart', SERVICE], 90)
        if status != 0:
            return self.fail('ssh_guard_service_failed')
        # The window starts once the restart returned, however long it took.
        state.update(step='restarted', deadline=int(self.now + time.monotonic() - started + VERIFY_WINDOW))
        self.save()

    def activate(self):
        self.become('active', owned=True, installed=True, attempts=0)
        self.due('health', HEALTH_INTERVAL)
        self.due('sync', SYNC_INTERVAL)

    def keep(self, sync):
        state = self.state
        if sync or self.due('sync', SYNC_INTERVAL):
            if apt_busy():
                return self.expire('sync')  # dpkg may be mid-change: look again soon.
            status = package_status()
            if status in ('absent', 'config-files') or not jail().is_file():
                return self.become('removed', owned=True)
            if status != 'installed':
                return self.expire('sync')
            ports = ssh_ports()
            if ports and (ports != state.get('ports') or state.get('reload') or read_jail() != render(ports)):
                state['reload'] = True
                self.save()
                write_jail(ports)
                # A plain reload keeps the running action's old port set.
                status, _ = call([CLIENT, 'reload', '--restart', 'sshd'], 60)
                if status != 0:
                    state.update(state='degraded', code='ssh_guard_service_failed')
                    return self.save()
                state.pop('reload')
                state['ports'] = ports
                self.save()
                self.expire('health')
                return
        if self.due('health', HEALTH_INTERVAL):
            ok, code = verify(state.get('ports') or [])
            state.update(state='active' if ok else 'degraded', code=code)
            self.save()


def step(store, now=None):
    Guard(store, time.time() if now is None else now).run()


def maintain(store):
    """For the daemon, between job ticks: never raises, at most one look per
    LOOK seconds."""
    key = str(store.directory)
    clock = time.monotonic()
    if clock < _next_look.get(key, 0):
        return
    _next_look[key] = clock + LOOK
    try:
        step(store)
    except Exception as error:
        name = type(error).__name__ + ':' + str(getattr(error, 'code', ''))
        if name != _last_error[0]:  # Once per kind, not every few seconds.
            sys.stderr.write('[runner] ssh guard skipped: %s\n' % name)
            sys.stderr.flush()
        _last_error[0] = name
    else:
        _last_error[0] = None


def apt_running(store):
    """Whether our apt-get unit runs now: queue jobs that use apt wait for it
    instead of failing on the dpkg lock."""
    try:
        state = load(store.directory)
        if not state or state.get('state') != 'installing' or not state.get('launched') or not state.get('unit'):
            return False
        return unit_running(state['unit']) is True
    except Exception:
        return False


def public(store):
    """ssh_guard_state: the stored state, live-checked when installed."""
    directory = Path(store.directory)
    state = load(directory) or dict(state='pending')
    retry = (directory / RETRY_FLAG).exists()
    result = dict(state=state['state'], code=state.get('code'), ports=list(state.get('ports') or []),
                  maxRetry=MAX_RETRY, findTime=FIND_TIME, banTime=BAN_TIME, banned=None,
                  attempts=state.get('attempts', 0), maxAttempts=1 + len(RETRY_DELAYS),
                  nextAttempt=state.get('nextAttempt'), retryRequested=retry, bans=None,
                  enabled=not (directory / OFF_FLAG).exists())
    if state['state'] in ('active', 'degraded') and not retry:
        if package_status() in NOT_INSTALLED or not jail().is_file():
            result.update(state='removed', code=None)
            return result
        status, out = call([CLIENT, 'status', 'sshd'], 30)
        match = re.search(r'Currently banned:\s*([0-9]+)', out) if status == 0 else None
        if match is None:
            result.update(state='degraded', code='ssh_guard_service_failed')
        else:
            result['banned'] = int(match.group(1))
            result['bans'] = bans(out)
    return result


def bans(status_out):
    """The banned addresses of `status sshd`, each with the seconds its ban
    has left when fail2ban tells (`left` None otherwise)."""
    listed = re.search(r'Banned IP list:[ \t]*([^\n]*)', status_out)
    addresses = []
    for word in (listed.group(1).split() if listed else []):
        address = canonical(word)
        if address and address not in addresses:
            addresses.append(address)
    addresses = addresses[:MAX_BANS]
    ends = {}
    if addresses:
        status, out = call([CLIENT, 'get', 'sshd', 'banip', '--with-time'], 30)
        for line in out.splitlines() if status == 0 else ():
            # "203.0.113.7 \t2026-12-02 15:50:52 + 1800 = 2026-12-02 16:20:52",
            # the server's local time (fail2ban 0.11 and later).
            found = re.match(r'\s*(\S+)\s.*=\s*(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\s*$', line)
            if found and canonical(found.group(1)):
                try:
                    ends[canonical(found.group(1))] = time.mktime(time.strptime(found.group(2), '%Y-%m-%d %H:%M:%S'))
                except (ValueError, OverflowError):
                    pass
    now = time.time()
    return [dict(address=address, left=max(0, int(ends[address] - now)) if address in ends else None)
            for address in addresses]


def canonical(text):
    """The address in its canonical form, or None when it is not one."""
    import ipaddress
    try:
        return str(ipaddress.ip_address(text))
    except ValueError:
        return None


def unban(store, address):
    """ssh_guard_unban: lifts one ban of our jail now. A foreign fail2ban is
    never touched."""
    target = canonical(address)
    if target is None:
        raise GuardError('invalid')
    phase = public(store)['state']
    if phase == 'foreign':
        raise GuardError('ssh_guard_foreign')
    if phase == 'unsupported':
        raise GuardError('ssh_guard_unsupported')
    if phase not in ('active', 'degraded'):
        raise GuardError('conflict')
    status, _ = call([CLIENT, 'set', 'sshd', 'unbanip', target], 30)
    if status != 0:
        raise GuardError('ssh_guard_service_failed')
    return public(store)


def request_retry(store):
    """ssh_guard_retry: the daemon starts anew at its next look."""
    phase = public(store)['state']  # Live, as the app showed it.
    if phase == 'foreign':
        raise GuardError('ssh_guard_foreign')
    if phase == 'unsupported':
        raise GuardError('ssh_guard_unsupported')
    if phase not in RETRYABLE or (Path(store.directory) / OFF_FLAG).exists():
        raise GuardError('conflict')
    from panel import atomic_file
    atomic_file(Path(store.directory) / RETRY_FLAG, b'1')
    return public(store)


def set_enabled(store, enabled):
    """ssh_guard_enable / ssh_guard_disable: the daemon turns the guard on or
    off at its next look. A foreign or unsupported one is never touched."""
    phase = public(store)['state']
    if phase == 'foreign':
        raise GuardError('ssh_guard_foreign')
    if phase == 'unsupported':
        raise GuardError('ssh_guard_unsupported')
    flag = Path(store.directory) / OFF_FLAG
    if enabled:
        flag.unlink(missing_ok=True)
    else:
        from panel import atomic_file
        atomic_file(flag, b'1')
    return public(store)


def request_sync(store):
    """After an SSH port change: the daemon syncs the jail at its next look."""
    try:
        from panel import atomic_file
        atomic_file(Path(store.directory) / SYNC_FLAG, b'1')
    except Exception as error:
        sys.stderr.write('[runner] ssh guard sync not requested: %s\n' % type(error).__name__)
