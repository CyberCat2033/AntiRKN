"""fail2ban upkeep of the daemon (ssh_guard): a fake host, a temporary root."""
from contextlib import ExitStack
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import apt
import ssh_guard as g
from runner import Store
from runner_helpers import insert_job_row

REAL_SSH_PORTS = g.ssh_ports  # setUp replaces it with the fake host's ports.

EXPECTED_JAIL = (
    '# Kept by the server runner: ports follow sshd, the other values are fixed.\n'
    '[sshd]\n'
    'enabled = true\n'
    'port = 22\n'
    'maxretry = 5\n'
    'findtime = 600\n'
    'bantime = 1800\n'
    'backend = systemd\n'
    'journalmatch = _SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session\n'
    'banaction = nftables-multiport\n'
    'ignoreip = 127.0.0.1/8 ::1\n')
STATUS = ('Status for the jail: sshd\n|- Filter\n|  |- Currently failed:\t1\n|  |- Total failed:\t9\n'
          '|  `- Journal matches:\t_SYSTEMD_UNIT=ssh.service\n`- Actions\n   |- Currently banned:\t%d\n'
          '   |- Total banned:\t3\n   `- Banned IP list:\t%s\n')


class Crash(Exception):
    """The worker stops right after an effect."""


class FakeHost:
    def __init__(self, config):
        self.config = config
        self.packages = {'fail2ban': 'absent', 'python3-systemd': 'installed', 'nftables': 'installed'}
        self.ports = [22]
        self.running = False
        self.enabled = False
        self.loaded = {}
        self.restarts = self.reloads = 0
        self.starts = []
        self.units = {}
        self.apt_exit = {'update': 0, 'install': 0}
        self.hold_unit = False
        self.lock_busy = False
        self.dpkg_broken = False
        self.test_status = 0
        self.crash = None  # (argv prefix) raising Crash after its effect
        self.calls = []
        self.banned = ['198.18.0.2']
        self.systemd_silent = False

    def maybe_crash(self, key):
        if self.crash == key:
            self.crash = None
            raise Crash()

    def jail(self):
        values = {}
        path = self.config / 'jail.d' / g.JAIL_NAME
        if path.exists():
            for line in path.read_text().splitlines():
                if ' = ' in line:
                    key, value = line.split(' = ', 1)
                    values[key] = value
        return values

    def call(self, argv, timeout):
        self.calls.append(list(argv))
        if argv[0] == g.DPKG_QUERY:
            status = self.packages.get(argv[-1], 'absent')
            return {'installed': (0, 'install ok installed'), 'config-files': (0, 'deinstall ok config-files'),
                    'changing': (0, 'install reinstreq half-installed')}.get(status, (1, ''))
        if argv[0] == g.SYSTEMCTL:
            if argv[1] == 'enable':
                self.enabled = True
                self.maybe_crash('enable')
                return 0, ''
            if argv[1] == 'restart':
                self.restarts += 1
                self.running = True
                self.loaded = self.jail()
                self.maybe_crash('restart')
                return 0, ''
        if argv[0] == g.CLIENT:
            if argv[1] == '-t':
                self.maybe_crash('test')
                return self.test_status, ''
            if not self.running:
                return 255, ''
            if argv[1:] == ['status', 'sshd']:
                return 0, STATUS % (len(self.banned), ' '.join(self.banned))
            if argv[1:] == ['reload', '--restart', 'sshd']:
                self.reloads += 1
                self.loaded = self.jail()
                return 0, ''
            if argv[1:3] == ['get', 'sshd']:
                key = 'port' if argv[3] == 'action' else argv[3]
                return 0, self.loaded.get(key, '') + '\n'
        raise AssertionError(argv)

    def start(self, args, unit, record, runtime):
        step = 'update' if args == ['update'] else 'install'
        self.starts.append(list(args))
        if self.hold_unit:
            self.units[unit] = True
            record.write_text('running')
        else:
            record.write_text('exit %d' % self.apt_exit[step])
            if step == 'install' and not self.apt_exit[step]:
                for name in args[3:]:
                    self.packages[name] = 'installed'
        self.maybe_crash('start-' + step)

    def unit_properties(self, unit):
        if self.systemd_silent:
            return {}
        return dict(LoadState='loaded' if unit in self.units else 'not-found',
                    ActiveState='active' if self.units.get(unit) else 'inactive')

    def finish_unit(self, status=0):
        for unit in self.units:
            self.units[unit] = False
        self.hold_unit = False
        return status


class SshGuardTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.store = Store(self.root)
        self.addCleanup(self.store.close)
        self.config = self.root / 'fail2ban'
        self.host = FakeHost(self.config)
        g._timers.clear()
        g._next_look.clear()
        g._last_error[0] = None
        for target, value in (('ssh_guard.CONFIG', self.config),
                              ('ssh_guard.supported', lambda: True),
                              ('ssh_guard.call', self.host.call),
                              ('ssh_guard.ssh_ports', lambda: list(self.host.ports) if self.host.ports else None),
                              ('ssh_guard.apt_busy', lambda: self.host.lock_busy),
                              ('apt.start', self.host.start),
                              ('apt.unit_properties', self.host.unit_properties),
                              ('apt.dpkg_interrupted', lambda: self.host.dpkg_broken),
                              ('apt.check_disk_and_memory', lambda: None)):
            stack.enter_context(patch(target, value))
        self.now = 1000000.0

    def look(self, seconds=g.LOOK):
        self.now += seconds
        g.step(self.store, self.now)
        return self.state()

    def state(self):
        return (g.load(self.root) or {}).get('state')

    def until(self, phase, limit=30):
        for _ in range(limit):
            if self.look() == phase:
                return
        self.fail('never %s: %s' % (phase, g.load(self.root)))

    def rpc(self, action):
        return self.store.request(dict(version=1, action=action))

    def install_args(self, *names):
        return ['--assume-yes', '--no-install-recommends', 'install', *names]

    def test_fresh_server_installs_configures_and_reports_active(self):
        self.host.packages['python3-systemd'] = 'absent'
        self.until('active')
        self.assertEqual(self.host.starts, [['update'], self.install_args('fail2ban', 'python3-systemd')])
        self.assertEqual((self.config / 'jail.d' / g.JAIL_NAME).read_text(), EXPECTED_JAIL)
        self.assertEqual(oct((self.config / 'jail.d' / g.JAIL_NAME).stat().st_mode & 0o777), '0o644')
        self.assertTrue(self.host.enabled)
        self.assertEqual(self.host.restarts, 1)
        self.assertEqual(g.JAIL_NAME, '99-antirkn-sshd.local')
        reply = self.rpc('ssh_guard_state')
        self.assertEqual(reply['code'], 'ok')
        self.assertEqual(reply['sshGuard'], dict(state='active', code=None, ports=[22], maxRetry=5, findTime=600,
                                                 banTime=1800, banned=1, attempts=0, maxAttempts=4,
                                                 nextAttempt=None, retryRequested=False))
        self.assertEqual(reply['jobs'], [])
        self.assertIsNone(self.store.db.execute('SELECT 1 FROM jobs').fetchone())
        # Nothing more happens while all is well.
        calls = len(self.host.calls)
        for _ in range(5):
            self.look()
        self.assertEqual(len(self.host.calls), calls)
        self.assertEqual(len(self.host.starts), 2)

    def test_state_before_the_first_look_is_pending(self):
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['state'], 'pending')

    def test_foreign_fail2ban_is_never_touched(self):
        self.host.packages['fail2ban'] = 'installed'
        (self.config / 'jail.d').mkdir(parents=True)
        (self.config / 'jail.local').write_text('[sshd]\nmaxretry = 2\n')
        before = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in self.config.rglob('*') if p.is_file()}
        for _ in range(5):
            self.look(1000)
        self.assertEqual(self.state(), 'foreign')
        self.assertEqual(self.host.starts, [])
        self.assertTrue(all(argv[0] == g.DPKG_QUERY for argv in self.host.calls), self.host.calls)
        after = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in self.config.rglob('*') if p.is_file()}
        self.assertEqual(before, after)
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ssh_guard_foreign')
        self.assertFalse((self.root / g.RETRY_FLAG).exists())
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['state'], 'foreign')

    def test_leftover_config_without_the_package_counts_as_removed(self):
        self.config.mkdir()
        (self.config / 'jail.local').write_text('[sshd]\n')
        for _ in range(3):
            self.assertEqual(self.look(1000), 'removed')
        self.assertEqual(self.host.starts, [])
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.until('active')
        self.assertEqual((self.config / 'jail.local').read_text(), '[sshd]\n')

    def test_foreign_fail2ban_purged_by_the_user_can_be_installed_on_request(self):
        self.host.packages['fail2ban'] = 'installed'
        self.assertEqual(self.look(), 'foreign')
        self.host.packages['fail2ban'] = 'absent'
        self.assertEqual(self.look(g.RECHECK_INTERVAL), 'removed')
        self.assertEqual(self.host.starts, [])
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.until('active')

    def test_unsupported_system_and_retry_refusal(self):
        with patch('ssh_guard.supported', lambda: False):
            self.assertEqual(self.look(), 'unsupported')
            self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ssh_guard_unsupported')
        self.assertEqual(self.look(g.RECHECK_INTERVAL), 'pending')

    def test_removed_is_not_reinstalled_until_retry(self):
        self.until('active')
        self.host.packages['fail2ban'] = 'config-files'  # apt-get remove
        self.host.running = False
        self.assertEqual(self.look(g.SYNC_INTERVAL), 'removed')
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['state'], 'removed')
        for _ in range(5):
            self.look(30000)
        self.assertEqual(self.state(), 'removed')
        self.assertEqual(len(self.host.starts), 2)
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.assertTrue(self.rpc('ssh_guard_state')['sshGuard']['retryRequested'])
        self.until('active')
        self.assertEqual(len(self.host.starts), 4)
        self.assertFalse((self.root / g.RETRY_FLAG).exists())

    def test_deleted_jail_file_counts_as_removed_and_retry_writes_it_again(self):
        self.until('active')
        (self.config / 'jail.d' / g.JAIL_NAME).unlink()
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['state'], 'removed')
        self.assertEqual(self.look(g.SYNC_INTERVAL), 'removed')
        self.rpc('ssh_guard_retry')
        self.until('active')
        self.assertEqual(len(self.host.starts), 2)  # Installed: only configured again.
        self.assertEqual((self.config / 'jail.d' / g.JAIL_NAME).read_text(), EXPECTED_JAIL)

    def test_package_mid_change_is_not_taken_for_removal(self):
        self.until('active')
        self.host.packages['fail2ban'] = 'changing'
        self.assertEqual(self.look(g.SYNC_INTERVAL), 'active')
        self.host.lock_busy = True
        self.host.packages['fail2ban'] = 'absent'
        self.assertEqual(self.look(g.SYNC_INTERVAL), 'active')

    def test_a_crash_after_each_effect_resumes_without_doubling_it(self):
        for point in ('start-update', 'start-install', 'test', 'enable', 'restart'):
            with self.subTest(point=point):
                self.setUp()
                self.host.crash = point
                for _ in range(30):
                    try:
                        if self.look() == 'active':
                            break
                    except Crash:
                        pass
                self.assertEqual(self.state(), 'active')
                self.assertEqual(self.host.starts, [['update'], self.install_args('fail2ban')])
                self.assertEqual(self.host.restarts, 1)

    def test_running_apt_unit_is_awaited_across_worker_restarts(self):
        self.host.hold_unit = True
        self.assertEqual(self.look(), 'installing')
        for _ in range(5):
            g._timers.clear()  # A new worker process.
            self.assertEqual(self.look(), 'installing')
        self.assertEqual(self.host.starts, [['update']])
        self.host.finish_unit()
        (self.root / g.MARKER).write_text('exit 0')
        self.until('active')
        self.assertEqual(self.host.starts, [['update'], self.install_args('fail2ban')])

    def test_interrupted_list_refresh_runs_again(self):
        self.host.hold_unit = True
        self.look()
        self.host.finish_unit()
        self.until('active')
        self.assertEqual(self.host.starts, [['update'], ['update'], self.install_args('fail2ban')])

    def test_interrupted_install_with_intact_dpkg_runs_again_then_gives_up(self):
        self.look()  # The list refresh ends at once.
        self.host.hold_unit = True
        self.look()
        self.assertEqual(self.host.starts[-1], self.install_args('fail2ban'))
        for _ in range(g.MAX_LAUNCHES - 1):
            self.host.finish_unit()  # A reboot: the marker still says running.
            self.host.hold_unit = True
            self.assertEqual(self.look(), 'installing')
        self.host.finish_unit()
        self.look()
        self.assertEqual(self.state(), 'pending')
        self.assertEqual(g.load(self.root)['code'], 'apt_interrupted')
        self.assertEqual(sum(1 for args in self.host.starts if args != ['update']), g.MAX_LAUNCHES)

    def test_interrupted_dpkg_fails_without_repair(self):
        self.host.dpkg_broken = True
        self.assertEqual(self.look(), 'failed')
        self.assertEqual(g.load(self.root)['code'], 'apt_dpkg_interrupted')
        self.assertEqual(self.host.starts, [])
        for _ in range(3):
            self.look(30000)
        self.assertEqual(self.state(), 'failed')
        self.assertFalse(any('--configure' in argv for argv in self.host.calls))

    def test_dpkg_broken_by_our_install_fails_at_once(self):
        self.host.apt_exit['install'] = 100
        self.host.crash = None
        original = self.host.start

        def start(args, unit, record, runtime):
            original(args, unit, record, runtime)
            if args != ['update']:
                self.host.dpkg_broken = True
        with patch('apt.start', start):
            self.until('failed')
        self.assertEqual(g.load(self.root)['code'], 'apt_dpkg_interrupted')

    def test_busy_queue_or_dpkg_lock_keeps_it_pending(self):
        insert_job_row(self.store, dict(version=1, action='submit', id='1' * 32, kind='diagnostic', count=1,
                                        interval=1), status='planned', checkpoint=0)
        for _ in range(5):
            self.assertEqual(self.look(), 'pending')
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='succeeded'")
        self.host.lock_busy = True
        for _ in range(5):
            self.assertEqual(self.look(), 'pending')
        self.assertEqual(self.host.starts, [])
        self.assertEqual(g.load(self.root)['attempts'], 0)
        self.host.lock_busy = False
        self.until('active')

    def test_next_apt_step_waits_for_an_empty_queue(self):
        self.host.hold_unit = True
        self.look()
        insert_job_row(self.store, dict(version=1, action='submit', id='1' * 32, kind='diagnostic', count=1,
                                        interval=1), status='running', checkpoint=0)
        self.host.finish_unit()
        (self.root / g.MARKER).write_text('exit 0')
        for _ in range(3):
            self.assertEqual(self.look(), 'installing')
        self.assertEqual(self.host.starts, [['update']])

    def test_apt_job_waits_for_our_unit_then_runs(self):
        self.host.hold_unit = True
        self.look()
        job = dict(version=1, action='submit', id='2' * 32, kind='apt_update', count=2, interval=1)
        self.assertEqual(self.store.request(job)['code'], 'ok')
        with patch('apt.run', return_value='') as run, patch('apt.prerequisites'), \
                patch('apt.acquire_dpkg_locks'), patch('runner.BOOT_GRACE', 0):
            for _ in range(3):
                self.assertEqual(self.store.tick(), 1)
            run.assert_not_called()
            status = self.store.request(dict(version=1, action='status', id=job['id'], cursor=0))['jobs'][0]['status']
            self.assertEqual(status, 'planned')
            self.host.finish_unit()
            self.store.tick()
            self.store.tick()
        status = self.store.request(dict(version=1, action='status', id=job['id'], cursor=0))['jobs'][0]['status']
        self.assertEqual(status, 'succeeded')

    def test_other_jobs_never_wait_for_the_guard(self):
        self.host.hold_unit = True
        self.look()
        job = dict(version=1, action='submit', id='3' * 32, kind='diagnostic', count=1, interval=1)
        self.store.request(job)
        self.store.tick()
        self.store.tick()
        status = self.store.request(dict(version=1, action='status', id=job['id'], cursor=0))['jobs'][0]['status']
        self.assertEqual(status, 'succeeded')

    def test_failed_installs_pause_then_give_up(self):
        self.host.apt_exit['install'] = 100
        for _ in range(3):
            self.look()
        for attempt, delay in enumerate(g.RETRY_DELAYS, 1):
            state = g.load(self.root)
            self.assertEqual((state['state'], state['code'], state['attempts']), ('pending', 'apt_failed', attempt))
            self.assertEqual(state['nextAttempt'], int(self.now + delay))
            installs = len(self.host.starts)
            self.look(delay - 10)
            self.assertEqual(len(self.host.starts), installs)
            self.look(10)
            self.look()
            self.look()
            self.assertGreater(len(self.host.starts), installs)
        state = g.load(self.root)
        self.assertEqual((state['state'], state['code'], state['attempts']), ('failed', 'apt_failed', 4))
        installs = len(self.host.starts)
        self.look(100000)
        self.assertEqual(len(self.host.starts), installs)
        self.host.apt_exit['install'] = 0
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.until('active')
        self.assertEqual(g.load(self.root)['attempts'], 0)

    def test_failed_update_still_tries_to_install(self):
        self.host.apt_exit['update'] = 100
        self.until('active')

    def test_bad_configuration_and_dead_service_are_attempt_failures(self):
        self.host.test_status = 255
        self.until('pending')
        self.look()
        self.look()
        self.assertEqual(g.load(self.root)['code'], 'ssh_guard_config_failed')
        self.assertEqual(self.host.restarts, 0)
        self.host.test_status = 0
        self.look(g.RETRY_DELAYS[0])
        self.until('active')

    def test_jail_that_never_answers_fails_after_the_window(self):
        real = self.host.call

        def call(argv, timeout):
            if argv[:2] == [g.CLIENT, 'status']:
                return 255, ''
            return real(argv, timeout)
        with patch('ssh_guard.call', call):
            self.until('configuring')
            for _ in range(5):
                self.look()
            self.assertEqual(self.state(), 'configuring')
            self.look(g.VERIFY_WINDOW)
        state = g.load(self.root)
        self.assertEqual((state['state'], state['code']), ('pending', 'ssh_guard_service_failed'))

    def test_ports_follow_sshd_with_restart_reload_only_on_change(self):
        self.until('active')
        self.host.ports = [22, 2222]
        self.look(g.SYNC_INTERVAL)
        self.assertEqual(self.host.reloads, 1)
        self.assertEqual(self.host.loaded['port'], '22,2222')
        self.assertIn('port = 22,2222\n', (self.config / 'jail.d' / g.JAIL_NAME).read_text())
        self.assertEqual(g.load(self.root)['ports'], [22, 2222])
        self.assertEqual(self.look(), 'active')  # Health checked at once.
        self.look(g.SYNC_INTERVAL)
        self.assertEqual(self.host.reloads, 1)
        self.host.ports = [2222]
        self.look(g.SYNC_INTERVAL)
        self.assertEqual(self.host.reloads, 2)
        self.assertEqual(self.host.loaded['port'], '2222')
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['ports'], [2222])
        self.host.ports = None  # Unreadable: the jail stays as it is.
        self.look(g.SYNC_INTERVAL)
        self.assertEqual(self.host.reloads, 2)

    def test_sync_request_after_an_ssh_change_runs_at_the_next_look(self):
        self.until('active')
        self.host.ports = [2222]
        g.request_sync(self.store)
        self.look()
        self.assertEqual(self.host.reloads, 1)
        self.assertFalse((self.root / g.SYNC_FLAG).exists())

    def test_ssh_harden_commit_and_abort_request_a_sync(self):
        for action in ('commit', 'abort'):
            (self.root / g.SYNC_FLAG).unlink(missing_ok=True)
            with patch('ssh_harden.SshHardenJob.' + action, return_value=dict(phase='committed')):
                reply = self.store.request(dict(version=1, action='ssh_harden_' + action, id='a' * 32))
            self.assertEqual(reply['code'], 'ok')
            self.assertTrue((self.root / g.SYNC_FLAG).exists())

    def test_failed_reload_degrades_and_is_retried(self):
        self.until('active')
        self.host.running = False
        self.host.ports = [2222]
        self.assertEqual(self.look(g.SYNC_INTERVAL), 'degraded')
        self.assertEqual(g.load(self.root)['code'], 'ssh_guard_service_failed')
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['state'], 'degraded')
        self.host.running = True
        self.look(g.SYNC_INTERVAL)
        self.assertEqual(self.host.reloads, 1)
        self.assertEqual(self.look(), 'active')

    def test_stopped_service_degrades_then_retry_restarts_it(self):
        self.until('active')
        self.host.running = False
        self.assertEqual(self.rpc('ssh_guard_state')['sshGuard']['state'], 'degraded')
        self.assertEqual(self.look(), 'active')  # Stored state: checked on a timer.
        # The app shows the live state, so its retry is accepted at once.
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.assertEqual(self.host.restarts, 1)
        self.until('active')
        self.assertEqual(self.host.restarts, 2)
        self.host.running = False
        self.assertEqual(self.look(g.HEALTH_INTERVAL), 'degraded')
        self.assertEqual(self.host.restarts, 2)  # Not restarted behind the user's back.
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.until('active')
        self.assertEqual(self.host.restarts, 3)
        self.assertEqual(len(self.host.starts), 2)

    def test_removal_seen_live_is_retried_at_once(self):
        self.until('active')
        self.host.packages['fail2ban'] = 'config-files'
        self.host.running = False
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'ok')
        self.until('active')
        self.assertEqual(len(self.host.starts), 4)

    def test_our_fail2ban_removed_during_a_pause_is_not_reinstalled(self):
        self.host.test_status = 255  # Installed, then the configuration fails.
        self.until('pending')
        self.host.test_status = 0
        self.host.packages['fail2ban'] = 'absent'  # apt-get purge meanwhile.
        self.assertEqual(self.look(g.RETRY_DELAYS[0]), 'removed')
        for _ in range(3):
            self.look(30000)
        self.assertEqual(self.state(), 'removed')
        self.assertEqual(len(self.host.starts), 2)
        self.rpc('ssh_guard_retry')
        self.until('active')
        self.assertEqual(len(self.host.starts), 4)

    def test_fail2ban_the_admin_installs_during_a_wait_stays_theirs(self):
        for before in ('failure', 'queue'):
            with self.subTest(before=before):
                self.setUp()
                if before == 'failure':
                    self.host.apt_exit['install'] = 100
                    self.until('pending')
                    delay = g.RETRY_DELAYS[0]
                else:
                    insert_job_row(self.store, dict(version=1, action='submit', id='1' * 32, kind='diagnostic',
                                                    count=1, interval=1), status='running', checkpoint=0)
                    self.assertEqual(self.look(), 'pending')
                    with self.store.db:
                        self.store.db.execute("UPDATE jobs SET status='succeeded'")
                    delay = g.LOOK
                self.host.packages['fail2ban'] = 'installed'
                self.host.apt_exit['install'] = 0
                self.assertEqual(self.look(delay), 'foreign')
                self.assertFalse((self.config / 'jail.d' / g.JAIL_NAME).exists())
                self.assertEqual(self.host.restarts, 0)
                self.assertFalse(self.host.enabled)

    def test_silent_systemd_never_starts_a_unit_twice(self):
        self.host.hold_unit = True
        self.look()
        self.host.finish_unit()
        self.host.systemd_silent = True
        for _ in range(5):
            self.assertEqual(self.look(), 'installing')
        self.assertEqual(self.host.starts, [['update']])
        self.assertFalse(g.apt_running(self.store))

    def test_retry_is_refused_while_active_or_installing(self):
        self.until('active')
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'conflict')
        self.setUp()
        self.host.hold_unit = True
        self.look()
        self.assertEqual(self.rpc('ssh_guard_retry')['code'], 'conflict')

    def test_soft_ports_survive_configurations_ssh_harden_refuses(self):
        real_ports = REAL_SSH_PORTS
        import ssh_harden as h
        with patch.object(h, 'effective', side_effect=h.SshHardenError('ssh_harden_invalid')), \
                patch.object(h, 'is_socket_activation', return_value=True), \
                patch.object(h, 'socket_listeners', return_value=['0.0.0.0:2222', '[::]:2222']):
            self.assertEqual(real_ports(), [2222])
        with patch.object(h, 'effective', return_value=dict(port=['22', '2222'])), \
                patch.object(h, 'is_socket_activation', return_value=False):
            self.assertEqual(real_ports(), [22, 2222])
        with patch.object(h, 'effective', side_effect=OSError()), \
                patch.object(h, 'is_socket_activation', side_effect=OSError()):
            self.assertIsNone(real_ports())

    def test_unknown_ports_install_on_22(self):
        self.host.ports = None
        self.until('active')
        self.assertEqual(self.host.loaded['port'], '22')

    def test_maintain_never_raises_and_logs_no_upstream_text(self):
        def explode(argv, timeout):
            raise RuntimeError('upstream secret password=hunter2')
        stderr = io.StringIO()
        with patch('ssh_guard.call', explode), patch('sys.stderr', stderr):
            for _ in range(3):
                g._next_look.clear()
                g.maintain(self.store)
        self.assertIn('RuntimeError', stderr.getvalue())
        self.assertNotIn('hunter2', stderr.getvalue())
        self.assertEqual(stderr.getvalue().count('\n'), 1)  # Once, not on every look.
        for target in ('apt.start', 'apt.unit_properties', 'ssh_guard.apt_busy', 'ssh_guard.ssh_ports',
                       'ssh_guard.write_jail', 'ssh_guard.load'):
            with self.subTest(target=target), patch(target, side_effect=RuntimeError('secret')), \
                    patch('sys.stderr', io.StringIO()) as err:
                for _ in range(8):
                    g._next_look.clear()
                    g.maintain(self.store)
                    self.now += 1000
                self.assertNotIn('secret', err.getvalue())

    def test_maintain_looks_at_most_every_few_seconds(self):
        with patch('ssh_guard.step') as step:
            for _ in range(20):
                g.maintain(self.store)
        self.assertEqual(step.call_count, 1)

    def test_rpc_failures_answer_with_a_code_only(self):
        self.until('active')
        with patch('ssh_guard.call', side_effect=RuntimeError('secret')):
            reply = self.rpc('ssh_guard_state')
        self.assertEqual(reply['code'], 'ssh_guard_failed')
        self.assertNotIn('secret', json.dumps(reply))

    def test_apt_running_reads_only_our_unit(self):
        self.assertFalse(g.apt_running(self.store))
        self.host.hold_unit = True
        self.look()
        self.assertTrue(g.apt_running(self.store))
        self.host.finish_unit()
        self.assertFalse(g.apt_running(self.store))
        with patch('ssh_guard.load', side_effect=RuntimeError()):
            self.assertFalse(g.apt_running(self.store))


