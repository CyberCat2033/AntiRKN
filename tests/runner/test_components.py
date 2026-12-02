import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import time
import unittest
import signal
import subprocess
from unittest.mock import patch, Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import components
from components import ComponentInstaller, ComponentError, extract
from contract import validate_request
from runner import Store
sys.path.insert(0, str(Path(__file__).resolve().parent))
from runner_helpers import insert_job_row


def request():
    return dict(version=1, action='submit', kind='component_install', component='trusttunnel', payload='',
        id='e'*32, count=6, interval=1, fingerprint='a'*64)


class ComponentTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
    def tearDown(self):
        components.BUILD_PROCESSES.clear()
        self.store.close()
        self.temp.cleanup()
    def status(self):
        return self.store.request(dict(version=1,action='status',id=request()['id'],cursor=0))['jobs'][0]
    def test_only_named_pinned_components_can_be_requested(self):
        for delta in ({'component':'../../etc'}, {'url':'https://example.org/script'},
                {'count':5}, {'interval':2}, {'fingerprint':'x'*64}):
            with self.subTest(delta=delta), self.assertRaises(ValueError):
                validate_request({**request(),**delta})
    def test_preflight_drift_has_no_effect(self):
        self.store.request(request())
        with patch('components.component_plan', return_value={'fingerprint':'b'*64}):
            self.store.tick()
        self.assertEqual(self.status()['status'], 'failed')
        self.assertFalse((self.root/('component-'+request()['id'])).exists())
    def test_unit_edited_outside_the_runner_is_a_conflict(self):
        # An install or update would overwrite the unit: someone else's edit stops it.
        units, programs = self.root / 'units', self.root / 'bin'
        units.mkdir()
        programs.mkdir()
        record = dict(component='trusttunnel', version=components.RELEASES['trusttunnel']['version'],
                      toolsVersion=None, release=components.release_hash('trusttunnel'), files={})
        unit = units / components.unit_name('trusttunnel')
        unit.write_bytes(components.unit_source('trusttunnel'))
        with patch('components.UNITS', units), patch('components.BIN', programs), \
                patch('components.external_paths', return_value=[]), \
                patch('components.installed', return_value=record), \
                patch('components.active_units', return_value=[]), \
                patch('components.config_snapshot', return_value={}), \
                patch('components.shutil.which', return_value=None):
            self.assertEqual(components.component_plan('trusttunnel')['state'], 'current')
            unit.write_bytes(components.unit_source('trusttunnel') + b'\n# external edit\n')
            self.assertEqual(components.component_plan('trusttunnel')['state'], 'conflict')
    def test_failed_download_resumes_same_job(self):
        self.store.request(request())
        with patch.object(ComponentInstaller,'step',side_effect=ComponentError('component_download_failed')):
            self.store.tick()
        self.assertEqual(self.status()['status'],'failed')
        result=self.store.request(dict(version=1,action='resume',id=request()['id']))
        self.assertEqual(result['code'],'ok')
        self.assertEqual(result['jobs'][0]['checkpoint'],0)
        self.assertEqual(self.store.db.execute('SELECT COUNT(*) FROM jobs').fetchone()[0],1)
    def test_cancel_after_possible_effect_is_partial(self):
        self.store.request(request())
        directory=self.root/('component-'+request()['id'])
        directory.mkdir()
        (directory/'target.json').write_text('{}')
        self.store.request(dict(version=1,action='cancel',id=request()['id']))
        self.store.tick()
        self.assertEqual(self.status()['status'],'partially_applied')
    def test_recovery_keeps_checkpoint_and_monotonic_events(self):
        self.store.request(request())
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='running',checkpoint=4")
        self.store.recover()
        job=self.status()
        self.assertEqual(job['checkpoint'],4)
        self.assertEqual([e['sequence'] for e in job['events']],[1,2])
        self.assertEqual(json.loads(self.store.db.execute('SELECT request FROM jobs').fetchone()[0]),request())
    def test_archive_links_traversal_duplicates_and_expansion_are_refused(self):
        for mode in ('traversal','link','duplicate','size'):
            with self.subTest(mode=mode):
                archive=self.root/(mode+'.tar.gz')
                with tarfile.open(archive,'w:gz') as tar:
                    info=tarfile.TarInfo('../outside' if mode=='traversal' else 'file')
                    info.size=1
                    if mode=='link':
                        info.type=tarfile.SYMTYPE
                        info.linkname='/etc/passwd'
                        info.size=0
                    tar.addfile(info,io.BytesIO(b'x'))
                    if mode=='duplicate': tar.addfile(info,io.BytesIO(b'x'))
                with self.assertRaises(ComponentError):
                    extract(archive,self.root/mode,'tar',maximum=0 if mode=='size' else 100)
        self.assertFalse((self.root/'outside').exists())

    def test_build_step_non_blocking_yields_when_compiling(self):
        req = dict(version=1, action='submit', kind='component_install', component='amneziawg', payload='',
                   id='f'*32, count=6, interval=1, fingerprint='b'*64)
        self.store.request(req)
        directory = self.root / ('component-' + req['id'])
        directory.mkdir()
        (directory / 'plan.json').write_text(json.dumps(dict(fingerprint='b'*64)))
        (directory / '.build_prepared').write_bytes(b'ok')
        (directory / 'output').mkdir()
        source = directory / 'source' / ('amneziawg-go-0000000000000000000000000000000000000000')
        source.mkdir(parents=True)
        (source / 'version.go').write_text('')
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='running', checkpoint=2 WHERE id=?", (req['id'],))

        mock_proc = Mock()
        mock_proc.pid = 99999
        mock_proc.poll.return_value = None

        with patch('subprocess.Popen', return_value=mock_proc), \
             patch('components.safe_file'), patch('components.safe_directory'):
            delay = self.store.tick()

        self.assertEqual(delay, 0.5)
        job = self.store.request(dict(version=1, action='status', id=req['id'], cursor=0))['jobs'][0]
        self.assertEqual(job['checkpoint'], 2)
        self.assertEqual(job['status'], 'running')
        self.assertIn(req['id'], components.BUILD_PROCESSES)
        self.assertTrue((directory / 'build_pid.json').exists())

        # When process finishes on next tick, it advances to checkpoint 3 and yields 0.1
        mock_proc.poll.return_value = 0
        with patch.object(ComponentInstaller, 'verify'), patch('components.names', return_value=[]), \
             patch('components.safe_file'), patch('components.safe_directory'):
            delay2 = self.store.tick()

        self.assertEqual(delay2, 0.1)
        job2 = self.store.request(dict(version=1, action='status', id=req['id'], cursor=0))['jobs'][0]
        self.assertEqual(job2['checkpoint'], 3)
        self.assertEqual(job2['status'], 'running')
        self.assertIn('component_built', [e['code'] for e in job2['events']])
        self.assertNotIn(req['id'], components.BUILD_PROCESSES)
        self.assertFalse((directory / 'build_pid.json').exists())

    def test_build_step_fails_when_process_fails(self):
        req = dict(version=1, action='submit', kind='component_install', component='amneziawg', payload='',
                   id='f'*32, count=6, interval=1, fingerprint='b'*64)
        self.store.request(req)
        directory = self.root / ('component-' + req['id'])
        directory.mkdir()
        (directory / 'plan.json').write_text(json.dumps(dict(fingerprint='b'*64)))
        (directory / '.build_prepared').write_bytes(b'ok')
        (directory / 'output').mkdir()
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='running', checkpoint=2 WHERE id=?", (req['id'],))

        mock_proc = Mock()
        mock_proc.pid = 88888
        mock_proc.poll.return_value = 1
        components.BUILD_PROCESSES[req['id']] = (mock_proc, 9999999999)

        with patch('components.safe_file'), patch('components.safe_directory'):
            delay = self.store.tick()
        self.assertEqual(delay, 0.1)
        job = self.store.request(dict(version=1, action='status', id=req['id'], cursor=0))['jobs'][0]
        self.assertEqual(job['status'], 'failed')
        self.assertIn('component_build_failed', [e['code'] for e in job['events']])
        self.assertNotIn(req['id'], components.BUILD_PROCESSES)

    def test_cancel_during_compilation_terminates_process(self):
        req = dict(version=1, action='submit', kind='component_install', component='amneziawg', payload='',
                   id='f'*32, count=6, interval=1, fingerprint='b'*64)
        self.store.request(req)
        directory = self.root / ('component-' + req['id'])
        directory.mkdir()
        (directory / 'plan.json').write_text(json.dumps(dict(fingerprint='b'*64)))
        (directory / '.build_prepared').write_bytes(b'ok')
        (directory / 'output').mkdir()
        (directory / 'build_pid.json').write_text(json.dumps(dict(pid=77777, deadline=9999999999)))
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='running', checkpoint=2 WHERE id=?", (req['id'],))

        mock_proc = Mock()
        mock_proc.pid = 77777
        mock_proc.poll.return_value = None
        components.BUILD_PROCESSES[req['id']] = (mock_proc, 9999999999)

        self.store.request(dict(version=1, action='cancel', id=req['id']))

        with patch('os.killpg') as mock_killpg, \
             patch('components.safe_file'), patch('components.safe_directory'):
            delay = self.store.tick()

        mock_killpg.assert_called_with(77777, signal.SIGTERM)
        job = self.store.request(dict(version=1, action='status', id=req['id'], cursor=0))['jobs'][0]
        self.assertEqual(job['status'], 'cancelled')
        self.assertIn('cancelled', [e['code'] for e in job['events']])
        self.assertNotIn(req['id'], components.BUILD_PROCESSES)
        self.assertFalse((directory / 'build_pid.json').exists())


    def build_job(self):
        req = dict(version=1, action='submit', kind='component_install', component='amneziawg', payload='',
                   id='f'*32, count=6, interval=1, fingerprint='b'*64)
        self.store.request(req)
        directory = self.root / ('component-' + req['id'])
        directory.mkdir()
        (directory / 'plan.json').write_text(json.dumps(dict(fingerprint='b'*64)))
        (directory / '.build_prepared').write_bytes(b'ok')
        (directory / 'output').mkdir()
        (directory / 'source' / ('amneziawg-go-' + '0' * 40)).mkdir(parents=True)
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='running', checkpoint=2 WHERE id=?", (req['id'],))
        return req, directory

    def test_recorded_build_pid_reused_by_another_process_is_never_signalled(self):
        import os, subprocess
        req, directory = self.build_job()
        # After a reboot the recorded PID names some other process.
        foreign = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])
        try:
            stale = dict(pid=foreign.pid, deadline=0, identity=['another-boot', 1])
            (directory / 'build_pid.json').write_text(json.dumps(stale))
            (directory / 'output' / 'amneziawg-go').write_bytes(b'unfinished output')
            started = Mock(); started.pid = 424242; started.poll.return_value = None
            with patch('os.killpg') as killpg, patch('subprocess.Popen', return_value=started) as popen, \
                    patch('components.safe_file'), patch('components.safe_directory'):
                self.assertEqual(self.store.tick(), 0.5)
            killpg.assert_not_called()
            popen.assert_called_once()  # Built again from the checkpoint.
            self.assertFalse((directory / 'output' / 'amneziawg-go').exists())
            self.assertIsNone(foreign.poll())
            components.BUILD_PROCESSES.clear()
            # A cancelled job never signals the unverified PID either.
            (directory / 'build_pid.json').write_text(json.dumps(stale))
            self.store.request(dict(version=1, action='cancel', id=req['id']))
            with patch('os.killpg') as killpg, patch('components.safe_file'), patch('components.safe_directory'):
                self.store.tick()
            killpg.assert_not_called()
            self.assertIsNone(foreign.poll())
        finally:
            foreign.kill(); foreign.wait(timeout=10)

    def test_recorded_build_still_running_is_awaited(self):
        import subprocess
        req, directory = self.build_job()
        build = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])
        try:
            identity = components.process_identity(build.pid)
            self.assertIsNotNone(identity)
            (directory / 'build_pid.json').write_text(json.dumps(dict(pid=build.pid, deadline=9999999999, identity=identity)))
            with patch('subprocess.Popen') as popen, patch('components.safe_file'), patch('components.safe_directory'):
                self.assertEqual(self.store.tick(), 0.5)
            popen.assert_not_called()
            self.assertTrue(components.same_process(build.pid, identity))
            self.assertFalse(components.same_process(build.pid, [identity[0], identity[1] + 1]))
            self.assertFalse(components.same_process(build.pid, None))
        finally:
            build.kill(); build.wait(timeout=10)

    def test_abort_removes_private_staging_copy(self):
        installer = ComponentInstaller(self.store, request())
        staging = self.root / 'base' / installer.component / 'versions' / ('.' + request()['id'])
        staging.mkdir(parents=True)
        (staging / 'trusttunnel_endpoint').write_bytes(b'staged')
        with patch('components.BASE', self.root / 'base'):
            installer.root = self.root / 'base' / installer.component
            self.assertEqual(installer.abort(), 'cancelled')
        self.assertFalse(staging.exists())


