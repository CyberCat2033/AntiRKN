import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import traffic
from runner import Store

W, OTHER = 'a' * 32, 'f' * 32
NOV = time.mktime((2026, 11, 15, 12, 0, 0, 0, 0, 0)) - time.timezone
DEC = NOV + 30 * 86400


def save(store, table, rid, data):
    with store.db:
        store.db.execute('INSERT INTO %s VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data' % table,
                         (rid, json.dumps(data)))


class FoldTests(unittest.TestCase):
    def test_first_reading_is_total_only_then_deltas_go_to_the_month(self):
        e = {}
        self.assertTrue(traffic.fold(e, ('1', 100, 10), NOV))
        self.assertEqual((e['t'], e['m']), ([100, 10], {}))
        traffic.fold(e, ('1', 150, 30), NOV + 60)
        self.assertEqual((e['t'], e['m']), ([150, 30], {'2026-11': [50, 20]}))
        traffic.fold(e, ('1', 160, 30), DEC)
        self.assertEqual(e['m'], {'2026-11': [50, 20], '2026-12': [10, 0]})

    def test_new_counter_of_a_known_resource_belongs_to_the_month(self):
        e = {}
        self.assertTrue(traffic.fold(e, ('1', 70, 7), NOV, known=True))
        self.assertEqual((e['t'], e['m']), ([70, 7], {'2026-11': [70, 7]}))

    def test_counter_restart_counts_the_whole_reading(self):
        e = {}
        traffic.fold(e, ('1', 1000, 1000), NOV)
        traffic.fold(e, ('1', 40, 2000), NOV + 60)  # Smaller download: restarted.
        self.assertEqual(e['m']['2026-11'], [40, 2000])
        traffic.fold(e, ('2', 5000, 5000), NOV + 120)  # New epoch, larger values.
        self.assertEqual(e['m']['2026-11'], [5040, 7000])
        self.assertEqual(e['t'], [6040, 8000])

    def test_a_generation_first_known_continues_the_counters(self):
        e = {}
        traffic.fold(e, (None, 100, 10), NOV)  # A ledger from before generations.
        traffic.fold(e, ('c/1', 150, 30), NOV + 60, generations_added=True)
        self.assertEqual((e['t'], e['m']), ([150, 30], {'2026-11': [50, 20]}))
        # Then a replacement counts whole.
        traffic.fold(e, ('c/2', 20, 140), NOV + 120, generations_added=True)
        self.assertEqual(e['m']['2026-11'], [70, 160])

    def test_only_awg_continues_a_first_generation(self):
        # TT and VLESS epochs are never None after a known one: a None one
        # followed by an epoch is a new invocation there, counted whole.
        e = {}
        traffic.fold(e, (None, 100, 10), NOV)
        traffic.fold(e, ('7', 150, 30), NOV + 60)
        self.assertEqual(e['m']['2026-11'], [150, 30])

    def test_a_host_network_container_moves_to_the_interface_index(self):
        # A v91/v92 ledger kept the container's id/start; the interface index
        # read now continues it, and only a later index change restarts.
        e = {}
        traffic.fold(e, ('c/1', 100, 10), NOV)
        traffic.fold(e, ('7', 150, 30), NOV + 60, generations_added=True)
        self.assertEqual((e['t'], e['m']), ([150, 30], {'2026-11': [50, 20]}))
        traffic.fold(e, ('8', 20, 40), NOV + 120, generations_added=True)
        self.assertEqual(e['m']['2026-11'], [70, 60])

    def test_unchanged_reading_does_not_rewrite(self):
        e = {}
        traffic.fold(e, (None, 5, 5), NOV)
        self.assertFalse(traffic.fold(e, (None, 5, 5), NOV + 60))
        self.assertTrue(traffic.fold(e, (None, 5, 5), NOV + 2 * 86400))  # Keeps "seen" fresh.

    def test_prune_keeps_twelve_months_and_forgets_long_unseen(self):
        ledger = {'a': {'s': DEC, 't': [9, 9], 'm': {'2025-12': [1, 1], '2025-11': [1, 1], '2026-12': [1, 1]}},
                  'b': {'s': DEC - 401 * 86400, 't': [1, 1], 'm': {}}}
        self.assertTrue(traffic.prune(ledger, DEC))
        self.assertEqual(list(ledger), ['a'])
        self.assertEqual(sorted(ledger['a']['m']), ['2026-12'])  # 2025-12 is 13 months back.
        self.assertEqual(ledger['a']['t'], [9, 9])