class AptStartTests(unittest.TestCase):
    def test_start_returns_at_once_and_records_the_exit(self):
        with patch('apt.run_command') as run:
            run.return_value.returncode = 0
            apt.start(['update'], 'unit-x', Path('/state/marker'), 900)
        argv = run.call_args.args[0]
        self.assertEqual(argv[:3], ['/usr/bin/systemd-run', '--quiet', '--collect'])
        self.assertNotIn('--wait', argv)
        self.assertNotIn('--pipe', argv)
        self.assertIn('--unit=unit-x', argv)
        self.assertIn('--property=RuntimeMaxSec=900', argv)
        self.assertEqual(argv[argv.index('record'):argv.index('record') + 3],
                         ['record', '/state/marker', '/usr/bin/apt-get'])
        self.assertEqual(argv[-1], 'update')

    def test_waiting_run_keeps_its_command(self):
        with patch('apt.run_command') as run:
            run.return_value.returncode = 0
            apt.run(['check'], unit='unit-y', runtime=600)
        argv = run.call_args.args[0]
        self.assertEqual(argv[:6], ['/usr/bin/systemd-run', '--quiet', '--wait', '--collect', '--pipe',
                                    '--unit=unit-y'])
        self.assertEqual(argv[-2:], ['/usr/bin/apt-get', *apt.OPTIONS, 'check'][-2:])


if __name__ == '__main__':
    unittest.main()
