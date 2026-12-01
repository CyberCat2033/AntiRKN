"""Exercise real HTTP cookies, CSRF, non-default binds and verified TLS."""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
from panel_api import PanelApi


class FakePanel:
    """3x-ui on 127.0.0.1: a cookie session, CSRF and the server status."""
    def __init__(self):
        self.logins, self.issued, self.authed, self.login_page = 0, 0, set(), False
        self.status_open = False  # The session ends right after the status check.
        panel = self
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_): pass
            def session(self):
                cookie = self.headers.get('Cookie') or ''
                return cookie[len('3x-ui='):] if cookie.startswith('3x-ui=') else None
            def reply(self, obj, success=True, code=200, cookie=None, raw=None):
                raw = raw or json.dumps(dict(success=success, obj=obj)).encode()
                self.send_response(code)
                self.send_header('Content-Length', str(len(raw)))
                if cookie:
                    self.send_header('Set-Cookie', '3x-ui=%s; Path=/; HttpOnly; SameSite=Lax' % cookie)
                self.end_headers(); self.wfile.write(raw)
            def do_GET(self):
                sid = self.session()
                if self.path == '/csrf-token':
                    if sid is None:
                        panel.issued += 1
                        sid = 's%d' % panel.issued
                    return self.reply('csrf-' + sid, cookie=sid)
                if sid not in panel.authed and not (panel.status_open and self.path.endswith('/status')):
                    return self.reply(None, raw=b'<html>login</html>') if panel.login_page else self.reply(None, code=404)
                if self.path.endswith('/null'):
                    return self.reply(None, raw=b'null')
                self.reply(dict(panelVersion='3.8.0', xray=dict(state='running', version='26.9.9')))
            def do_POST(self):
                sid = self.session()
                body = self.rfile.read(int(self.headers['Content-Length']))
                if self.headers.get('X-CSRF-Token') != 'csrf-%s' % sid:
                    return self.reply(None, code=403)
                if self.path == '/login':
                    panel.logins += 1
                    panel.authed.add(sid)
                    return self.reply(None, success=json.loads(body)['username'] == 'panel-admin')
                if sid not in panel.authed or self.path.endswith('/missing'):
                    return self.reply(None, code=404)
                self.reply([] if self.path.endswith('/list') else dict(scanned=body.decode()))
        self.server = HTTPServer(('127.0.0.1', 0), Handler)
        self.port = self.server.server_port
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.server.shutdown(); self.server.server_close(); self.thread.join()