class ParseTests(unittest.TestCase):
    def test_metrics_per_user_directions_and_escapes(self):
        text = '\n'.join([
            # Upstream HELP says "uploaded"; the endpoint counts peer -> client as inbound.
            '# HELP inbound_traffic_bytes_per_user Total number of bytes uploaded per user',
            'inbound_traffic_bytes_per_user{username="alice"} 100',
            'outbound_traffic_bytes_per_user{username="alice"} 900',
            'outbound_traffic_bytes_per_user{protocol_type="h2",username="b\\"o\\\\b"} 7 1700000000000',
            'inbound_traffic_bytes_per_user{username="b\\"o\\\\b"} 0',
            'outbound_traffic_bytes{protocol_type="h2"} 99999',
            'client_sessions_per_user{username="alice",protocol_type="h2"} 3'])
        self.assertEqual(traffic.parse_metrics(text), {'alice': [100, 900], 'b"o\\b': [0, 7]})

    def test_transfer_output(self):
        self.assertEqual(traffic.parse_transfer('K1=\t10\t20\nbad line\nK2=\t0\t5\n'),
                         {'K1=': (10, 20), 'K2=': (0, 5)})

    def test_metrics_address_is_loopback_and_per_endpoint(self):
        a, b = traffic.metrics_address('1' * 32), traffic.metrics_address('2' * 32)
        self.assertNotEqual(a, b)
        self.assertTrue(traffic.loopback(a[0]) and a[0].startswith('127.'))
        self.assertEqual(a, traffic.metrics_address('1' * 32))
        self.assertFalse(traffic.loopback('0.0.0.0') or traffic.loopback('10.0.0.1'))


