"""The runner-side REALITY target search (tls_search.py)."""
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import tls_search


def request(**overrides):
    value = dict(id='a' * 32, plan=dict(addresses=['8.8.8.8', '8.8.4.4'], port=443, server='8.8.8.9'),
                 concurrency=1, connectMs=300, handshakeMs=500, pauseMs=0, jitterMs=0, maxPairs=48,
                 namesPerAddress=2)
    value.update(overrides)
    return json.dumps(value)


def probe(ip, sni='', version='1.3', alpn='h2', group='X25519', verify='valid', names=('a.example',), ms=5):
    return dict(ip=ip, port=443, sni=sni, reach='ok', tls='ok', tcpMs=1, tlsMs=ms, version=version, alpn=alpn,
                group=group, dns='', certificate=dict(names=list(names), namesTotal=len(names), commonName='',
                                                      issuer='', notBefore=0, notAfter=0, verify=verify))


class Decode(unittest.TestCase):
    def test_a_valid_request(self):
        self.assertEqual(tls_search.decode(request())['plan']['port'], 443)

    def test_private_or_mapped_addresses_and_wide_limits_are_refused(self):
        for bad in (dict(plan=dict(addresses=['10.0.0.1'], port=443, server='')),
                    dict(plan=dict(addresses=['::ffff:8.8.8.8'], port=443, server='')),
                    dict(plan=dict(addresses=['8.8.8.8', '8.8.8.8'], port=443, server='')),
                    dict(concurrency=17), dict(connectMs=5000), dict(id='x'), dict(extra=1)):
            with self.assertRaises(tls_search.SearchError, msg=bad):
                tls_search.decode(request(**bad))


class Pairs(unittest.TestCase):
    def test_names_of_tls13_certificates_fastest_first(self):
        state = dict(plan=dict(port=443), settings=dict(maxPairs=3, namesPerAddress=2), discoveries=[
            probe('8.8.8.8', names=('b.example', '*.w.example', 'c.example', 'd.example'), ms=9),
            probe('8.8.4.4', names=('a.example',), ms=3),
            probe('1.1.1.1', version='1.2', names=('old.example',), ms=1),
        ])
        self.assertEqual([(p['ip'], p['sni']) for p in tls_search.pairs_for(state)],
                         [('8.8.4.4', 'a.example'), ('8.8.8.8', 'b.example'), ('8.8.8.8', 'c.example')])

    def test_the_repeat_takes_pairs_that_pass_the_hard_gates(self):
        self.assertTrue(tls_search.passes_gates(probe('8.8.8.8', 'a.example')))
        self.assertTrue(tls_search.passes_gates(probe('8.8.8.8', 'a.example', group='')))
        for bad in (dict(alpn=''), dict(group='CurveP256'), dict(verify='name_mismatch'), dict(version='1.2')):
            self.assertFalse(tls_search.passes_gates(probe('8.8.8.8', 'a.example', **bad)), bad)


class Search(unittest.TestCase):
    """A whole search against a local TLS server (needs root: own files)."""

    def setUp(self):
        if os.geteuid() != 0:
            self.skipTest('needs root-owned state (run in unshare -r)')
        self.dir = tempfile.TemporaryDirectory()
        root = Path(self.dir.name)
        os.chmod(root, 0o755)
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256',
                        '-keyout', str(root / 'k.pem'), '-out', str(root / 'c.pem'), '-days', '2', '-nodes',
                        '-subj', '/CN=test.example/O=Org',
                        '-addext', 'subjectAltName=DNS:test.example,DNS:www.test.example'],
                       check=True, capture_output=True, timeout=30)
        server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server.load_cert_chain(str(root / 'c.pem'), str(root / 'k.pem'))
        server.set_alpn_protocols(['h2'])
        self.sock = socket.socket()
        self.sock.bind(('127.0.0.1', 0))
        self.sock.listen()
        self.port = self.sock.getsockname()[1]

        def serve():
            while True:
                try:
                    conn, _ = self.sock.accept()
                except OSError:
                    return
                try:
                    server.wrap_socket(conn, server_side=True).close()
                except (OSError, ssl.SSLError):
                    pass
        threading.Thread(target=serve, daemon=True).start()
        self.patches = [patch.object(tls_search, 'ROOT', root / 'tls-search'),
                        patch.object(tls_search, 'public', lambda a: a),
                        patch.dict(os.environ, SSL_CERT_FILE=str(root / 'c.pem'))]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in reversed(self.patches):
            p.stop()
        self.sock.close()
        self.dir.cleanup()

    def start(self, search_id='b' * 32):
        plan = dict(addresses=['127.0.0.1'], port=self.port, server='')
        return tls_search.start(request(id=search_id, plan=plan))

    def test_discovery_confirmation_and_repeat_end_done(self):
        started = self.start()
        self.assertEqual((started['phase'], started['total']), ('discovery', 1))
        self.assertEqual(self.start()['id'], started['id'])  # A repeated start.
        state = tls_search._read(tls_search._path(started['id']))
        tls_search.run(state, threading.Event())
        done = tls_search.read(started['id'])
        self.assertEqual((done['phase'], done['code']), ('done', 'done'))
        self.assertNotIn('settings', done)
        self.assertEqual(done['discoveries'][0]['certificate']['verify'], 'chain_only')
        self.assertEqual([p['sni'] for p in done['pairs']], ['test.example', 'www.test.example'])
        self.assertEqual(done['pairs'][0]['certificate']['verify'], 'valid')
        # An OpenSSL that cannot restrict the groups (Python 3.8 on Ubuntu
        # 20.04) reports the group as unknown.
        self.assertEqual(done['pairs'][0]['group'], tls_search._context('')[1])
        self.assertEqual(len(done['repeats']), 2)

    def test_a_cancelled_search_ends_cancelled_and_a_new_one_stops_the_old(self):
        first = self.start('c' * 32)
        self.start('d' * 32)
        self.assertEqual(tls_search.read(first['id'])['phase'], 'cancelled')
        tls_search.run(tls_search._read(tls_search._path(first['id'])), threading.Event())
        self.assertEqual(tls_search._read(tls_search._path(first['id']))['phase'], 'cancelled')
        self.assertFalse(tls_search._marker(first['id']).exists())

    def test_an_unknown_search_is_missing(self):
        self.assertEqual(tls_search.read('e' * 32)['code'], 'search_missing')


if __name__ == '__main__':
    unittest.main()