class PanelSessionTests(unittest.TestCase):
    def setUp(self):
        self.panel = FakePanel()
        self.addCleanup(self.panel.close)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)

    def test_session_moves_to_another_process(self):
        with self.assertRaises(ValueError):
            PanelApi(self.panel.port).export_session()
        first = PanelApi(self.panel.port)
        first.login('panel-admin', 'panel-password')
        exported = json.loads(json.dumps(first.export_session()))
        second = PanelApi(self.panel.port)
        second.resume_session(exported)
        # Cookie and CSRF token both work for a state-changing call.
        self.assertEqual(second.call('/panel/api/inbounds/list', {}), [])
        self.assertEqual(self.panel.logins, 1)
        for broken in (dict(exported, cookies=[]), dict(exported, csrf=None), {}):
            with self.assertRaises((ValueError, KeyError)):
                PanelApi(self.panel.port).resume_session(broken)

    panel_id = 'b' * 32

    def access(self, **changes):
        return dict(dict(id=self.panel_id, port=self.panel.port, username='panel-admin', password='panel-password',
                         panelVersion='3.8.0', xrayVersion='26.9.9'), **changes)

    def rpc(self, run):
        # Each RPC is its own process: a new store, nothing in memory.
        from runner import Store
        store = Store(Path(self.temp.name))
        try:
            return run(store)
        finally:
            store.close()

    def stored(self):
        return list((Path(self.temp.name) / 'panel-sessions').glob('*.json'))

    def test_rpcs_share_one_login(self):
        import vless
        access = self.access()
        rpc = lambda: self.rpc(lambda store: vless.panel_for(store, self.panel_id))
        with patch('vless.access_for_panel', side_effect=lambda *_: dict(access)):
            rpc(); rpc(); rpc()
            self.assertEqual(self.panel.logins, 1)
            saved = self.stored()
            self.assertEqual(len(saved), 1)
            self.assertEqual(saved[0].stat().st_mode & 0o777, 0o600)
            self.assertNotIn('panel-password', saved[0].read_text())
            # The panel forgot its sessions (restart, new secret): one new login.
            self.panel.authed.clear()
            rpc(); rpc()
            self.assertEqual(self.panel.logins, 2)
            # Not logged in, it answers with its login page instead of JSON.
            self.panel.authed.clear()
            self.panel.login_page = True
            rpc(); rpc()
            self.assertEqual(self.panel.logins, 3)
            # Other credentials never continue the old session.
            access['password'] = 'changed'
            rpc()
            self.assertEqual(self.panel.logins, 4)
            # An old record is not reused.
            with patch.object(vless, 'SESSION_TTL', 0):
                rpc()
            self.assertEqual(self.panel.logins, 5)
            # A wrong account still fails, and leaves the stored session usable.
            access['username'] = 'other'
            with self.assertRaisesRegex(ValueError, '^panel_auth_failed$'):
                rpc()
            access['username'] = 'panel-admin'
            rpc()
            self.assertEqual(self.panel.logins, 6)

    def test_scan_after_the_panel_dropped_the_session_logs_in_once(self):
        import vless
        scan = lambda store: vless.panel_call(store, self.panel_id, '/panel/api/server/scanRealityTarget',
                                              dict(target='example.com:443'), form=True)
        with patch('vless.access_for_panel', side_effect=lambda *_: self.access()):
            self.assertEqual(self.rpc(scan), dict(scanned='target=example.com%3A443'))
            self.assertEqual(self.panel.logins, 1)
            # The status check still passes; the scan itself is refused.
            self.panel.status_open = True
            self.panel.authed.clear()
            self.assertEqual(self.rpc(scan), dict(scanned='target=example.com%3A443'))
            self.assertEqual(self.panel.logins, 2)
            self.assertEqual(self.rpc(scan), dict(scanned='target=example.com%3A443'))
            self.assertEqual(self.panel.logins, 2)
            # A refusal right after a fresh login is the answer, not a stale session.
            self.stored()[0].unlink()
            missing = lambda store: vless.panel_call(store, self.panel_id, '/panel/api/missing', {})
            with self.assertRaises(HTTPError):
                self.rpc(missing)
            self.assertEqual(self.panel.logins, 3)
            # A JSON answer that is not an object is a panel failure.
            with self.assertRaisesRegex(ValueError, '^panel_api_failed$'):
                self.rpc(lambda store: vless.panel_call(store, self.panel_id, '/panel/api/null'))

    def test_forgetting_keeps_a_newer_session_and_drops_old_records(self):
        import vless
        with patch('vless.access_for_panel', side_effect=lambda *_: self.access()):
            api = self.rpc(lambda store: vless.panel_for(store, self.panel_id))
            other = PanelApi(self.panel.port)
            other.login('panel-admin', 'panel-password')
            self.rpc(lambda store: vless.remember_session(store, self.panel_id, {}, other))
            self.rpc(lambda store: vless.forget_session(store, self.panel_id, api))
            self.assertEqual(len(self.stored()), 1)
            self.rpc(lambda store: vless.forget_session(store, self.panel_id, other))
            self.assertEqual(self.stored(), [])
            self.rpc(lambda store: vless.panel_for(store, self.panel_id))
            with patch.object(vless, 'SESSION_TTL', 0):
                self.assertFalse(self.rpc(lambda store: vless.resume_session(
                    store, self.panel_id, {}, PanelApi(self.panel.port))))
            self.assertEqual(self.stored(), [])


