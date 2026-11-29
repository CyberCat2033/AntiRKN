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
        self.assertEqual(self.store.request(dict(version=1, action='resume', id=job_id))['code'], 'ok')

    def test_old_failed_install_expires_and_is_no_longer_resumable(self):
        job_id = self.job('component_install', 'failed', component='amneziawg')
        self.age(job_id, RESUME_SECONDS + 60)
        work = self.component_work(job_id)
        slim_finished_jobs(self.store)
        self.assertEqual(sorted(p.name for p in work.iterdir()), ['expired', 'plan.json'])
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