class ChosenTrustTunnelLayoutTests(unittest.TestCase):
    """TrustTunnel 1.3 ships no setup_wizard (it is `trusttunnel_endpoint
    --setup-wizard` now); the archive digest already matched on download."""

    URL = 'https://github.com/TrustTunnel/TrustTunnel/releases/download/v1.3.1/trusttunnel-v1.3.1-linux-x86_64.tar.gz'

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
        payload = json.dumps({'version': '1.3.1', 'archive': {'url': self.URL, 'bytes': 10, 'sha256': 'd' * 64}})
        self.installer = ComponentInstaller(self.store, {**request(), 'payload': payload})
        self.installer.directory.mkdir(mode=0o700)

    def tearDown(self):
        self.store.close()
        self.temp.cleanup()

    def archive(self, *names):
        with tarfile.open(self.installer.directory / 'endpoint.archive', 'w:gz') as tar:
            for name in names:
                info = tarfile.TarInfo('trusttunnel-v1.3.1-linux-x86_64/' + name)
                info.size, info.mode = 4, 0o755
                tar.addfile(info, io.BytesIO(name.encode()[:4].ljust(4, b'.')))

    def build(self):
        with patch.object(ComponentInstaller, 'verify'):
            return self.installer.build()

    def test_release_without_setup_wizard_builds_the_endpoint_only(self):
        self.archive('trusttunnel_endpoint', 'trusttunnel_endpoint.sig', 'LICENSE', 'trusttunnel.service.template')
        self.assertTrue(self.build())
        output = self.installer.directory / 'output'
        self.assertEqual(sorted(p.name for p in output.iterdir()), ['trusttunnel_endpoint'])

    def test_older_layout_keeps_setup_wizard(self):
        self.archive('trusttunnel_endpoint', 'setup_wizard', 'LICENSE')
        self.assertTrue(self.build())
        output = self.installer.directory / 'output'
        self.assertEqual(sorted(p.name for p in output.iterdir()), ['setup_wizard', 'trusttunnel_endpoint'])
        self.assertTrue((output / 'setup_wizard').stat().st_mode & 0o100)

    def test_missing_endpoint_or_ambiguous_program_is_an_invalid_archive(self):
        for names in (('setup_wizard', 'LICENSE'), ('trusttunnel_endpoint', 'setup_wizard', 'x/setup_wizard')):
            with self.subTest(names=names):
                for leftover in ('endpoint', 'output', '.build_prepared'):
                    path = self.installer.directory / leftover
                    if path.is_dir():
                        import shutil; shutil.rmtree(str(path))
                    elif path.exists():
                        path.unlink()
                self.archive(*names)
                with self.assertRaises(ComponentError) as raised:
                    self.build()
                self.assertEqual(raised.exception.code, 'component_archive_invalid')

    def test_links_only_programs_the_release_ships(self):
        bin_dir, base = self.root / 'bin', self.root / 'base'
        bin_dir.mkdir()
        self.installer.root = base / 'trusttunnel'
        with patch('components.BIN', bin_dir):
            self.installer.link_programs({'trusttunnel_endpoint': 'a' * 64})
            self.assertEqual(sorted(p.name for p in bin_dir.iterdir()), ['trusttunnel_endpoint'])
            # An earlier version's wizard link stays for a rollback.
            (bin_dir / 'setup_wizard').symlink_to(base / 'trusttunnel' / 'current' / 'setup_wizard')
            self.installer.link_programs({'trusttunnel_endpoint': 'a' * 64})
            self.installer.link_programs({'trusttunnel_endpoint': 'a' * 64, 'setup_wizard': 'b' * 64})
            (bin_dir / 'setup_wizard').unlink()
            (bin_dir / 'setup_wizard').write_bytes(b'foreign')
            with self.assertRaises(ComponentError):
                self.installer.link_programs({'trusttunnel_endpoint': 'a' * 64, 'setup_wizard': 'b' * 64})

    def test_installed_version_without_setup_wizard_is_recognised(self):
        self.assertEqual(components.names('trusttunnel'), ('trusttunnel_endpoint',))
        self.assertIn('setup_wizard', components.programs('trusttunnel'))


