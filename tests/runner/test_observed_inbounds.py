import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
from runner import Store
from observed_inbounds import wanted, snapshot, plan
from vless import VlessError, normal, digest

class Api:
    def __init__(self):
        self.effects = 0; self.lose = False; self.list_calls = 0
        self.row = dict(id=42, remark='Existing', enable=True, listen='127.0.0.1', port=45678, protocol='vless', up=45, down=50, total=12345,
            settings=json.dumps(dict(clients=[dict(id='private-existing-uuid', email='existing', enable=True)], decryption='none', custom='keep')),
            streamSettings=json.dumps(dict(network='xhttp', security='reality', xhttpSettings=dict(path='/', extraUnknown='keep'), realitySettings=dict(privateKey='private-existing-key', shortIds=['1234']))),
            sniffing='{"enabled":false}', customPanelField='keep')
    def call(self, path, data=None):
        if path.endswith('/list'):
            self.list_calls += 1
            return [copy.deepcopy(self.row)]
        if path == '/panel/api/inbounds/get/%d' % self.row['id']: return copy.deepcopy(self.row)
        if '/update/' in path:
            self.row = copy.deepcopy(data); self.effects += 1
            if self.lose: self.lose = False; raise OSError('response lost')
        elif path.endswith('/status'): return dict(xray=dict(state='running'))
        elif path.endswith('/restartXrayService'): return None
        else: raise AssertionError(path)

class ObservedTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.store = Store(self.temp.name); self.api = Api()
        self.addCleanup(self.temp.cleanup); self.addCleanup(self.store.close)
        for p in [patch('observed_inbounds.panel_for', return_value=self.api), patch('observed_inbounds.command'), patch('observed_inbounds.safe_file')]:
            p.start(); self.addCleanup(p.stop)
    def submit(self):
        p = dict(inboundId=42, panelId='b'*32, observedHash=digest(normal(self.api.row)), patch=dict(remark='Edited', streamSettings=dict(xhttpSettings=dict(path='/new', headers={'X-Token': 'sensitive-token'}))))
        preview = plan(self.store, dict(id='b'*32, payload=json.dumps(p)))
        r = dict(version=1, action='submit', id='a'*32, kind='inbound_update', count=3, interval=1, fingerprint=preview['fingerprint'], payload=json.dumps(p))
        self.store.request(r); return r
    def job(self): return self.store.request(dict(version=1, action='status', id='a'*32, cursor=0))['jobs'][0]
    def test_the_restart_waits_for_reality_and_not_ready_does_not_fail(self):
        stream = json.loads(self.api.row['streamSettings'])
        stream['realitySettings']['serverNames'] = ['edit.example']
        self.api.row['streamSettings'] = json.dumps(stream)
        self.submit()
        with patch('upgrade_probe.tls_ready', return_value=None) as ready:
            for _ in range(3): self.store.tick()
        self.assertEqual(self.job()['status'], 'succeeded')
        self.assertEqual(ready.call_args.args[:3], ('127.0.0.1', 45678, 'edit.example'))

    def test_view_and_plan_do_not_mutate_or_adopt_and_keep_unknown_fields(self):
        original = copy.deepcopy(self.api.row)
        s = snapshot(self.store, dict(id='b'*32, payload=json.dumps(dict(inboundId=42))))
        self.assertEqual(s['row']['settings'], original['settings'])
        self.submit(); self.assertEqual(self.api.effects, 0)
        for _ in range(3): self.store.tick()
        self.assertEqual(self.job()['status'], 'succeeded')
        self.assertEqual(self.api.row['settings'], original['settings'])
        self.assertEqual(self.api.row['total'], original['total'])
        self.assertEqual(self.api.row['customPanelField'], 'keep')
        stream = json.loads(self.api.row['streamSettings'])
        self.assertEqual(stream['realitySettings']['privateKey'], 'private-existing-key')
        self.assertEqual(stream['realitySettings']['minClientVer'], '0.0.0')
        self.assertEqual(stream['xhttpSettings']['extraUnknown'], 'keep')
        self.assertEqual(stream['xhttpSettings']['path'], '/new')
        self.assertEqual(self.store.db.execute('SELECT count(*) FROM vless_resources').fetchone()[0], 0)
        self.assertNotIn('sensitive-token', self.store.db.execute('SELECT request FROM jobs').fetchone()[0])
        self.assertNotIn('private-existing', json.dumps(self.job()))
    def test_api_object_fields_are_supported_as_well_as_json_strings(self):
        self.api.row['streamSettings'] = json.loads(self.api.row['streamSettings'])
        self.api.row['settings'] = json.loads(self.api.row['settings'])
        self.api.row['sniffing'] = json.loads(self.api.row['sniffing'])
        s = snapshot(self.store, dict(id='b'*32, payload=json.dumps(dict(inboundId=42))))
        self.assertIsInstance(s['row']['streamSettings'], str)
        self.submit()
        for _ in range(3): self.store.tick()
        self.assertEqual(self.job()['status'], 'succeeded')
    def test_manual_drift_between_preview_and_execution_blocks_before_effect(self):
        self.submit(); self.api.row['remark'] = 'Manual change'; self.store.tick()
        self.assertEqual(self.api.effects, 0); self.assertEqual(self.job()['status'], 'failed')
    def test_lost_api_response_resumes_without_duplicate_or_lost_clients(self):
        self.submit(); self.store.tick(); self.api.lose = True; self.store.tick()
        self.assertEqual(self.job()['status'], 'partially_applied')
        self.store.request(dict(version=1, action='resume', id='a'*32))
        self.store.tick(); self.store.tick()
        self.assertEqual(self.job()['status'], 'succeeded'); self.assertEqual(self.api.effects, 1)
    def test_managed_rows_and_client_replacement_are_not_silently_accepted(self):
        with self.assertRaises(VlessError): wanted(self.api.row, dict(settings='{}'))
        self.api.row['remark'] = 'TunHub:some-resource'
        with self.assertRaises(VlessError): wanted(self.api.row, dict(remark='new'))
    def test_preflight_and_step_batch_inbounds_list_calls(self):
        from observed_inbounds import read
        p = dict(inboundId=42, panelId='b'*32, observedHash=digest(normal(self.api.row)), patch=dict(remark='Edited'))
        self.api.list_calls = 0
        preview = plan(self.store, dict(id='b'*32, payload=json.dumps(p)))
        # Preflight should only call /list once
        self.assertEqual(self.api.list_calls, 1)
        r = dict(version=1, action='submit', id='a'*32, kind='inbound_update', count=3, interval=1, fingerprint=preview['fingerprint'], payload=json.dumps(p))
        self.store.request(r)
        self.api.list_calls = 0
        self.store.tick()  # checkpoint 0
        # Checkpoint 0 should only call /list once
        self.assertEqual(self.api.list_calls, 1)
    def test_each_step_uses_one_panel_session(self):
        import observed_inbounds
        self.submit()
        for checkpoint in range(3):
            with patch('observed_inbounds.panel_for', return_value=self.api) as session:
                self.store.tick()
            self.assertEqual(session.call_count, 1, checkpoint)
        self.assertEqual(self.job()['status'], 'succeeded')

    def test_read_with_prefetched_rows_makes_zero_api_calls(self):
        from observed_inbounds import read
        self.api.list_calls = 0
        _, row = read(self.store, 'b'*32, 42, rows=[self.api.row])
        self.assertEqual(row['id'], 42)
        self.assertEqual(self.api.list_calls, 0)
    def test_proxy_fields_sanitizes_empty_xhttp_xmux_options(self):
        from managed_vless import proxy_fields
        row = copy.deepcopy(self.api.row)
        stream = json.loads(row['streamSettings'])
        stream['security'] = 'none'
        stream['xhttpSettings'] = {
            'path': '/assets',
            'host': '',
            'extra': {
                'xmux': {
                    'maxConcurrency': '',
                    'maxConnections': 3,
                    'cMaxReuseTimes': 0,
                    'hMaxRequestTimes': '600-900',
                },
                'xPaddingBytes': '',
                'scMaxEachPostBytes': '',
            },
        }
        row['streamSettings'] = json.dumps(stream)
        proxy, _ = proxy_fields(row)
        self.assertIn('xhttp-opts', proxy)
        opts = proxy['xhttp-opts']
        self.assertEqual(opts['reuse-settings']['max-concurrency'], '0')
        self.assertEqual(opts['reuse-settings']['max-connections'], 3)
        self.assertEqual(opts['x-padding-bytes'], '100-1000')
        self.assertNotIn('sc-max-each-post-bytes', opts)

    def test_preflight_allows_same_port_when_panel_listen_is_empty(self):
        import socket
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(('0.0.0.0', 0))
            port = listener.getsockname()[1]
            listener.listen(1)
            self.api.row['listen'] = ''
            self.api.row['port'] = port
            p = dict(inboundId=42, panelId='b'*32, observedHash=digest(normal(self.api.row)),
                     patch=dict(remark='Edited', listen='0.0.0.0'))
            preview = plan(self.store, dict(id='b'*32, payload=json.dumps(p)))
            self.assertIn('fingerprint', preview)

    def test_preflight_allows_moving_listen_address_on_the_port_the_inbound_holds(self):
        import socket
        for held, moved in (('0.0.0.0', '127.0.0.1'), ('127.0.0.1', '0.0.0.0')):
            with self.subTest(held=held, moved=moved), socket.socket(socket.AF_INET, socket.SOCK_STREAM) as xray:
                xray.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                xray.bind((held, 0))
                xray.listen(1)
                self.api.row.update(listen=held, port=xray.getsockname()[1], enable=True)
                p = dict(inboundId=42, panelId='b'*32, observedHash=digest(normal(self.api.row)), patch=dict(listen=moved))
                self.assertIn('fingerprint', plan(self.store, dict(id='b'*32, payload=json.dumps(p))))
                # A disabled row holds nothing: the listener is someone else's.
                self.api.row['enable'] = False
                p = dict(p, observedHash=digest(normal(self.api.row)), patch=dict(listen=moved, enable=True))
                with self.assertRaises(VlessError) as ctx:
                    plan(self.store, dict(id='b'*32, payload=json.dumps(p)))
                self.assertEqual(str(ctx.exception), 'vless_port_busy')

    def test_preflight_allows_time_wait_port_but_rejects_active_listener(self):
        import socket
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(('127.0.0.1', 0))
            port_tw = listener.getsockname()[1]
            listener.listen(1)
            with socket.create_connection(('127.0.0.1', port_tw)) as client:
                conn, _ = listener.accept()
                conn.close()
                self.assertEqual(client.recv(1), b'')
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as plain:
            with self.assertRaises(OSError):
                plain.bind(('127.0.0.1', port_tw))
        p_tw = dict(inboundId=42, panelId='b'*32, observedHash=digest(normal(self.api.row)),
                    patch=dict(port=port_tw, listen='127.0.0.1'))
        preview = plan(self.store, dict(id='b'*32, payload=json.dumps(p_tw)))
        self.assertIn('fingerprint', preview)

        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as active:
            active.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            active.bind(('127.0.0.1', 0))
            port_busy = active.getsockname()[1]
            active.listen(1)
            p_busy = dict(inboundId=42, panelId='b'*32, observedHash=digest(normal(self.api.row)),
                          patch=dict(port=port_busy, listen='127.0.0.1'))
            with self.assertRaises(VlessError) as ctx:
                plan(self.store, dict(id='b'*32, payload=json.dumps(p_busy)))
            self.assertEqual(str(ctx.exception), 'vless_port_busy')
