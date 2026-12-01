"""Which address and client the server's own upgrade probe uses (upgrade_probe)."""
import json
from pathlib import Path
import sys
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import upgrade_probe


def inbound(listen, clients, port=443, security='reality'):
    return dict(protocol='vless', listen=listen, port=port, tag='inbound-%s' % port,
                settings=dict(clients=clients),
                streamSettings=dict(network='xhttp', security=security, xhttpSettings=dict(path='/p', mode='auto'),
                                    realitySettings=dict(serverNames=['sni.example'], shortIds=['ab'],
                                                         settings=dict(publicKey='P' * 43, fingerprint='chrome'))))


REAL = dict(id='11111111-2222-4333-8444-555555555555', email='alice', enable=True)
PROBE = dict(id='66666666-2222-4333-8444-555555555555', email='ar_probe_' + 'a' * 32, enable=True)


class TargetTests(unittest.TestCase):
    def targets(self, *inbounds, panel=None):
        """panel: {port: clients} as the 3x-ui database holds them now."""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'config.json'
            path.write_text(json.dumps(dict(inbounds=list(inbounds))))
            db = Path(tmp) / 'x-ui.db'
            if panel is not None:
                connection = sqlite3.connect(str(db))
                connection.execute('CREATE TABLE inbounds (port INTEGER, protocol TEXT, enable INTEGER, settings TEXT)')
                for port, clients in panel.items():
                    connection.execute('INSERT INTO inbounds VALUES (?,?,?,?)',
                                       (port, 'vless', 1, json.dumps(dict(clients=clients))))
                connection.commit()
                connection.close()
            return upgrade_probe.vless_targets(path, db)

    def test_an_inbound_bound_to_one_address_is_probed_there(self):
        # RU 2026-11-28: listen=<public IP>, the probe went to 127.0.0.1 and
        # failed already before the upgrade, so nothing was compared.
        found = self.targets(inbound('203.0.113.5', [REAL]))
        self.assertEqual(list(found), ['vless:203.0.113.5:443'])
        self.assertEqual(found['vless:203.0.113.5:443']['address'], '203.0.113.5')

    def test_a_wildcard_listen_is_probed_on_loopback(self):
        for listen in ('', '0.0.0.0', '::', None):
            found = self.targets(inbound(listen, [REAL]))
            self.assertEqual(found['vless:443']['address'], '127.0.0.1')

    def test_a_socket_path_is_not_probed(self):
        self.assertEqual(self.targets(inbound('/run/xray.sock', [REAL]), inbound('@abstract', [REAL], 444)), {})

    def test_a_diagnostic_client_is_never_probed(self):
        self.assertEqual(self.targets(inbound('', [PROBE, REAL]))['vless:443']['user'], REAL)
        self.assertEqual(self.targets(inbound('', [PROBE])), {})

    def test_a_client_the_panel_removed_since_the_start_is_skipped(self):
        # 3x-ui removes clients from the running Xray without rewriting
        # config.json (RU 2026-11-28, runner v81: a removed one was probed).
        gone = dict(REAL, id='77777777-2222-4333-8444-555555555555', email='gone')
        found = self.targets(inbound('', [gone, REAL]), panel={443: [REAL]})
        self.assertEqual(found['vless:443']['user'], REAL)
        self.assertEqual(self.targets(inbound('', [gone]), panel={443: [REAL]}), {})
        # No clients listed for the port in the database: the file's own.
        self.assertEqual(self.targets(inbound('', [gone]), panel={443: []})['vless:443']['user'], gone)
        # An unreadable database keeps the file's clients.
        self.assertEqual(self.targets(inbound('', [gone]))['vless:443']['user'], gone)

    def test_the_client_connects_to_the_inbound_address(self):
        target = dict(address='203.0.113.5', port=443, user=dict(id='u'), stream={})
        seen = {}

        def popen(argv, **kwargs):
            seen.update(json.loads(Path(argv[-1]).read_text()))
            raise OSError('stop')

        with patch.object(upgrade_probe, 'vless_targets', return_value={'vless:203.0.113.5:443': target}), \
                patch.object(upgrade_probe, '_wait_port') as waited, \
                patch.object(upgrade_probe.subprocess, 'Popen', side_effect=popen):
            with self.assertRaises(OSError):
                upgrade_probe.probe_vless(binary=Path('/bin/true'))
        self.assertEqual(waited.call_args.args[2], '203.0.113.5')
        self.assertEqual(seen['outbounds'][0]['settings']['vnext'][0]['address'], '203.0.113.5')



class TlsReadyTests(unittest.TestCase):
    """REALITY readiness: a TLS handshake for the inbound's SNI, retried
    until a shared deadline."""
    def test_the_handshake_names_the_sni_and_is_retried_until_it_completes(self):
        answers = iter([False, False, True])
        with patch('upgrade_probe._tls_handshake', side_effect=lambda *a, **kw: next(answers)) as handshake, \
                patch('upgrade_probe.time.sleep'):
            ready = upgrade_probe.tls_ready('127.0.0.1', 8443, 'alpha.example', upgrade_probe.time.monotonic() + 30)
        self.assertIsNotNone(ready)
        self.assertEqual(handshake.call_count, 3)
        self.assertEqual(handshake.call_args.args[:2], ('127.0.0.1', 8443))
        self.assertEqual(handshake.call_args.kwargs['server_hostname'], 'alpha.example')
        self.assertLessEqual(handshake.call_args.kwargs['timeout'], 8)

    def test_a_passed_deadline_answers_none_without_a_handshake(self):
        with patch('upgrade_probe._tls_handshake') as handshake:
            self.assertIsNone(upgrade_probe.tls_ready('127.0.0.1', 8443, 'a.example', upgrade_probe.time.monotonic() - 1))
        handshake.assert_not_called()

    def test_no_attempt_runs_past_the_deadline(self):
        deadline = upgrade_probe.time.monotonic() + 0.3
        with patch('upgrade_probe._tls_handshake', return_value=False) as handshake:
            self.assertIsNone(upgrade_probe.tls_ready('127.0.0.1', 8443, 'a.example', deadline))
        self.assertTrue(all(c.kwargs['timeout'] <= 0.3 for c in handshake.call_args_list))
        self.assertGreaterEqual(upgrade_probe.time.monotonic(), deadline)

    def test_the_client_hello_carries_the_sni(self):
        import socket
        import threading
        server = socket.socket()
        server.bind(('127.0.0.1', 0))
        server.listen(1)
        seen = []

        def accept():
            conn, _ = server.accept()
            with conn:
                conn.settimeout(5)
                seen.append(conn.recv(4096))
        thread = threading.Thread(target=accept)
        thread.start()
        try:
            # The server closes without a reply: no handshake, but the hello went out.
            self.assertFalse(upgrade_probe._tls_handshake('127.0.0.1', server.getsockname()[1], timeout=5,
                                                          server_hostname='alpha.example'))
        finally:
            thread.join(5)
            server.close()
        self.assertIn(b'alpha.example', seen[0])


if __name__ == '__main__':
    unittest.main()