if __name__=='__main__': unittest.main()


class CheckedInstallTests(unittest.TestCase):
    """A TrustTunnel/AmneziaWG update the device checks (upgrade_checks)."""
    def setUp(self):
        import component_upgrade
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'state').mkdir(mode=0o700)
        self.store = Store(self.root / 'state')
        self.addCleanup(self.store.close)
        self.base = self.root / 'components'
        self.timers = []
        for target, name, value in [
                (components, 'BASE', self.base),
                (component_upgrade, '_start_deadman_timer', lambda job_id, seconds: self.timers.append(seconds)),
                (component_upgrade, '_stop_deadman_timer', lambda job_id: None)]:
            p = patch.object(target, name, value)
            p.start()
            self.addCleanup(p.stop)
        self.previous = dict(component='trusttunnel', version='1.3.1', release='1' * 64)
        self.target = dict(component='trusttunnel', version='1.3.2', release='2' * 64)
        versions = self.base / 'trusttunnel' / 'versions'
        for record in (self.previous, self.target):
            (versions / record['release']).mkdir(parents=True)
            (versions / record['release'] / 'manifest.json').write_text(json.dumps(record))
        self.point('2' * 64)
        self.check = dict(leases=['1' * 32], baseline=[dict(lease='1' * 32, tcp=True, udp=True)],
                          network='e' * 64, keyHash='d' * 64)
        self.request = dict(request(), payload=json.dumps(dict(deviceCheck=self.check)))
        insert_job_row(self.store, self.request, status='running', checkpoint=5)
        work = self.store.directory / ('component-' + self.request['id'])
        work.mkdir()
        (work / 'plan.json').write_text(json.dumps(dict(previous=self.previous, activeUnits=['antirkn-tt@x.service'],
                                                         fingerprint=self.request['fingerprint'])))
        (work / 'target.json').write_text(json.dumps(self.target))
        self.work = work

    def point(self, release):
        pointer = self.base / 'trusttunnel' / 'current'
        if pointer.is_symlink():
            pointer.unlink()
        pointer.symlink_to('versions/' + release)

    def events(self):
        job = self.store.request(dict(version=1, action='status', id=self.request['id'], cursor=0))['jobs'][0]
        return [e['code'] for e in job['events']]

    def step5(self, window=lambda store, request, subject: 200):
        import upgrade_checks
        installer = ComponentInstaller(self.store, self.request)
        with patch('components.installed', return_value=self.target), \
                patch.object(ComponentInstaller, 'verify'), \
                patch.object(ComponentInstaller, 'connections_kept') as kept, \
                patch('components.sysutil_run') as systemctl, \
                patch.object(upgrade_checks, 'readiness_budget', return_value=500), \
                patch.object(upgrade_checks, 'window', side_effect=window):
            try:
                return installer.step(5)
            finally:
                self.kept, self.systemctl = kept, systemctl

    def test_device_check_never_changes_the_release(self):
        choice = dict(version='1.3.2', archive=dict(url='https://github.com/TrustTunnel/TrustTunnel/releases/download/'
                      'v1.3.2/trusttunnel-v1.3.2-linux-x86_64.tar.gz', bytes=1, sha256='a' * 64))
        self.assertEqual(components.split_payload(''), (None, None))
        self.assertEqual(components.split_payload(json.dumps(dict(choice, deviceCheck=self.check))), (choice, self.check))
        self.assertEqual(components.release_for('trusttunnel', json.dumps(dict(deviceCheck=self.check))),
                         components.RELEASES['trusttunnel'])
        self.assertEqual(components.release_for('trusttunnel', json.dumps(dict(choice, deviceCheck=self.check))),
                         components.release_for('trusttunnel', json.dumps(choice)))

    def test_a_checked_update_waits_for_the_device_after_the_switch(self):
        self.assertTrue(self.step5())
        self.kept.assert_called_once_with(500)
        window = json.loads((self.store.directory / ('upgrade-' + self.request['id']) / 'deadman.json').read_text())
        self.assertTrue(window['checked'] and not window['confirmed'])
        self.assertEqual(self.timers, [200])
        self.assertEqual(self.events()[-2:], ['component_checked', 'upgrade_awaiting_checks'])

    def test_a_repeated_step_after_arming_restarts_nothing(self):
        self.step5()
        self.timers.clear()
        self.assertTrue(self.step5())
        self.systemctl.assert_not_called()
        self.assertEqual(self.timers, [])

    def test_no_time_left_for_the_device_rolls_back_before_any_window(self):
        from component_upgrade import ComponentUpgradeError
        def late(store, request, subject):
            raise ComponentUpgradeError('upgrade_checks_timeout')
        with patch.object(ComponentInstaller, 'restore_previous', return_value=True) as restore:
            with self.assertRaises(ComponentError) as error:
                self.step5(late)
        self.assertEqual(error.exception.code, 'upgrade_rolled_back')
        restore.assert_called_once()
        self.assertIn('upgrade_checks_timeout', self.events())
        self.assertFalse((self.store.directory / ('upgrade-' + self.request['id']) / 'deadman.json').exists())

    def test_the_window_rollback_returns_to_the_previous_version_once_or_again(self):
        installer = ComponentInstaller(self.store, self.request)
        for release in ('2' * 64, '1' * 64):  # The new version, or already back after a crash.
            self.point(release)
            with patch.object(ComponentInstaller, 'restore_previous', return_value=True) as restore:
                installer.window_rollback()
            restore.assert_called_once()
        self.point('3' * 64)  # Someone else's pointer: never touched.
        with patch.object(ComponentInstaller, 'restore_previous') as restore:
            with self.assertRaises(ComponentError) as error:
                installer.window_rollback()
        restore.assert_not_called()
        self.assertEqual(error.exception.code, 'upgrade_rollback_failed')

    def described(self, job_id=None):
        """The job's resumable as status and list report it, agreeing."""
        job_id = job_id or self.request['id']
        status = self.store.request(dict(version=1, action='status', id=job_id, cursor=0))['jobs'][0]
        listed = [j for j in self.store.request(dict(version=1, action='list'))['jobs'] if j['id'] == job_id][0]
        self.assertEqual(status['resumable'], listed['resumable'])
        return status['resumable']

    def resume(self, job_id=None):
        return self.store.request(dict(version=1, action='resume', id=job_id or self.request['id']))['code']

    def test_a_job_whose_steps_all_ran_is_never_resumed(self):
        self.store.db.execute("UPDATE jobs SET status='failed', checkpoint=6"); self.store.db.commit()
        self.assertFalse(self.described())
        self.assertEqual(self.resume(), 'conflict')

    def test_a_checked_update_is_never_resumed_without_the_device(self):
        self.store.db.execute("UPDATE jobs SET status='failed', checkpoint=2"); self.store.db.commit()
        self.assertFalse(self.described())
        self.assertEqual(self.resume(), 'conflict')

    def unchecked_failure(self):
        """A failed unchecked update of the installed TrustTunnel, before its switch."""
        with self.store.db:
            self.store.db.execute('DELETE FROM jobs')
        insert_job_row(self.store, request(), status='failed', checkpoint=2)
        return request()['id']

    def test_an_unchecked_update_that_now_needs_checks_offers_no_resume(self):
        import upgrade_checks
        job_id = self.unchecked_failure()
        with patch('components.installed', return_value=self.target), \
                patch.object(upgrade_checks, 'wanted', return_value={'1' * 32}):
            self.assertFalse(self.described(job_id))
            self.assertEqual(self.resume(job_id), 'conflict')

    def test_an_unchecked_update_that_armed_a_window_offers_no_resume(self):
        import upgrade_checks
        job_id = self.unchecked_failure()
        window = self.store.directory / ('upgrade-' + job_id)
        window.mkdir()
        (window / 'deadman.json').write_text('{}')
        with patch('components.installed', return_value=self.target), \
                patch.object(upgrade_checks, 'wanted', return_value=set()):
            self.assertFalse(self.described(job_id))
            self.assertEqual(self.resume(job_id), 'conflict')

    def test_an_unchecked_update_without_connections_is_resumed(self):
        import upgrade_checks
        job_id = self.unchecked_failure()
        with patch('components.installed', return_value=self.target), \
                patch.object(upgrade_checks, 'wanted', return_value=set()):
            self.assertTrue(self.described(job_id))
            self.assertEqual(self.resume(job_id), 'ok')
        self.assertFalse(self.described(job_id))  # Running again: nothing to resume.

    def test_a_window_whose_timer_did_not_start_is_closed_by_the_rollback(self):
        import component_upgrade
        def no_timer(job_id, seconds):
            raise subprocess.CalledProcessError(1, 'systemd-run')
        with patch.object(component_upgrade, '_start_deadman_timer', no_timer), \
                patch.object(ComponentInstaller, 'restore_previous', return_value=True):
            with self.assertRaises(ComponentError) as error:
                self.step5()
        self.assertEqual(error.exception.code, 'upgrade_rolled_back')
        window = json.loads((self.store.directory / ('upgrade-' + self.request['id']) / 'deadman.json').read_text())
        self.assertTrue(window['rolledBack'])
        self.assertFalse(component_upgrade.window_open(self.store.directory, self.request['id']))


