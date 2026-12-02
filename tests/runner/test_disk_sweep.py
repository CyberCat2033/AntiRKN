"""Files of finished jobs do not pile up on the server."""
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import components
import egress_access
from runner import RESUME_SECONDS, Store, slim_finished_jobs, sweep_disk


class Base(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        self.store = Store(self.directory)
        self.number = 0

    def tearDown(self):
        self.store.close()
        self.temp.cleanup()

    def job(self, kind, status, created=None, **fields):
        self.number += 1
        req = dict(version=1, action='submit', id=f'{self.number:032x}', kind=kind, count=6, interval=1, **fields)
        created = time.time() if created is None else created
        with self.store.db:
            self.store.db.execute('INSERT INTO jobs VALUES (?,?,?,?,0,0,?)', (
                req['id'], json.dumps(req, sort_keys=True, separators=(',', ':')), status, 2, created))
            self.store.event(req['id'], 'planned', 0, 6)
        return req['id']

    def age(self, job_id, seconds):
        """Move every timestamp of a job into the past."""
        with self.store.db:
            self.store.db.execute('UPDATE jobs SET created=created-? WHERE id=?', (seconds, job_id))
            for sequence, raw in self.store.db.execute('SELECT sequence, event FROM events WHERE id=?', (job_id,)).fetchall():
                event = json.loads(raw)
                event['timestamp'] -= seconds
                self.store.db.execute('UPDATE events SET event=? WHERE id=? AND sequence=?', (json.dumps(event), job_id, sequence))

    def component_work(self, job_id):
        work = self.directory / ('component-' + job_id)
        (work / 'go' / 'go' / 'bin').mkdir(parents=True)
        (work / 'go' / 'go' / 'bin' / 'go').write_bytes(b'toolchain')
        (work / 'endpoint.archive').write_bytes(b'archive')
        (work / 'plan.json').write_text('{}')
        return work

    def update_work(self, job_id):
        work = self.directory / ('panel-update-' + job_id)
        (work / 'backup').mkdir(parents=True)
        (work / 'release.tar.gz').write_bytes(b'archive')
        (work / 'snapshot.json').write_text('{}')
        return work


class WorkDirectoryTests(Base):
    def test_cancelled_install_drops_its_downloads(self):
        work = self.component_work(self.job('component_install', 'cancelled', component='amneziawg'))
        slim_finished_jobs(self.store)
        self.assertEqual(sorted(p.name for p in work.iterdir()), ['plan.json'])

    def test_recent_failed_install_stays_resumable(self):
        job_id = self.job('component_install', 'failed', component='amneziawg')
        work = self.component_work(job_id)
        slim_finished_jobs(self.store)
        self.assertTrue((work / 'go' / 'go' / 'bin' / 'go').exists())
        self.assertTrue(self.store.request(dict(version=1, action='status', id=job_id, cursor=0))['jobs'][0]['resumable'])
        self.assertEqual(self.store.request(dict(version=1, action='resume', id=job_id))['code'], 'ok')

    def test_old_failed_install_expires_and_is_no_longer_resumable(self):
        job_id = self.job('component_install', 'failed', component='amneziawg')
        self.age(job_id, RESUME_SECONDS + 60)
        work = self.component_work(job_id)
        slim_finished_jobs(self.store)
        self.assertEqual(sorted(p.name for p in work.iterdir()), ['expired', 'plan.json'])
        self.assertFalse(self.store.request(dict(version=1, action='status', id=job_id, cursor=0))['jobs'][0]['resumable'])
        self.assertEqual(self.store.request(dict(version=1, action='resume', id=job_id))['code'], 'conflict')

    def test_a_newer_install_of_the_same_component_replaces_a_failed_one(self):
        first = self.job('component_install', 'failed', component='amneziawg')
        other = self.job('component_install', 'failed', component='trusttunnel')
        self.age(first, 60)
        self.age(other, 60)
        self.job('component_install', 'succeeded', component='amneziawg')
        replaced, kept = self.component_work(first), self.component_work(other)
        slim_finished_jobs(self.store)
        self.assertTrue((replaced / 'expired').exists())
        self.assertFalse((replaced / 'endpoint.archive').exists())
        self.assertTrue((kept / 'endpoint.archive').exists())

    def test_failed_install_whose_switch_is_in_effect_is_kept(self):
        job_id = self.job('component_install', 'failed', component='amneziawg')
        self.age(job_id, RESUME_SECONDS + 60)
        work = self.component_work(job_id)
        (work / 'target.json').write_text('{}')
        slim_finished_jobs(self.store)
        self.assertTrue((work / 'endpoint.archive').exists())

    def test_old_rolled_back_panel_update_drops_its_backups(self):
        job_id = self.job('panel_update', 'failed', panelId='p' * 32)
        self.age(job_id, RESUME_SECONDS + 60)
        work = self.update_work(job_id)
        slim_finished_jobs(self.store)
        # The settings snapshot holds keys: only the marker stays.
        self.assertEqual([p.name for p in work.iterdir()], ['expired'])

    def test_panel_update_with_an_unfinished_restore_is_kept(self):
        job_id = self.job('panel_update', 'failed', panelId='p' * 32)
        self.age(job_id, RESUME_SECONDS + 60)
        work = self.update_work(job_id)
        (work / 'rollback-started').write_bytes(b'1')
        slim_finished_jobs(self.store)
        self.assertTrue((work / 'backup').exists())

    def test_partly_applied_jobs_are_never_swept(self):
        job_id = self.job('panel_install', 'partially_applied')
        self.age(job_id, RESUME_SECONDS + 60)
        work = self.directory / ('panel-' + job_id)
        work.mkdir()
        (work / 'release.tar.gz').write_bytes(b'archive')
        slim_finished_jobs(self.store)
        self.assertTrue((work / 'release.tar.gz').exists())


class EgressAccessTests(Base):
    def intent(self, job_id):
        path = self.directory / ('egress-access-' + job_id + '.json')
        path.write_text(json.dumps(dict(uri='vless://link', before={'settings': 'keys'}, after={}, client={})))
        return path

    def test_success_keeps_only_the_link(self):
        job_id = self.job('egress_access', 'succeeded')
        path = self.intent(job_id)
        sweep_disk(self.store)
        self.assertEqual(json.loads(path.read_text()), dict(uri='vless://link'))
        self.assertEqual(egress_access.result(self.store, job_id), dict(uri='vless://link'))

    def test_cancelled_and_expired_failures_keep_nothing(self):
        cancelled = self.intent(self.job('egress_access', 'cancelled'))
        recent = self.intent(self.job('egress_access', 'failed'))
        old_id = self.job('egress_access', 'failed')
        self.age(old_id, RESUME_SECONDS + 60)
        old = self.intent(old_id)
        sweep_disk(self.store)
        self.assertFalse(cancelled.exists())
        self.assertTrue(recent.exists())
        self.assertFalse(old.exists())
        self.assertEqual(self.store.request(dict(version=1, action='resume', id=old_id))['code'], 'conflict')


class VersionTests(Base):
    def setUp(self):
        super().setUp()
        self.base = self.directory / 'components'
        patcher = patch('components.BASE', self.base)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.versions = self.base / 'trusttunnel' / 'versions'
        self.versions.mkdir(parents=True, mode=0o755)
        os.chmod(self.base, 0o755)
        os.chmod(self.base / 'trusttunnel', 0o755)

    def version(self, letter):
        path = self.versions / (letter * 64)
        path.mkdir(mode=0o755)
        (path / 'manifest.json').write_text('{}')
        return letter * 64

    def install(self, status, previous, target, created=None):
        job_id = self.job('component_install', status, created=created, component='trusttunnel')
        work = self.directory / ('component-' + job_id)
        work.mkdir()
        (work / 'plan.json').write_text(json.dumps(dict(previous=previous and dict(release=previous))))
        if target:
            (work / 'target.json').write_text(json.dumps(dict(release=target)))
        return job_id

    def point(self, release):
        os.symlink('versions/' + release, self.base / 'trusttunnel' / 'current')

    def test_keeps_the_current_and_the_previous_version(self):
        a, b, c, d = (self.version(x) for x in 'abcd')
        self.install('succeeded', None, a, created=1)
        self.install('succeeded', a, b, created=2)
        self.install('succeeded', b, c, created=3)
        self.point(c)
        (self.versions / ('.' + 'f' * 32)).mkdir()  # A staging copy no job owns.
        components.prune_versions(self.store, 'trusttunnel')
        self.assertEqual(sorted(p.name for p in self.versions.iterdir()), [b, c])

    def test_a_partly_applied_install_keeps_what_it_may_switch_back_to(self):
        a, b, c = (self.version(x) for x in 'abc')
        self.install('succeeded', None, b, created=1)
        self.install('partially_applied', a, c, created=2)
        self.point(b)
        components.prune_versions(self.store, 'trusttunnel')
        self.assertEqual(sorted(p.name for p in self.versions.iterdir()), [a, b, c])

    def test_unknown_history_removes_nothing(self):
        a, b = self.version('a'), self.version('b')
        self.point(b)
        components.prune_versions(self.store, 'trusttunnel')
        self.assertEqual(sorted(p.name for p in self.versions.iterdir()), [a, b])


if __name__ == '__main__':
    unittest.main()


class ClosedWindowTests(Base):
    def window(self, status, **info):
        job_id = self.job('component_upgrade_apply', status)
        work = self.directory / ('upgrade-' + job_id)
        work.mkdir()
        path = work / 'deadman.json'
        path.write_text(json.dumps(dict(id=job_id, deadline=0, **info)))
        os.utime(path, (1, 1))
        return work

    def test_old_closed_windows_go_open_or_unsettled_ones_stay(self):
        from component_upgrade import drop_closed_windows
        confirmed = self.window('succeeded', confirmed=True)
        rolled_back = self.window('failed', rolledBack=True)
        unsettled = self.window('succeeded', rolledBack=True)  # Recovery settles it first.
        failed = self.window('needs_attention', rollbackFailed=True)
        waiting = self.window('succeeded', confirmed=False)
        with_backup = self.window('succeeded', confirmed=True)
        (with_backup / 'backup').mkdir()
        drop_closed_windows(self.store, time.time())
        self.assertFalse(confirmed.exists())
        self.assertFalse(rolled_back.exists())
        for kept in (unsettled, failed, waiting, with_backup):
            self.assertTrue(kept.exists(), kept.name)

    def test_a_recent_window_stays(self):
        from component_upgrade import drop_closed_windows
        work = self.window('succeeded', confirmed=True)
        drop_closed_windows(self.store, 0)
        self.assertTrue(work.exists())


class CapacityTests(Base):
    def test_full_history_of_record_jobs_frees_old_superseded_ones(self):
        from contract import SCHEMA
        old = time.time() - 2 * 30 * 86400
        with patch.dict(SCHEMA, maxJobs=10, pageSize=2):
            first = self.job('component_install', 'succeeded', created=old, component='amneziawg')
            superseded = [self.job('component_install', 'failed', created=old + n, component='amneziawg') for n in range(1, 6)]
            panel = self.job('panel_install', 'succeeded', created=old)
            harden = self.job('ssh_harden', 'succeeded', created=old)
            newest = self.job('component_install', 'failed', created=old + 10, component='amneziawg')
            window = self.job('component_upgrade_apply', 'succeeded', created=old)
            (self.directory / ('upgrade-' + window)).mkdir()
            work = self.directory / ('component-' + superseded[0])
            work.mkdir()
            self.assertEqual(self.store.request(dict(version=1, action='submit', id='f' * 32, kind='diagnostic',
                                                     count=1, interval=1))['code'], 'ok')
        left = {r[0] for r in self.store.db.execute('SELECT id FROM jobs')}
        # Down to maxJobs - pageSize: the oldest superseded installs went.
        self.assertEqual(len(left), 9)
        for kept in (first, panel, harden, newest, window):
            self.assertIn(kept, left)
        self.assertNotIn(superseded[0], left)
        self.assertFalse(work.exists())


class RunnerVersionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name) / 'lib' / 'antirkn-runner'
        for number in range(1, 7):
            (self.base / ('v%d' % number)).mkdir(parents=True)
            (self.base / ('v%d' % number) / 'runner.py').write_text('')

    def tearDown(self):
        self.temp.cleanup()

    def names(self):
        return sorted(p.name for p in self.base.iterdir())

    def test_keeps_current_previous_and_referenced(self):
        from runner import prune_runner_versions
        prune_runner_versions(self.base, current='v5', references={'v2'})
        self.assertEqual(self.names(), ['v2', 'v4', 'v5', 'v6'])

    def test_references_come_from_units_hooks_and_processes(self):
        from runner import runner_references
        root = Path(self.temp.name)
        (root / 'units').mkdir()
        (root / 'units' / 'antirkn-client-egress.service').write_text(
            'ExecStart=/usr/bin/python3 -I /usr/local/lib/antirkn-runner/v3/egress_network.py\n')
        (root / 'awg').mkdir()
        (root / 'awg' / 'ar0.conf').write_text('PostUp = /usr/bin/python3 -I /usr/local/lib/antirkn-runner/v12/awg_network.py up ar0\n')
        (root / 'proc' / '42').mkdir(parents=True)
        (root / 'proc' / '42' / 'cmdline').write_bytes(b'/usr/bin/python3\0-I\0/usr/local/lib/antirkn-runner/v7/component_upgrade.py\0')
        self.assertEqual(runner_references((root / 'units', root / 'awg', root / 'missing'), root / 'proc'), {'v3', 'v12', 'v7'})


class CertificateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def test_rotated_logs_above_the_limit_go(self):
        import tt_certificates as certificates
        logs = self.root / 'logs'
        logs.mkdir()
        for name in ['letsencrypt.log'] + ['letsencrypt.log.%d' % n for n in range(1, 15)]:
            (logs / name).write_text('')
        certificates.prune_logs(logs)
        self.assertEqual(len(list(logs.iterdir())), 1 + certificates.LOG_BACKUPS)
        self.assertTrue((logs / 'letsencrypt.log.10').exists())
        self.assertFalse((logs / 'letsencrypt.log.11').exists())

    def test_only_the_active_and_replaced_pairs_stay(self):
        import tt_certificates as certificates
        names = ['pair-' + c * 64 for c in 'abc']
        for name in names + ['.pair-' + 'd' * 64 + '.staging', 'acme', 'links']:
            (self.root / name).mkdir()
        os.symlink(names[2], self.root / 'current')
        os.symlink(names[0], self.root / ('.current-' + '0' * 16))
        certificates.prune_generations(self.root, {names[2], names[1]})
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), ['acme', 'current', 'links'] + names[1:])

    def test_trusttunnel_removal_takes_its_certificates_and_timer(self):
        import subprocess
        import protocol_remove as removal
        from tt_common import CERT_ROOT
        present = {CERT_ROOT, Path('/etc/systemd/system/antirkn-tt-certificates.timer'),
                   Path('/etc/systemd/system/antirkn-tt-certificates.service')}
        empty = subprocess.CompletedProcess([], 0, b'', b'')
        with patch.object(removal, 'exists', side_effect=lambda p: Path(p) in present), \
             patch.object(removal, 'run', return_value=empty), \
             patch.object(removal, 'unit_fragment', side_effect=lambda unit: Path('/etc/systemd/system') / unit), \
             patch.object(removal, 'path_state', return_value='state'), \
             patch.object(removal.Path, 'glob', return_value=[]), \
             patch('tt_external.definitions', return_value=[]), \
             patch.object(removal.shutil, 'which', return_value=None):
            record = removal.discover('trusttunnel')
        self.assertEqual(record['units'], ['antirkn-tt-certificates.service', 'antirkn-tt-certificates.timer'])
        self.assertEqual(record['paths'][str(CERT_ROOT)], 'certificates')
        self.assertIn('/etc/systemd/system/antirkn-tt-certificates.timer', record['paths'])
