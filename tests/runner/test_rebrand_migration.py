"""rebrand-legacy: the one-off move of a server to the new name (stage B of
docs/rebrand-tunhub.md). Removed with rebrand_migration.py in stage D."""
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import rebrand_migration as rm
import traffic

OLD = rm.OLD
RID = 'c' * 32


def sha(data):
    return hashlib.sha256(data).hexdigest()


class RebrandMigrationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        r = self.root
        self.units = r / 'systemd'
        (self.units / 'multi-user.target.wants').mkdir(parents=True)
        renamed = tuple((r / ('%s-%s' % (OLD, n)), r / ('tunhub-' + n)) for n in ('state', 'components', 'bin-lib'))
        self.state = renamed[0][1]
        patches = dict(UNITS=self.units, LEGACY_LIB=r / ('lib-' + OLD), STATE=self.state,
                       PLAN=r / ('lib-' + OLD) / 'plan.json', RENAMED=renamed,
                       TREES=tuple(new for _, new in renamed), FLAT=(self.units, r / 'bin'), CONTENT=(self.units, r / 'bin'),
                       FILES=(r / 'sshd_config',), UFW_RULES=())
        for name, value in patches.items():
            p = patch.object(rm, name, value)
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self.tmp.cleanup)
        self.calls = []
        def systemctl(*args, check=True):
            self.calls.append(args)
            if args[0] == 'list-units':
                return MagicMock(stdout=('%s-awg@ar1.service loaded active running x\n'
                                         '%s-tt@%s.service loaded failed failed x\n' % (OLD, OLD, RID)).encode())
            return MagicMock(returncode=0)
        for name, value in (('systemctl', systemctl), ('run', MagicMock())):
            p = patch.object(rm, name, value)
            p.start()
            self.addCleanup(p.stop)
        for name in ('panel', 'firewall', 'ufw', 'accounts'):
            p = patch.object(rm.Migration, name, lambda *a: None)
            p.start()
            self.addCleanup(p.stop)

    def server(self):
        """A small server as an old runner leaves it."""
        r, old_state, old_components = self.root, self.root / (OLD + '-state'), self.root / (OLD + '-components')
        (r / ('lib-' + OLD)).mkdir()
        old_state.mkdir()
        (old_components / 'trusttunnel' / RID).mkdir(parents=True)
        (old_components / 'current-target').mkdir()
        os.symlink(str(old_components / 'current-target'), str(old_components / 'current'))
        old = hashlib.sha256((OLD + '-tt-metrics/' + RID).encode()).digest()
        old_address = '127.%d.%d.%d' % (old[0], old[1], 1 + old[2] % 254)
        vpn = ('[metrics]\naddress = "%s:1987"\n[[client]]\nusername = "_%s_no_clients"\n' % (old_address, OLD)).encode()
        (old_components / 'trusttunnel' / RID / 'vpn.toml').write_bytes(vpn)
        record = dict(hashes=[sha(vpn)], unit='%s-tt@%s.service' % (OLD, RID))
        (old_state / 'record.json').write_text(json.dumps(record))
        (old_state / ('.x.%s-tmp' % OLD)).write_bytes(b'')
        db = sqlite3.connect(str(old_state / 'jobs.sqlite'))
        db.execute('CREATE TABLE tt_resources (id TEXT PRIMARY KEY, data TEXT)')
        db.execute('CREATE TABLE jobs (id TEXT, request TEXT, checkpoint INTEGER)')
        db.execute('INSERT INTO tt_resources VALUES (?, ?)', (RID, json.dumps(dict(hashes=[sha(vpn)]))))
        db.execute('INSERT INTO jobs VALUES (?, ?, 3)', ('j', json.dumps(dict(
            remark='AntiRKN:w:r', path='/%s/' % OLD, certificate='/etc/%s-own/a.crt' % OLD))))  # rebrand-legacy
        db.commit()
        db.close()
        unit = ('ExecStart=/usr/bin/python3 -I /usr/local/lib/%s-runner/v94/awg_network.py up\n'
                'Description=AntiRKN x\n' % OLD).encode()  # rebrand-legacy
        (self.units / ('%s-awg@.service' % OLD)).write_bytes(unit)
        os.symlink(str(self.units / ('%s-awg@.service' % OLD)),
                   str(self.units / 'multi-user.target.wants' / ('%s-awg@ar1.service' % OLD)))
        (r / 'bin').mkdir()
        os.symlink(str(old_components / 'current'), str(r / 'bin' / 'awg'))
        (r / 'sshd_config').write_bytes(b'# AntiRKN SSH access policy\nPort 22\n')  # rebrand-legacy
        return vpn, traffic.metrics_address(RID)[0]

    def test_moves_names_content_links_and_hashes(self):
        vpn, address = self.server()
        rm.Migration('v108').migrate()
        components, state = self.root / 'tunhub-components', self.state
        self.assertFalse((self.root / (OLD + '-components')).exists())
        new_vpn = (components / 'trusttunnel' / RID / 'vpn.toml').read_bytes()
        self.assertIn(('"%s:1987"' % address).encode(), new_vpn)
        self.assertIn(b'_tunhub_no_clients', new_vpn)
        record = json.loads((state / 'record.json').read_text())
        self.assertEqual(record, dict(hashes=[sha(new_vpn)], unit='tunhub-tt@%s.service' % RID))
        self.assertTrue((state / '.x.tunhub-tmp').exists())
        db = sqlite3.connect(str(state / 'jobs.sqlite'))
        self.assertEqual(json.loads(db.execute('SELECT data FROM tt_resources').fetchone()[0]), dict(hashes=[sha(new_vpn)]))
        # The runner's own names change; what the user chose stays.
        self.assertEqual(db.execute('SELECT request, checkpoint FROM jobs').fetchone(), (json.dumps(dict(
            remark='TunHub:w:r', path='/%s/' % OLD, certificate='/etc/%s-own/a.crt' % OLD)), 3))
        db.close()
        unit = (self.units / 'tunhub-awg@.service').read_bytes()
        self.assertEqual(unit, b'ExecStart=/usr/bin/python3 -I /usr/local/lib/tunhub-runner/v108/awg_network.py up\n'
                               b'Description=TunHub x\n')
        self.assertEqual(os.readlink(str(components / 'current')), str(components / 'current-target'))
        self.assertEqual(os.readlink(str(self.root / 'bin' / 'awg')), str(components / 'current'))
        self.assertEqual((self.root / 'sshd_config').read_bytes(), b'# TunHub SSH access policy\nPort 22\n')
        self.assertEqual(list((self.units / 'multi-user.target.wants').iterdir()), [])
        self.assertIn(('stop', '%s-awg@ar1.service' % OLD), self.calls)
        self.assertIn(('enable', 'tunhub-awg@ar1.service'), self.calls)
        self.assertIn(('start', 'tunhub-awg@ar1.service'), self.calls)
        self.assertNotIn(('start', 'tunhub-tt@%s.service' % RID), self.calls)
        self.assertEqual(json.loads(rm.PLAN.read_text())['failed'], [])

    def test_a_second_run_changes_nothing(self):
        self.server()
        rm.Migration('v108').migrate()
        before = {p: p.read_bytes() for p in self.root.rglob('*') if p.is_file() and not p.is_symlink()}
        rm.Migration('v108').migrate()
        after = {p: p.read_bytes() for p in self.root.rglob('*') if p.is_file() and not p.is_symlink()}
        self.assertEqual({k: v for k, v in after.items() if k != rm.PLAN}, {k: v for k, v in before.items() if k != rm.PLAN})

    def test_a_taken_new_name_is_a_conflict(self):
        self.server()
        (self.root / 'tunhub-components').mkdir()
        with self.assertRaises(OSError):
            rm.Migration('v108').migrate()


if __name__ == '__main__':
    unittest.main()