def prepare_request(component='amneziawg', job='c' * 32):
    return dict(version=1, action='submit', kind='component_prepare', component=component, payload='',
                id=job, count=3, interval=1)


class PreparedReleaseTests(unittest.TestCase):
    """component_prepare downloads and builds a release before the device's
    checks of an update open; the checked component_install then takes it."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
        self.addCleanup(self.store.close)
        self.addCleanup(components.BUILD_PROCESSES.clear)
        self.release = components.RELEASES['amneziawg']
        self.plan = dict(state='update', supported=True, fingerprint='b' * 64)
        p = patch('components.component_plan', side_effect=lambda *args: dict(self.plan))
        p.start()
        self.addCleanup(p.stop)
        self.downloads = []

    def fake_download(self):
        """ComponentInstaller.download that only records the archive."""
        return lambda installer, name, artifact: self.downloads.append(name)

    @staticmethod
    def fake_build(installer):
        output = installer.directory / 'output'
        output.mkdir(mode=0o700, exist_ok=True)
        for name in components.names('amneziawg') + ('LICENSE',):
            (output / name).write_bytes(name.encode())
        return True

    def job(self, job_id):
        return self.store.request(dict(version=1, action='status', id=job_id, cursor=0))['jobs'][0]

    def prepare(self, job='c' * 32):
        self.store.request(prepare_request(job=job))
        with patch.object(ComponentInstaller, 'download', self.fake_download()), \
                patch.object(ComponentInstaller, 'build', PreparedReleaseTests.fake_build):
            for _ in range(6):
                self.store.tick()
        return self.job(job)

    def test_the_request_is_a_job_of_three_steps_without_a_plan_fingerprint(self):
        self.assertEqual(validate_request(prepare_request())['kind'], 'component_prepare')
        for delta in ({'count': 6}, {'fingerprint': 'a' * 64}, {'component': '../x'}):
            with self.subTest(delta=delta), self.assertRaises(ValueError):
                validate_request({**prepare_request(), **delta})

    def test_a_prepared_release_is_built_once_and_kept_outside_the_job(self):
        job = self.prepare()
        self.assertEqual((job['status'], job['checkpoint']), ('succeeded', 3))
        self.assertIn('component_built', [e['code'] for e in job['events']])
        self.assertEqual(sorted(self.downloads), sorted(self.release['archives']))
        files = components.cached_files(self.root, 'amneziawg', self.release)
        self.assertEqual(sorted(files), sorted(components.names('amneziawg') + ('LICENSE',)))
        # The job's own downloads and build tree do not stay.
        self.assertFalse((self.root / ('component-prepare-' + 'c' * 32) / 'output').exists())
        # Asked again: nothing to download or build.
        self.downloads.clear()
        again = self.prepare('d' * 32)
        self.assertEqual((again['status'], again['checkpoint']), ('succeeded', 3))
        self.assertEqual(self.downloads, [])

    def test_a_current_or_foreign_installation_prepares_nothing(self):
        for job, state, code in (('a' * 32, 'current', 'component_conflict'),
                                 ('b' * 32, 'conflict', 'component_conflict'),
                                 ('e' * 32, 'incompatible', 'component_incompatible')):
            with self.subTest(state=state):
                self.plan['state'] = state
                result = self.prepare(job)
                self.assertEqual(result['status'], 'failed')
                self.assertEqual(result['events'][-1]['code'], code)
        self.assertIsNone(components.cached_files(self.root, 'amneziawg', self.release))

    def installer_at_step_one(self, job='f' * 32):
        request = dict(version=1, action='submit', kind='component_install', component='amneziawg', payload='',
                       id=job, count=6, interval=1, fingerprint='b' * 64)
        insert_job_row(self.store, request, status='running', checkpoint=1)
        installer = ComponentInstaller(self.store, request)
        installer.directory.mkdir(mode=0o700)
        (installer.directory / 'plan.json').write_text(json.dumps(dict(fingerprint='b' * 64)))
        return installer

    def test_the_install_takes_the_prepared_release_without_downloading_or_building(self):
        self.prepare()
        installer = self.installer_at_step_one()
        self.downloads.clear()
        with patch.object(ComponentInstaller, 'download', self.fake_download()):
            self.assertTrue(installer.step(1))
        self.assertEqual(self.downloads, [])
        output = installer.directory / 'output'
        self.assertEqual((output / 'amneziawg-go').read_bytes(), b'amneziawg-go')
        with patch('subprocess.Popen') as popen, patch.object(ComponentInstaller, 'verify') as verify:
            self.assertTrue(installer.step(2))
        popen.assert_not_called()  # No Go build.
        verify.assert_called_once_with(output)
        self.assertEqual(self.job('f' * 32)['checkpoint'], 3)

    def test_a_damaged_prepared_release_is_downloaded_and_built_again(self):
        self.prepare()
        entry = components.cache_entry(self.root, 'amneziawg', self.release)
        (entry / 'awg').write_bytes(b'changed')
        self.assertIsNone(components.cached_files(self.root, 'amneziawg', self.release))
        installer = self.installer_at_step_one()
        self.downloads.clear()
        with patch.object(ComponentInstaller, 'download', self.fake_download()):
            installer.step(1)
        self.assertEqual(sorted(self.downloads), sorted(self.release['archives']))
        self.assertFalse((installer.directory / '.build_prepared').exists())

    def test_another_release_of_the_component_replaces_the_prepared_one(self):
        old = self.root / 'component-cache' / 'amneziawg' / ('0' * 64)
        old.mkdir(parents=True, mode=0o700)
        self.prepare()
        self.assertEqual([p.name for p in old.parent.iterdir()],
                         [components.release_hash('amneziawg', self.release)])

    def test_a_stopped_prepare_failed_and_resumes_its_own_downloads(self):
        insert_job_row(self.store, prepare_request(), status='running', checkpoint=2, created=0)
        with self.store.db:
            self.store.settle_stopped(self.store.db.execute('SELECT * FROM jobs').fetchone(), cancel=False)
        job = self.job('c' * 32)
        self.assertEqual(job['status'], 'failed')  # Nothing on the server changed.
        self.assertTrue(job['resumable'])

    def test_the_sweep_drops_installed_old_and_orphaned_copies(self):
        self.prepare()
        entry = components.cache_entry(self.root, 'amneziawg', self.release)
        orphan = entry.parent / ('.' + 'a' * 32)
        orphan.mkdir()
        with patch('components.installed', return_value=None):
            components.sweep_cache(self.store)
        self.assertTrue(entry.is_dir())
        self.assertFalse(orphan.exists())
        # Installed, but an open confirmation window may still roll it back.
        window = self.root / ('upgrade-' + 'b' * 32)
        window.mkdir()
        (window / 'deadman.json').write_text(json.dumps(dict(confirmed=False, rolledBack=False)))
        with patch('components.installed', return_value=dict(release=entry.name)):
            components.sweep_cache(self.store)
            self.assertTrue(entry.is_dir())
            (window / 'deadman.json').write_text(json.dumps(dict(confirmed=True)))
            components.sweep_cache(self.store)
        self.assertFalse(entry.exists())
        self.prepare('d' * 32)
        with patch('components.installed', return_value=None):
            components.sweep_cache(self.store, now=time.time() + components.CACHE_SECONDS + 1)
        self.assertFalse(entry.exists())