class ReviewTests(unittest.TestCase):
    def test_one_direction_only_is_left_out(self):
        text = 'inbound_traffic_bytes_per_user{username="a"} 5\noutbound_traffic_bytes_per_user{username="b"} 1\ninbound_traffic_bytes_per_user{username="b"} 2\n'
        self.assertEqual(traffic.parse_metrics(text), {'b': [2, 1]})

    def test_damaged_entry_is_dropped_alone(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'traffic.json'
            good = dict(w=W, t=[1, 2], s=5, m={'2026-11': [1, 2]}, l=[1, 2])
            path.write_text(json.dumps(dict(version=1, entries={'vless/r/u': good, 'awg/r/u': None, 'tt/r/u': dict(t='x')},
                                            resources={'vless/r': 5, 'bad': 'x'})))
            path.chmod(0o600)
            entries, resources, _ = traffic.load(path)
        self.assertEqual((list(entries), resources), (['vless/r/u'], {'vless/r': 5}))

    def test_version_one_ledger_gets_trusttunnel_directions_swapped(self):
        def entry():
            return dict(w=W, t=[1, 20], s=5, m={'2026-11': [1, 20], '2026-10': [0, 3]}, l=[1, 20])
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'traffic.json'
            for version, expected in [(1, [20, 1]), (2, [1, 20])]:
                path.write_text(json.dumps(dict(version=version, entries={'tt/r/u': entry(), 'awg/r/u': entry()}, resources={})))
                path.chmod(0o600)
                entries, _, _ = traffic.load(path)
                tt, awg = entries['tt/r/u'], entries['awg/r/u']
                self.assertEqual((tt['t'], tt['l'], tt['m']['2026-11'], tt['m']['2026-10']),
                                 (expected, expected, expected, [0, 3] if version == 2 else [3, 0]))
                self.assertEqual((awg['t'], awg['l']), ([1, 20], [1, 20]))
            path.write_text(json.dumps(dict(version=3, entries={'tt/r/u': entry()}, resources={})))
            self.assertEqual(traffic.load(path), ({}, {}, None))

    def test_live_resource_is_never_forgotten(self):
        old = DEC - 500 * 86400
        ledger = {'awg/r/u': dict(t=[9, 9], s=old, m={}), 'awg/gone/u': dict(t=[1, 1], s=old, m={})}
        seen = {'awg/r': old, 'awg/gone': old}
        traffic.prune(ledger, DEC, seen, {'awg/r'})
        self.assertEqual((list(ledger), list(seen)), (['awg/r/u'], ['awg/r']))

    def test_metrics_port_avoids_the_endpoint_port(self):
        self.assertEqual(traffic.metrics_address('1' * 32, 443)[1], 1987)
        self.assertEqual(traffic.metrics_address('1' * 32, 1987)[1], 1988)

    def test_redirect_and_error_status_are_not_followed(self):
        import http.server, threading

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(302); self.send_header('Location', 'http://192.0.2.1/metrics'); self.end_headers()

            def log_message(self, *args):
                pass
        server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with self.assertRaises(traffic.Unavailable):
                traffic.fetch_metrics('127.0.0.1', server.server_address[1])
        finally:
            server.shutdown(); server.server_close()


class LedgerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
        self.panel = self.root / 'x-ui.db'
        db = sqlite3.connect(self.panel)
        db.execute('CREATE TABLE client_traffics (id INTEGER PRIMARY KEY, inbound_id INTEGER, email TEXT, up INTEGER, down INTEGER)')
        db.commit(); db.close()
        patcher = patch('panel_discovery.databases', lambda: [(self.panel, 'systemd')])
        patcher.start(); self.addCleanup(patcher.stop)
        self.addCleanup(self.temp.cleanup)
        self.addCleanup(self.store.close)
        self.vless = 'b' * 32
        save(self.store, 'vless_resources', self.vless, dict(workspaceId=W, spec=dict(id=self.vless, enabled=True, deleted=False),
             clients=[dict(id='u1'), dict(id='u2')]))
        save(self.store, 'vless_resources', 'c' * 32, dict(workspaceId=W, spec=dict(id='c' * 32, enabled=True, deleted=False), clients=[]))

    def panel_rows(self, *rows):
        db = sqlite3.connect(self.panel)
        db.execute('DELETE FROM client_traffics')
        db.executemany('INSERT INTO client_traffics (id, inbound_id, email, up, down) VALUES (?,1,?,?,?)', rows)
        db.commit(); db.close()

    def user(self, result, protocol, rid, uid):
        r = next(r for r in result['resources'] if r['protocol'] == protocol and r['id'] == rid)
        return r, next((u for u in r['users'] if u['id'] == uid), None)

    def test_vless_from_panel_database_by_managed_email(self):
        email = 'ar_' + self.vless + '_'
        self.panel_rows((1, email + 'u1', 10, 100), (2, 'foreign@x', 5, 5), (3, 'ar_' + 'd' * 32 + '_u1', 7, 7))
        traffic.read(self.store, W, now=NOV)
        self.panel_rows((1, email + 'u1', 15, 300), (4, email + 'u2', 1, 2))
        result = traffic.read(self.store, W, now=NOV + 900)
        r, u1 = self.user(result, 'vless', self.vless, 'u1')
        self.assertEqual(r['state'], 'ok')
        self.assertEqual((u1['down'], u1['up'], u1['months']), (300, 15, [dict(month='2026-11', down=200, up=5)]))
        # u2 appeared after the resource was first read: its traffic is this month's.
        self.assertEqual(self.user(result, 'vless', self.vless, 'u2')[1]['months'], [dict(month='2026-11', down=2, up=1)])
        self.assertNotIn('c' * 32, [r['id'] for r in result['resources']])  # Internal inbound, no clients.
        # A deleted client row keeps the ledger; re-created it starts a new epoch.
        self.panel_rows((4, email + 'u2', 1, 2))
        traffic.read(self.store, W, now=NOV + 1800)
        self.panel_rows((5, email + 'u1', 1, 50), (4, email + 'u2', 1, 2))
        u1 = self.user(traffic.read(self.store, W, now=NOV + 2700), 'vless', self.vless, 'u1')[1]
        self.assertEqual(u1['months'], [dict(month='2026-11', down=250, up=6)])
        self.assertEqual(json.loads((self.root / 'traffic.json').read_text())['version'], 2)

    def test_workspace_filter_and_forgotten_resources(self):
        save(self.store, 'vless_resources', 'e' * 32, dict(workspaceId=OTHER, spec=dict(id='e' * 32, enabled=True, deleted=False),
             clients=[dict(id='u9')]))
        self.panel_rows((1, 'ar_' + self.vless + '_u1', 1, 1), (2, 'ar_' + 'e' * 32 + '_u9', 1, 1))
        traffic.read(self.store, W, now=NOV)
        ids = [r['id'] for r in traffic.read(self.store, W, now=NOV + 1)['resources']]
        self.assertEqual(ids, [self.vless])
        with self.store.db:
            self.store.db.execute('DELETE FROM vless_resources WHERE id=?', (self.vless,))
        result = traffic.read(self.store, W, now=NOV + 2)
        self.assertEqual([(r['id'], r['state']) for r in result['resources']], [(self.vless, 'gone')])
        self.assertEqual([r['id'] for r in traffic.read(self.store, OTHER, now=NOV + 3)['resources']], ['e' * 32])

    def test_unreadable_panel_disabled_and_tt_without_metrics(self):
        self.panel.unlink()
        save(self.store, 'awg_resources', '1' * 32, dict(workspaceId=W, spec=dict(id='1' * 32, enabled=False, deleted=False), clients=[]))
        tt_root = self.root / 'tt'
        (tt_root / ('2' * 32)).mkdir(parents=True)
        (tt_root / ('2' * 32) / 'vpn.toml').write_text('listen_address = "0.0.0.0:443"\n')
        save(self.store, 'tt_resources', '2' * 32, dict(workspaceId=W, spec=dict(id='2' * 32, enabled=True, deleted=False),
             clients=[dict(id='u1', username='alice')]))
        with patch('tt_common.ROOT', tt_root), patch('tt.ROOT', tt_root), patch('tt_common.read', lambda p, owner_uid=0: Path(p).read_bytes()):
            states = {r['protocol']: r['state'] for r in traffic.read(self.store, W, now=NOV)['resources']}
        self.assertEqual(states, {'vless': 'unavailable', 'awg': 'disabled', 'tt': 'off'})

    def test_tt_metrics_and_awg_transfer(self):
        tt_root = self.root / 'tt'
        (tt_root / ('2' * 32)).mkdir(parents=True)
        (tt_root / ('2' * 32) / 'vpn.toml').write_text('[metrics]\naddress = "127.0.0.1:1987"\nper_client_metrics = true\n')
        save(self.store, 'tt_resources', '2' * 32, dict(workspaceId=W, spec=dict(id='2' * 32, enabled=True, deleted=False),
             clients=[dict(id='u1', username='alice')]))
        save(self.store, 'awg_resources', '1' * 32, dict(workspaceId=W, spec=dict(id='1' * 32, enabled=True, deleted=False),
             clients=[dict(id='u1', publicKey='K1=')]))
        seen = []

        class Out:
            def __init__(self, data): self.stdout = data

        def run(argv, **kwargs):
            seen.append(argv)
            if argv[-1] == 'transfer':
                return Out(b'K1=\t500\t70\n')  # rx 500 from the client, tx 70 to it.
            return Out(b'inv-1\n')
        with patch('tt_common.ROOT', tt_root), patch('tt.ROOT', tt_root), patch('tt_common.read', lambda p, owner_uid=0: Path(p).read_bytes()), patch('sysutil.run', run), \
                patch.object(traffic, 'fetch_metrics', lambda host, port: {'alice': [900, 100]}) as _, \
                patch.object(traffic.Path, 'read_text', lambda self: '7\n'):
            result = traffic.read(self.store, W, now=NOV)
        tt_user = self.user(result, 'tt', '2' * 32, 'u1')[1]
        awg_user = self.user(result, 'awg', '1' * 32, 'u1')[1]
        self.assertEqual((tt_user['down'], tt_user['up']), (900, 100))
        self.assertEqual((awg_user['down'], awg_user['up']), (70, 500))
        self.assertTrue(any(a[-1] == 'transfer' for a in seen))

    def test_container_awg_replacement_is_a_new_generation(self):
        saved = dict(adopted=True, clients=[dict(id='u1', publicKey='K1=')])
        started, transfers, seen = ['2026-11-01T00:00:00Z'], [], []

        class Out:
            def __init__(self, data): self.stdout = data

        def run(argv, **kwargs):
            seen.append(argv[1])
            if argv[1] == 'inspect':
                return Out(('bridge|' + 'c' * 64 + '/' + started[0] + '\n').encode())
            return Out(transfers.pop(0))

        def reading():
            with patch('managed_existing.source_of', lambda *a: dict(name='awg0', container='c' * 64)), \
                    patch.object(traffic.shutil, 'which', lambda name: '/usr/bin/docker'), patch('sysutil.run', run):
                return traffic.read_awg(self.store, '1' * 32, saved)['u1']

        e = {}
        # The (10, 100) then (20, 140) readings of the report, rx first.
        transfers.append(b'K1=\t100\t10\n'); traffic.fold(e, reading(), NOV)
        started[0] = '2026-11-02T00:00:00Z'  # Container replaced: larger new counters.
        transfers.append(b'K1=\t140\t20\n'); traffic.fold(e, reading(), NOV + 60)
        self.assertEqual(e['t'], [30, 240])
        self.assertEqual(seen, ['inspect', 'exec', 'inspect'] * 2)
        # Replaced during the read: which counters is unknown.
        def restart_during_read(argv, **kwargs):
            if argv[1] == 'exec': started[0] = '2026-11-03T00:00:00Z'
            return run(argv, **kwargs)
        transfers.append(b'K1=\t1\t1\n')
        with patch('managed_existing.source_of', lambda *a: dict(name='awg0', container='c' * 64)), \
                patch.object(traffic.shutil, 'which', lambda name: '/usr/bin/docker'), \
                patch('sysutil.run', restart_during_read), self.assertRaises(traffic.Unavailable):
            traffic.read_awg(self.store, '1' * 32, saved)

    def test_host_network_awg_uses_the_host_interface_index(self):
        saved = dict(adopted=True, clients=[dict(id='u1', publicKey='K1=')])
        index, transfers = ['7'], [b'K1=\t100\t10\n', b'K1=\t140\t20\n']

        class Out:
            def __init__(self, data): self.stdout = data

        def run(argv, **kwargs):
            if argv[1] == 'inspect':
                return Out(b'host|' + b'c' * 64 + b'/2026-11-01T00:00:00Z\n')
            return Out(transfers.pop(0))

        def reading():
            with patch('managed_existing.source_of', lambda *a: dict(name='awg0', container='c' * 64)), \
                    patch.object(traffic.shutil, 'which', lambda name: '/usr/bin/docker'), patch('sysutil.run', run), \
                    patch.object(traffic, 'ifindex', lambda name: index[0]):
                return traffic.read_awg(self.store, '1' * 32, saved)['u1']

        self.assertEqual(reading(), ('7', 10, 100))
        index[0] = '9'  # The interface was re-created by the container.
        self.assertEqual(reading(), ('9', 20, 140))


        self.panel_rows((1, 'ar_' + self.vless + '_u1', 1, 2))
        response = self.store.request(dict(version=1, action='traffic_read', id=W))
        self.assertEqual(response['code'], 'ok')
        self.assertEqual(response['traffic']['resources'][0]['users'][0]['down'], 2)
        with self.assertRaises(ValueError):  # No workspace: rejected by the contract.
            self.store.request(dict(version=1, action='traffic_read'))

    def created(self, rid, **more):
        save(self.store, 'vless_resources', rid, dict(workspaceId=W, spec=dict(id=rid, enabled=True, deleted=False),
             clients=[dict(id='u1')], **more))

    def test_resource_created_between_samples_is_this_months(self):
        # 2026-12-01: a client connected before the first sample of a new
        # resource, and "all time" showed more than the only month.
        traffic.read(self.store, W, now=NOV)
        new = 'd' * 32
        self.created(new)
        self.panel_rows((1, 'ar_' + new + '_u1', 3, 40))
        u1 = self.user(traffic.read(self.store, W, now=NOV + 900), 'vless', new, 'u1')[1]
        self.assertEqual((u1['down'], u1['months']), (40, [dict(month='2026-11', down=40, up=3)]))

    def test_resource_created_unreadable_is_still_this_months(self):
        traffic.read(self.store, W, now=NOV)
        new = 'd' * 32
        self.created(new)
        panel = self.panel.read_bytes()
        self.panel.unlink()
        traffic.read(self.store, W, now=NOV + 900)
        self.panel.write_bytes(panel)
        self.panel_rows((1, 'ar_' + new + '_u1', 3, 40))
        u1 = self.user(traffic.read(self.store, W, now=NOV + 1800), 'vless', new, 'u1')[1]
        self.assertEqual(u1['months'], [dict(month='2026-11', down=40, up=3)])

    def test_adopted_or_older_than_the_listing_stays_total_only(self):
        # A ledger written before resources were listed says nothing of what
        # was created since; an adopted resource has a history of its own.
        self.panel_rows((1, 'ar_' + self.vless + '_u1', 3, 40))
        path = self.root / 'traffic.json'
        path.write_text(json.dumps(dict(version=2, entries={}, resources={})))
        path.chmod(0o600)
        self.assertEqual(self.user(traffic.read(self.store, W, now=NOV), 'vless', self.vless, 'u1')[1]['months'], [])
        new = 'd' * 32
        self.created(new, adopted=True)
        self.panel_rows((1, 'ar_' + self.vless + '_u1', 3, 40), (2, 'ar_' + new + '_u1', 5, 60))
        u1 = self.user(traffic.read(self.store, W, now=NOV + 900), 'vless', new, 'u1')[1]
        self.assertEqual((u1['down'], u1['months']), (60, []))

    def test_damaged_ledger_restarts_accounting(self):
        (self.root / 'traffic.json').write_text('{broken')
        (self.root / 'traffic.json').chmod(0o600)
        self.panel_rows((1, 'ar_' + self.vless + '_u1', 1, 2))
        self.assertEqual(traffic.read(self.store, W, now=NOV)['resources'][0]['users'][0]['down'], 2)


    def month(self, uid='u1', now=NOV + 86400):
        return self.user(traffic.read(self.store, W, now=now), 'vless', self.vless, uid)[1]

    def test_restored_panel_database_is_not_counted_again(self):
        email = 'ar_' + self.vless + '_u1'
        self.panel_rows((1, email, 10, 100))
        traffic.read(self.store, W, now=NOV)
        self.panel_rows((1, email, 20, 400))
        self.assertEqual(self.month()['months'], [dict(month='2026-11', down=300, up=10)])
        traffic.expect_rewind(self.store)
        self.panel_rows((1, email, 15, 250))  # The backup taken before the update.
        u1 = self.month(now=NOV + 2 * 86400)
        self.assertEqual((u1['down'], u1['up'], u1['months']), (400, 20, [dict(month='2026-11', down=300, up=10)]))
        # A crash before rewound(): the window stays open across samples.
        self.assertTrue((self.root / traffic.REWIND).exists())
        traffic.rewound(self.store)
        self.assertFalse((self.root / traffic.REWIND).exists())
        self.panel_rows((1, email, 16, 260))  # Growth after the restore is new traffic.
        self.assertEqual(self.month(now=NOV + 3 * 86400)['months'], [dict(month='2026-11', down=310, up=11)])
        self.panel_rows((1, email, 1, 5))  # Without a window a smaller reading is a reset.
        self.assertEqual(self.month(now=NOV + 4 * 86400)['months'], [dict(month='2026-11', down=315, up=12)])

    def test_rewind_window_expires_or_closes_only_when_opened(self):
        email = 'ar_' + self.vless + '_u1'
        self.panel_rows((1, email, 10, 100))
        traffic.read(self.store, W, now=NOV)
        traffic.rewound(self.store)  # Nothing was opened: nothing to close.
        self.assertFalse((self.root / traffic.REWIND).exists())
        traffic.expect_rewind(self.store)
        self.panel_rows((1, email, 1, 7))
        later = time.time() + traffic.REWIND_SECONDS + 60  # Expired: a real reset counts again.
        self.assertEqual(self.month(now=later)['down'], 107)
        self.assertFalse((self.root / traffic.REWIND).exists())

    def test_damaged_rewind_marker_is_dropped(self):
        email = 'ar_' + self.vless + '_u1'
        self.panel_rows((1, email, 10, 100))
        traffic.read(self.store, W, now=NOV)
        (self.root / traffic.REWIND).write_text('{"protocol": "vless", "restored": "yes"}')
        self.panel_rows((1, email, 1, 7))
        self.assertEqual(self.month()['down'], 107)
        self.assertFalse((self.root / traffic.REWIND).exists())

    def test_fold_rewind_continues_from_the_smaller_reading(self):
        e = {}
        traffic.fold(e, ('1', 1000, 100), NOV)
        traffic.fold(e, ('1', 1500, 150), NOV + 60)
        self.assertTrue(traffic.fold(e, ('1', 1200, 120), NOV + 120, rewind=True))
        self.assertEqual((e['t'], e['m'], e['l']), ([1500, 150], {'2026-11': [500, 50]}, [1200, 120]))
        traffic.fold(e, ('1', 1300, 120), NOV + 180, rewind=True)  # Growth still counts.
        self.assertEqual(e['m'], {'2026-11': [600, 50]})

class TtMigrationTests(unittest.TestCase):
    """Endpoints of an older runner get what a new apply writes: per-client
    metrics (before v77), web server answers without credentials (v85)."""
    def setUp(self):
        import hashlib
        import tt_common
        self.hashlib, self.tt_common = hashlib, tt_common
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
        self.addCleanup(self.store.close)
        self.tt_root = self.root / 'tt'
        self.rid = '4' * 32
        (self.tt_root / self.rid).mkdir(parents=True)
        self.vpn = self.tt_root / self.rid / 'vpn.toml'
        self.old = tt_common.toml_bytes(dict(listen_address='0.0.0.0:443', ipv6_available=False,
                                             listen_protocols=dict(http1={}, http2={})))
        self.vpn.write_bytes(self.old)
        self.restarts = []
        for target, value in [('tt_common.ROOT', self.tt_root), ('tt.ROOT', self.tt_root),
                              ('tt_common.read', lambda p, owner_uid=0: Path(p).read_bytes()),
                              ('tt_common.run', lambda argv, **k: self.restarts.append(argv[-1]))]:
            patcher = patch(target, value); patcher.start(); self.addCleanup(patcher.stop)

    def record(self, allow_private=False, recorded=None):
        save(self.store, 'tt_resources', self.rid, dict(workspaceId=W, clients=[], spec=dict(
            id=self.rid, enabled=True, deleted=False, allowPrivate=allow_private, port=443),
            hashes=[recorded or self.hashlib.sha256(self.old).hexdigest(), None, None, None]))

    def saved_hash(self):
        return json.loads(self.store.db.execute('SELECT data FROM tt_resources').fetchone()[0])['hashes'][0]

    def migrate(self, up=True):
        with patch.object(traffic, '_endpoint_up', lambda *a, **k: up):
            traffic.migrate_tt_endpoints(self.store, sleep=lambda s: None)

    def test_untouched_endpoint_gets_metrics_and_one_restart(self):
        self.record()
        self.migrate()
        config = self.tt_common.toml_loads(self.vpn.read_text())
        host, port = traffic.metrics_address(self.rid, 443)
        self.assertEqual(config['metrics'], dict(address='%s:%d' % (host, port), request_timeout_secs=3, per_client_metrics=True))
        self.assertEqual(config['listen_address'], '0.0.0.0:443')
        self.assertEqual((config['auth_failure_status_code'], config['non_connect_auth_failure_status_code']), (405, 404))
        self.assertEqual(self.saved_hash(), self.hashlib.sha256(self.vpn.read_bytes()).hexdigest())
        self.assertEqual(len(self.restarts), 1)
        self.migrate()  # Done: nothing more.
        self.assertEqual(len(self.restarts), 1)
        self.assertEqual(json.loads((self.root / traffic.TT_MIGRATION).read_text()), {})

    def test_private_network_endpoint_gets_the_answers_without_metrics(self):
        self.record(allow_private=True)
        seen = []
        def up(unit, rid, spec, sleep, saved=None, metrics=True):
            seen.append(metrics)
            return True
        with patch.object(traffic, '_endpoint_up', up):
            traffic.migrate_tt_endpoints(self.store, sleep=lambda s: None)
        config = self.tt_common.toml_loads(self.vpn.read_text())
        self.assertNotIn('metrics', config)  # Clients there could read them.
        self.assertEqual(config['non_connect_auth_failure_status_code'], 404)
        self.assertEqual((len(self.restarts), seen), (1, [False]))

    def test_endpoint_with_metrics_gets_only_the_answers(self):
        config = self.tt_common.toml_loads(self.old.decode())
        config['metrics'] = traffic._wanted_metrics(self.rid, dict(port=443))
        self.old = self.tt_common.toml_bytes(config)
        self.vpn.write_bytes(self.old)
        self.record()
        self.migrate()
        after = self.tt_common.toml_loads(self.vpn.read_text())
        self.assertEqual(after['metrics'], config['metrics'])
        self.assertEqual(after['auth_failure_status_code'], 405)
        self.assertEqual(len(self.restarts), 1)
        self.migrate()
        self.assertEqual(len(self.restarts), 1)

    def test_drifted_or_busy_endpoint_is_left_alone(self):
        self.record(False, 'f' * 64)
        self.migrate()
        self.assertEqual((self.vpn.read_bytes(), self.restarts), (self.old, []))
        self.record()
        with self.store.db:
            self.store.db.execute("INSERT INTO jobs VALUES ('j',?,'running',0,0,0,0)", ('{}',))
        self.migrate()
        self.assertEqual(self.vpn.read_bytes(), self.old)

    def test_endpoint_that_does_not_come_up_is_restored_and_not_retried(self):
        self.record()
        self.migrate(up=False)
        self.assertEqual(self.vpn.read_bytes(), self.old)
        self.assertEqual(self.saved_hash(), self.hashlib.sha256(self.old).hexdigest())
        self.assertEqual(len(self.restarts), 2)  # Migrated, then back.
        self.migrate()
        self.assertEqual(len(self.restarts), 2)

    def test_crash_after_the_write_is_finished(self):
        self.record()
        config = self.tt_common.toml_loads(self.old.decode())
        config['metrics'] = traffic._wanted_metrics(self.rid, dict(port=443))
        new = self.tt_common.toml_bytes(config)
        self.vpn.write_bytes(new)
        state = {self.rid: dict(before=self.hashlib.sha256(self.old).hexdigest(),
                                after=self.hashlib.sha256(new).hexdigest(), phase='writing', old=self.old.decode())}
        (self.root / traffic.TT_MIGRATION).write_text(json.dumps(state))
        (self.root / traffic.TT_MIGRATION).chmod(0o600)
        self.migrate()
        self.assertEqual(self.saved_hash(), self.hashlib.sha256(new).hexdigest())
        self.assertEqual(len(self.restarts), 1)
        self.assertEqual(json.loads((self.root / traffic.TT_MIGRATION).read_text()), {})


class TtConfigTests(unittest.TestCase):
    def test_managed_endpoint_enables_per_client_metrics_on_loopback(self):
        import tt
        import tt_certificates as cert
        from test_tt import payload
        p = payload()
        with tempfile.TemporaryDirectory() as d:
            key = Path(d) / 'key'; key.write_bytes(bytes(range(32)))
            info = dict(domain='vpn.example.com', error=None)
            with patch.object(tt, 'KEY', key), patch.object(tt, 'read', lambda p: Path(p).read_bytes()), \
                    patch.object(cert, 'certificate_paths', return_value=('/cert', '/key', info)), patch.object(cert, 'inspect_pair'):
                _, data = tt.desired(p, p['resources'][0], None)
        import tt_common
        metrics = tt_common.toml_loads(data[0].decode())['metrics']
        host, port = traffic.metrics_address(p['resources'][0]['id'], p['resources'][0]['port'])
        self.assertEqual(metrics, dict(address='%s:%d' % (host, port), request_timeout_secs=3, per_client_metrics=True))
        self.assertTrue(traffic.loopback(host))
        p['resources'][0]['allowPrivate'] = True
        with tempfile.TemporaryDirectory() as d:
            key = Path(d) / 'key'; key.write_bytes(bytes(range(32)))
            with patch.object(tt, 'KEY', key), patch.object(tt, 'read', lambda p: Path(p).read_bytes()), \
                    patch.object(cert, 'certificate_paths', return_value=('/cert', '/key', info)), patch.object(cert, 'inspect_pair'):
                _, data = tt.desired(p, p['resources'][0], None)
        self.assertNotIn('metrics', tt_common.toml_loads(data[0].decode()))


if __name__ == '__main__':
    unittest.main()