class PanelApiTests(unittest.TestCase):
    def exercise(self, tls):
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_): pass
            def reply(self, obj, success=True):
                raw = json.dumps(dict(success=success, obj=obj)).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(raw)))
                self.send_header('Set-Cookie', 'session=fixture; Path=/private/; HttpOnly' + ('; Secure' if tls else ''))
                self.end_headers(); self.wfile.write(raw)
            def do_GET(self):
                if self.path == '/private/csrf-token': self.reply('token')
                else:
                    self.reply([], success=self.path == '/private/panel/api/inbounds/list'
                        and self.headers.get('Cookie') == 'session=fixture')
            def do_POST(self):
                value = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                self.reply(None, success=self.path == '/private/login'
                    and self.headers.get('X-CSRF-Token') == 'token'
                    and self.headers.get('Cookie') == 'session=fixture'
                    and value == dict(username='panel-admin', password='panel-password'))
        with tempfile.TemporaryDirectory() as directory:
            cert, key = Path(directory) / 'cert.pem', Path(directory) / 'key.pem'
            server = HTTPServer(('127.0.0.2', 0), Handler)
            if tls:
                subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                    '-keyout', str(key), '-out', str(cert), '-days', '1', '-subj', '/CN=panel.example'],
                    check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                context.load_cert_chain(cert, key)
                server.socket = context.wrap_socket(server.socket, server_side=True)
            thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
            try:
                api = PanelApi(server.server_port, 'private', host='127.0.0.2',
                    tls=tls, certificate=str(cert) if tls else None)
                with self.assertRaisesRegex(ValueError, '^panel_auth_failed$'):
                    api.login('ssh-user', 'panel-password')
                api.login('panel-admin', 'panel-password')
                self.assertEqual(api.call('/panel/api/inbounds/list'), [])
                if tls:
                    # Trust is scoped to the discovered certificate, never globally disabled.
                    with self.assertRaises(OSError):
                        PanelApi(server.server_port, 'private', host='127.0.0.2', tls=True).login('panel-admin', 'panel-password')
                    # Another certificate than the panel's own fails closed.
                    other = Path(directory) / 'other.pem'
                    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                        '-keyout', str(Path(directory) / 'other.key'), '-out', str(other), '-days', '1',
                        '-subj', '/CN=panel.example'], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    with self.assertRaises(OSError):
                        PanelApi(server.server_port, 'private', host='127.0.0.2', tls=True,
                                 certificate=str(other)).login('panel-admin', 'panel-password')
            finally:
                server.shutdown(); server.server_close(); thread.join()

    def test_panel_account_csrf_and_cookies_on_specific_listen_address(self):
        self.exercise(False)

    def test_panel_https_with_discovered_certificate(self):
        self.exercise(True)

    def test_certificate_pin_reads_only_a_protected_leaf(self):
        import hashlib
        from panel_api import certificate_pin
        with tempfile.TemporaryDirectory() as directory:
            cert = Path(directory) / 'cert.pem'
            subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                '-keyout', str(Path(directory) / 'key.pem'), '-out', str(cert), '-days', '1', '-subj', '/CN=x'],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            cert.chmod(0o644)
            der = ssl.PEM_cert_to_DER_cert(cert.read_text())
            # A chain file: the leaf comes first.
            chain = Path(directory) / 'chain.pem'
            chain.write_text(cert.read_text() + cert.read_text().replace('A', 'B', 0))
            self.assertEqual(certificate_pin(str(chain)), hashlib.sha256(der).hexdigest())
            cert.chmod(0o666)
            with self.assertRaises(ValueError):
                certificate_pin(str(cert))
            (Path(directory) / 'empty.pem').write_text('no certificate')
            with self.assertRaises(ValueError):
                certificate_pin(str(Path(directory) / 'empty.pem'))

    def test_credentials_never_go_to_a_foreign_address(self):
        # Not an address of this host: refused before any connection.
        with self.assertRaises(OSError):
            PanelApi(2053, '/', host='192.0.2.10')
        # A wildcard listener is reached over loopback.
        self.assertTrue(PanelApi(2053, '/', host='0.0.0.0').base.startswith('http://127.0.0.1:2053'))
        self.assertTrue(PanelApi(2053, '/', host='::').base.startswith('http://[::1]:2053'))
