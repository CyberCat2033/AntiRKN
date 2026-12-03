"""Managed VLESS resources. All panel effects use the pinned session API.

The worker owns serialization/checkpoints. Input contains no credentials; stable
client/key material is derived with HMAC from the existing private runner key.
Only public REALITY material and personal UUIDs leave the server over SSH.
"""
import base64
from client_revocations import check as check_revocations
import copy
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid
from urllib.error import HTTPError
from urllib.parse import urlsplit

from panel import KEY, PANEL, PanelError, PanelInstaller, access_for, atomic_file, command, restore_backup, safe_file
import panel_api
from panel_api import PanelApi
from sysutil import listeners_overlap, port_available
from vless_contract import validate_schema


class VlessError(Exception):
    def __init__(self, code='vless_invalid'):
        self.code = code


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False)


def digest(value):
    return hashlib.sha256(canonical(value).encode()).hexdigest()


def parse_payload(raw):
    def pairs(entries):
        result = {}
        for k, v in entries:
            if k in result: raise VlessError()
            result[k] = v
        return result
    value = json.loads(raw, object_pairs_hook=pairs)
    validate_schema(value)
    for key in ('users', 'resources'):
        if len({x['id'] for x in value[key]}) != len(value[key]): raise VlessError()
    for r in value['resources']:
        if 'adoption' in r:
            import managed_existing
            managed_existing.validate_spec(r, 'vless')
            continue
        try:
            listen = ipaddress.ip_address(r['listen'])
            if listen.is_multicast: raise ValueError()
            if r['endpoint'] in ('0.0.0.0', '::'): raise ValueError()
            if ':' in r['endpoint']: ipaddress.ip_address(r['endpoint'])
            if r['security'] == 'tls' and (r['transport'] != 'xhttp' or not r['certificate'] or not r['certificateKey']): raise ValueError()
            if r['transport'] == 'raw' and r['security'] != 'reality': raise ValueError()
            # REALITY supports the HTTP/2 stream-one client. Other modes are
            # admitted only for TLS and tested individually in the fixture.
            if r['transport'] == 'xhttp' and r['security'] == 'reality' and r['mode'] not in ('auto', 'stream-one'): raise ValueError()
            target = urlsplit('//' + r['target'])
            if not target.hostname or not target.port: raise ValueError()
            if '..' in Path(r['certificate']).parts or '..' in Path(r['certificateKey']).parts: raise ValueError()
            extra = r.get('xhttp', {})
            if extra and r['transport'] != 'xhttp': raise ValueError()
            if any(k.lower() == 'host' for k in extra.get('headers', {})): raise ValueError()
            if (extra.get('uplinkHTTPMethod') == 'GET' or extra.get('uplinkDataPlacement') in ('header','cookie')) and r['mode'] != 'packet-up': raise ValueError()
            lower = lambda v: int(str(v).split('-')[0])
            upper = lambda v: int(str(v).split('-')[-1])
            if 'xPaddingBytes' in extra and lower(extra['xPaddingBytes']) == 0 and upper(extra['xPaddingBytes']) > 0: raise ValueError()
            xmux = extra.get('xmux', {})
            if upper(xmux.get('maxConcurrency',0)) > 0 and upper(xmux.get('maxConnections',0)) > 0: raise ValueError()
            if 'sessionIDTable' in extra and not 10 <= lower(extra.get('sessionIDLength','16-32')) <= upper(extra.get('sessionIDLength','16-32')) <= 128: raise ValueError()
            if r['deleted'] and r['enabled']: raise ValueError()
        except (ValueError, TypeError): raise VlessError()
    import managed_existing
    managed_existing.validate_payload(value, 'vless')
    return value


def marker(workspace, resource):
    return 'TunHub:' + workspace + ':' + resource


_KEY_CACHE = {}
_MATERIAL_CACHE = {}


def runner_key():
    """The private runner key, read once per process (and again only if the
    file itself is replaced)."""
    safe_file(KEY, 32)
    meta = os.lstat(str(KEY))
    identity = (str(KEY), meta.st_dev, meta.st_ino, meta.st_mtime_ns, meta.st_size)
    key = _KEY_CACHE.get(identity)
    if key is None:
        key = KEY.read_bytes()
        if len(key) != 32: raise VlessError('vless_conflict')
        _KEY_CACHE.clear()
        _MATERIAL_CACHE.clear()
        _KEY_CACHE[identity] = key
    return identity, key


def secret(label):
    return hmac.new(runner_key()[1], ('vless-v1/' + label).encode(), hashlib.sha256).digest()


def material(workspace, resource, seed=None):
    label = workspace + '/' + resource + ('/' + seed if seed is not None else '')
    cache = (runner_key()[0], label)
    cached = _MATERIAL_CACHE.get(cache)
    if cached is None:
        private = secret('reality/' + label)
        # PKCS#8 X25519 private key; OpenSSL does the curve operation. No homemade
        # crypto and no private key in process arguments.
        der = bytes.fromhex('302e020100300506032b656e04220420') + private
        public = command(['/usr/bin/openssl', 'pkey', '-inform', 'DER', '-pubout', '-outform', 'DER'], input_data=der)
        if len(public) != 44: raise VlessError()
        b64 = lambda b: base64.urlsafe_b64encode(b).decode().rstrip('=')
        cached = dict(privateKey=b64(private), publicKey=b64(public[-32:]), shortId=secret('short/' + label).hex()[:16],
            shortIds=[secret('short/' + label + '/' + str(n)).hex()[:2*n] for n in range(1, 8)] + [secret('short/' + label).hex()[:16]])
        _MATERIAL_CACHE[cache] = cached
    return copy.deepcopy(cached)


def client_id(workspace, resource, user):
    return str(uuid.UUID(bytes=secret('client/' + workspace + '/' + resource + '/' + user)[:16], version=4))


def access_for_panel(store, panel_id):
    row = store.db.execute("SELECT request FROM jobs WHERE id=? AND status='succeeded'", (panel_id,)).fetchone()
    if row is None:
        from panel_discovery import external_access
        access = external_access()
        if not access or access['id'] != panel_id: raise VlessError('vless_conflict')
    else:
        req = json.loads(row[0])
        if req.get('kind') != 'panel_install': raise VlessError('vless_conflict')
        PanelInstaller(store, req).assert_owned()
        access = access_for(panel_id, req['port'])
    return access


VERSION_KEYS = ('panelVersion', 'xrayVersion')
# How long a job waits after an Xray restart for its inbounds to complete a
# TLS handshake (VM 2026-12-03: 0.5 s for REALITY and TLS alike).
INBOUND_WAIT = 30


def accept_versions(panel_id, access, observed, persist):
    """The panel now reports other versions (its owner updated it). Accept
    them for a panel this runner knows by identity; only a job records them.

    An external panel is known by its connection record, an installed one by
    /etc/x-ui still carrying this installation's marker. Anything else is a
    different panel behind the same address: a conflict."""
    from panel import DATABASE
    from panel_discovery import EXTERNAL_ACCESS, external_access
    external = external_access()
    if external and external.get('id') == panel_id:
        access.update(observed)
        if persist:
            atomic_file(EXTERNAL_ACCESS, json.dumps({**external, **observed}).encode())
        return
    owner = DATABASE / '.tunhub-owner'
    try:
        safe_file(owner, 64)
        owned = owner.read_text().strip() == panel_id
    except (OSError, PanelError):
        owned = False
    if not owned:
        raise VlessError('vless_conflict')
    version_file = DATABASE / '.tunhub-versions'
    recorded = {}
    if version_file.exists():
        try:
            safe_file(version_file, 1024)
            recorded = json.loads(version_file.read_text())
        except (OSError, ValueError, PanelError):
            raise VlessError('vless_conflict') from None
        if not isinstance(recorded, dict) or recorded.get('id', panel_id) != panel_id:
            raise VlessError('vless_conflict')
    access.update(observed)
    if persist:
        atomic_file(version_file, json.dumps({**recorded, 'id': panel_id, **observed}).encode())


SESSION_TTL = 1800  # Seconds a stored panel session is reused by later RPCs.


def _session_path(store, panel_id):
    name = hashlib.sha256(panel_id.encode()).hexdigest()[:32]
    return store.directory / 'panel-sessions' / (name + '.json')


def _session_identity(identity):
    # The credentials are part of the identity; only their digest is stored.
    return hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()


def resume_session(store, panel_id, identity, api):
    """Continue the session a previous RPC stored for this panel and these
    credentials. Each RPC is its own process: without this every one of them
    logged in again, and 3x-ui answers a burst of logins with 429.

    Only a real PanelApi carries cookies; an unusable record is ignored."""
    if not isinstance(api, panel_api.PanelApi):
        return False
    path = _session_path(store, panel_id)
    try:
        safe_file(path, 65536)
        saved = json.loads(path.read_text())
        if not 0 <= time.time() - saved['saved'] < SESSION_TTL:
            path.unlink()  # An old bearer cookie does not stay on disk.
            return False
        if saved['identity'] != _session_identity(identity):
            return False
        api.resume_session(saved['session'])
        api.resumed = True
        return True
    except (OSError, ValueError, TypeError, KeyError, AttributeError, PanelError):
        return False


def remember_session(store, panel_id, identity, api):
    """Store a fresh login for later RPCs: a cache, not a panel record, so
    read-only RPCs write it too. Best effort: a failure only costs a login."""
    if not isinstance(api, panel_api.PanelApi):
        return
    path = _session_path(store, panel_id)
    try:
        path.parent.mkdir(mode=0o700, exist_ok=True)
        if path.parent.is_symlink():
            return
        atomic_file(path, json.dumps(dict(identity=_session_identity(identity), saved=time.time(),
                                          session=api.export_session())).encode())
    except (OSError, ValueError):
        pass


def forget_session(store, panel_id, api):
    """Drop the stored session the panel refused, unless another process
    has meanwhile stored a newer one (each session has its own CSRF token)."""
    path = _session_path(store, panel_id)
    try:
        safe_file(path, 65536)
        if json.loads(path.read_text())['session']['csrf'] == getattr(api, 'csrf', None):
            path.unlink()
    except (OSError, ValueError, TypeError, KeyError, PanelError):
        pass


def stale_session(error):
    """3x-ui no longer knows the session (401/403/404), or it answered with
    its login page instead of JSON."""
    if isinstance(error, HTTPError):
        return error.code in (401, 403, 404)
    return isinstance(error, json.JSONDecodeError)


def panel_call(store, panel_id, path, data=None, *, form=False):
    """One call from an RPC. A stored session the panel dropped after the
    status check of panel_for costs one new login, not a failed RPC."""
    api = panel_for(store, panel_id)
    try:
        return api.call(path, data, form=form)
    except (HTTPError, ValueError) as error:
        if not stale_session(error) or not getattr(api, 'resumed', False):
            raise
    forget_session(store, panel_id, api)
    store._panel_sessions.pop(panel_id, None)
    return panel_for(store, panel_id, _retry=False).call(path, data, form=form)


def panel_for(store, panel_id, _retry=True, persist=None):
    """A logged-in, version-checked session for the panel.

    The session is reused per store and, through resume_session, by later
    RPC processes. persist=None records a changed panel version only inside
    a job (store.current is set by the worker): plan and state RPCs never
    write panel records."""
    if persist is None:
        persist = getattr(store, 'current', None) is not None
    access = access_for_panel(store, panel_id)
    identity = {k: v for k, v in access.items() if k not in VERSION_KEYS}
    sessions = getattr(store, '_panel_sessions', None)
    if sessions is None:
        sessions = store._panel_sessions = {}
    cached = sessions.get(panel_id)
    api = cached[1] if cached and cached[0] == identity else None
    using_cached = api is not None
    if api is None:
        api = PanelApi(access['port'], access.get('basePath', '/'), tls=access.get('tls', False),
            certificate=access.get('certificate'), host=access.get('host', '127.0.0.1'))
        using_cached = _retry and resume_session(store, panel_id, identity, api)
        if not using_cached:
            api.login(access['username'], access['password'])
            remember_session(store, panel_id, identity, api)
        sessions[panel_id] = (identity, api)
    # During an API-triggered core restart the status cache briefly omits the
    # Xray version. A missing value is pending, not evidence of another binary.
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        try:
            status = api.call('/panel/api/server/status')
        except (HTTPError, ValueError) as error:
            if not stale_session(error) or not using_cached or not _retry:
                raise
            sessions.pop(panel_id, None)
            forget_session(store, panel_id, api)
            return panel_for(store, panel_id, _retry=False, persist=persist)
        if isinstance(status, dict) and isinstance(status.get('xray'), dict):
            observed = {k: v for k, v in (('panelVersion', status.get('panelVersion')),
                                          ('xrayVersion', status['xray'].get('version'))) if v}
            if any(access.get(k) != v for k, v in observed.items()):
                accept_versions(panel_id, access, observed, persist)
                return api
            if len(observed) == 2:
                return api
        time.sleep(.25)
    raise VlessError('vless_api_failed')


def normal(row):
    """Semantic fingerprint, excluding counters maintained by the panel."""
    # /inbounds/list annotates these read-only fields, while /get/:id does
    # not. They cannot participate in the saved readback fingerprint: doing so
    # makes a successful point readback look like drift on the next list call.
    value = {k: copy.deepcopy(v) for k, v in row.items() if k not in
             ('up', 'down', 'total', 'allTime', 'lastTrafficResetTime', 'clientStats', 'userId',
              'originNodeGuid', 'fallbackParent')}
    for key in ('settings', 'streamSettings', 'sniffing', 'allocate'):
        if isinstance(value.get(key), str):
            try: value[key] = json.loads(value[key])
            except (ValueError, TypeError): pass
    settings = value.get('settings')
    if isinstance(settings, dict):
        for client in settings.get('clients', []):
            if not client.get('flow'): client.pop('flow', None)
            for key in ('created_at', 'updated_at', 'createdAt', 'updatedAt'):
                client.pop(key, None)
        settings['clients'] = sorted(settings.get('clients', []), key=lambda c: c.get('id', ''))

    # Clean optional empty/null transport sections and canonicalize sets
    stream = value.get('streamSettings')
    if isinstance(stream, dict):
        for opt_sec in ('xhttpSettings', 'wsSettings', 'grpcSettings', 'httpSettings', 'quicSettings', 'kcpSettings', 'tcpSettings'):
            if opt_sec in stream and (stream[opt_sec] is None or stream[opt_sec] == {}):
                stream.pop(opt_sec, None)
    return value


def normalize_3xui_inbound(raw_inbound):
    """Приводит ответ 3x-ui 3.11+ к каноническому виду, очищая пустые дефолты."""
    if not isinstance(raw_inbound, dict):
        return {}
    value = {k: copy.deepcopy(v) for k, v in raw_inbound.items() if k not in
             ('up', 'down', 'total', 'allTime', 'lastTrafficResetTime', 'clientStats', 'userId',
              'originNodeGuid', 'fallbackParent')}
    for key in ('settings', 'streamSettings', 'sniffing', 'allocate'):
        if isinstance(value.get(key), str):
            try: value[key] = json.loads(value[key])
            except (ValueError, TypeError): pass

    # Clean streamSettings
    stream = value.get('streamSettings')
    if isinstance(stream, dict):
        for empty_field in ('externalProxy', 'dialerProxy', 'sockopt'):
            if empty_field in stream and (stream[empty_field] is None or stream[empty_field] == [] or stream[empty_field] == "" or stream[empty_field] == {}):
                stream.pop(empty_field, None)
        for opt_sec in ('xhttpSettings', 'wsSettings', 'grpcSettings', 'httpSettings', 'quicSettings', 'kcpSettings', 'tcpSettings'):
            if opt_sec in stream and (stream[opt_sec] is None or stream[opt_sec] == {}):
                stream.pop(opt_sec, None)

    # Clean settings clients
    settings = value.get('settings')
    if isinstance(settings, dict):
        clients = settings.get('clients')
        if isinstance(clients, list):
            cleaned_clients = []
            for client in clients:
                if not isinstance(client, dict):
                    continue
                c = copy.deepcopy(client)
                if not c.get('flow'):
                    c.pop('flow', None)
                for key in ('created_at', 'updated_at', 'createdAt', 'updatedAt',
                            'subId', 'tgId', 'reset', 'delayedTime', 'totalGB', 'expiryTime', 'limitIp'):
                    if key in c and (c[key] == 0 or c[key] == '' or c[key] is None or key in ('created_at', 'updated_at', 'createdAt', 'updatedAt')):
                        c.pop(key, None)
                cleaned_clients.append(c)
            settings['clients'] = sorted(cleaned_clients, key=lambda c: c.get('id', ''))

    return value


KNOWN_STREAM_KEYS = {
    'network', 'security', 'external', 'realitySettings', 'tlsSettings',
    'tcpSettings', 'kcpSettings', 'wsSettings', 'httpSettings',
    'grpcSettings', 'xhttpSettings', 'sockopt',
}


# Every top-level field wanted_inbound() sets; other columns belong to the
# panel and are carried over from the current row unchanged.
MANAGED_ROOT_KEYS = ('remark', 'enable', 'listen', 'port', 'protocol', 'expiryTime',
                     'settings', 'streamSettings', 'sniffing')
# Lists whose order carries no meaning for Xray.
SET_KEYS = {'alpn', 'destOverride', 'serverNames', 'shortIds'}
# 3x-ui 3.11 returns REALITY 'dest' for 'target' and may mask the private key.
ALIASES = {'target': 'dest', 'dest': 'target'}
MASKED = (None, '', '***', 'masked')


# Every key of these sections comes from the TunHub resource spec.
OWNED_SECTIONS = frozenset(('streamSettings.xhttpSettings', 'streamSettings.xhttpSettings.xmux',
                            'streamSettings.xhttpSettings.headers'))


def _neutral(key, value):
    """A value that equals leaving the field out (what the panel adds)."""
    return _is_default(value) or (key in ('minClientVer', 'maxClientVer') and value == '0.0.0')


def _wild(value):
    return '0.0.0.0' if value in (None, '') else value


def holds_listener(row, listen, port):
    """The enabled panel ``row`` already holds ``listen:port`` or a wildcard
    covering it, so Xray frees it when it rebinds this inbound: moving an
    inbound from 0.0.0.0:443 to a specific IP on 443 is no port conflict."""
    if not row or not row.get('enable') or row.get('port') != port:
        return False
    return listeners_overlap(_wild(row.get('listen')), _wild(listen))


def _covers(desired, actual, path, reasons):
    """Every value TunHub sends is in actual. actual may add keys only with a
    neutral value, except inside client records, which the panel annotates."""
    key = path.rsplit('.', 1)[-1]
    if path == 'settings.clients':
        if not isinstance(actual, list) or not isinstance(desired, list):
            reasons.append('mismatch:' + path)
            return
        # VLESS/VMess clients carry an id, Trojan/Shadowsocks a password.
        ident = lambda c: (c.get('id') or c.get('password') or c.get('email')) if isinstance(c, dict) else None
        want = {ident(c): c for c in desired}
        have = {ident(c): c for c in actual}
        if None in want or None in have or len(want) != len(desired) or len(have) != len(actual):
            # No usable identity: compare in order.
            if len(desired) != len(actual):
                reasons.append('mismatch:' + path)
            else:
                for want_client, have_client in zip(desired, actual):
                    _covers(want_client, have_client, path + '[]', reasons)
            return
        if set(have) - set(want):
            reasons.append('rogue_clients_detected')
        if set(want) - set(have):
            reasons.append('missing_clients_detected')
        for client_key, client in want.items():
            if client_key in have:
                _covers(client, have[client_key], path + '[]', reasons)
        return
    if isinstance(desired, dict):
        if not isinstance(actual, dict):
            reasons.append('mismatch:' + path)
            return
        for name, value in desired.items():
            other = name if name in actual or ALIASES.get(name) not in actual else ALIASES[name]
            if other not in actual:
                if not _neutral(name, value):
                    reasons.append('missing:' + path + '.' + name)
                continue
            if name == 'privateKey' and actual[other] in MASKED:
                continue
            _covers(value, actual[other], path + '.' + name, reasons)
        for name, value in actual.items():
            if name in desired or ALIASES.get(name) in desired:
                continue
            # Fields the panel adds on its own (encryption, ocspStapling,
            # allocate, newer defaults...) never undo a value TunHub sent.
            # Sections whose every key TunHub owns must not keep a value it
            # dropped (e.g. sessionIDTable switched off in the app).
            if path == 'streamSettings' and name not in KNOWN_STREAM_KEYS:
                reasons.append('unknown_stream_key:' + name)
            elif path in OWNED_SECTIONS and not _neutral(name, value):
                reasons.append('unexpected:' + path + '.' + name)
        return
    if isinstance(desired, list):
        if not isinstance(actual, list):
            reasons.append('mismatch:' + path)
        elif key in SET_KEYS:
            if sorted(map(canonical, desired)) != sorted(map(canonical, actual)):
                reasons.append('mismatch:' + path)
        elif len(desired) != len(actual):
            reasons.append('mismatch:' + path)
        else:
            for index, (want, have) in enumerate(zip(desired, actual)):
                _covers(want, have, '%s[%d]' % (path, index), reasons)
        return
    # canonical() keeps True and 1, or 1 and '1', apart.
    if canonical(desired) != canonical(actual):
        reasons.append('mismatch:' + path)


def verify_inbound_spec(desired, actual_raw):
    """
    Pure-функция сверки спецификации.
    Возвращает (True, []) при полном семантическом совпадении
    или (False, ['reason_code_1', ...]) при расхождении.
    ЗАПРЕЩЕНО обращаться к БД внутри этой функции.

    Сравнивается каждое значение, которое отправляет TunHub (сертификаты,
    minVersion, все поля xhttp, fingerprint/spiderX/xver REALITY, sniffing,
    remark...). Поля, которые панель добавляет сама, не считаются расхождением.
    """
    if not isinstance(desired, dict) or not isinstance(actual_raw, dict):
        return False, ["invalid_input"]

    want = normalize_3xui_inbound(desired)
    have = normalize_3xui_inbound(actual_raw)
    reasons = []
    for key in MANAGED_ROOT_KEYS:
        if key not in want:
            continue
        if key == 'listen':
            if _wild(want.get('listen')) != _wild(have.get('listen')):
                reasons.append('mismatch_listen')
        elif key not in have:
            if not _neutral(key, want[key]):
                reasons.append('missing:' + key)
        else:
            _covers(want[key], have[key], key, reasons)
    return (len(reasons) == 0, reasons)


def subset(desired, actual, _key=""):
    """
    Семантическое сравнение desired против actual с учетом особенностей 3x-ui.
    Делегирует проверку verify_inbound_spec при сравнении корневых инбаундов.
    """
    if _key == "" and isinstance(desired, dict) and isinstance(actual, dict):
        if 'settings' in desired or 'streamSettings' in desired:
            ok, _ = verify_inbound_spec(desired, actual)
            return ok
    if _key in ('alpn', 'destOverride'):
        if isinstance(desired, list) and isinstance(actual, list):
            return set(desired) == set(actual)
    if _key == 'streamSettings' and isinstance(actual, dict):
        if any(k not in KNOWN_STREAM_KEYS for k in actual):
            return False
    if _key == 'clients':
        if not isinstance(desired, list) or not isinstance(actual, list):
            return False
        if len(desired) != len(actual):
            return False
        def client_key(c):
            if isinstance(c, dict):
                return c.get('id') or c.get('email') or ''
            return str(c)
        desired_sorted = sorted(desired, key=client_key)
        actual_sorted = sorted(actual, key=client_key)
        for d_client, a_client in zip(desired_sorted, actual_sorted):
            if client_key(d_client) != client_key(a_client):
                return False
            if not subset(d_client, a_client, 'client'):
                return False
        return True
    if isinstance(desired, dict):
        if not isinstance(actual, dict):
            return False
        for k, v in desired.items():
            if k not in actual:
                if v is None or v == {}:
                    continue
                return False
            if not subset(v, actual[k], k):
                return False
        return True
    if isinstance(desired, list):
        if not isinstance(actual, list) or len(desired) != len(actual):
            return False
        if desired and isinstance(desired[0], dict) and 'id' in desired[0]:
            actual_sorted = sorted(actual, key=lambda c: c.get('id', ''))
            desired_sorted = sorted(desired, key=lambda c: c.get('id', ''))
            return all(subset(a, b, '') for a, b in zip(desired_sorted, actual_sorted))
        return all(subset(a, b, '') for a, b in zip(desired, actual))
    return desired == actual


def wanted_inbound(payload, r, current=None):
    keys = material(payload['workspaceId'], r['id'], r.get('realitySeed'))
    clients = [dict(id=client_id(payload['workspaceId'], r['id'], u['id']),
        email='ar_' + r['id'] + '_' + u['id'], enable=u['enabled'],
        flow='xtls-rprx-vision' if r['transport'] == 'raw' else '',
        totalGB=0, expiryTime=0, limitIp=0, tgId=0, subId='', reset=0)
        for u in payload['users'] if not r.get('internal', False)]
    from egress_access import clients_for
    for service_client in clients_for(current):
        clients.append({**service_client, 'flow': 'xtls-rprx-vision' if r['transport'] == 'raw' else ''})
    stream = dict(network='tcp' if r['transport'] == 'raw' else 'xhttp', security=r['security'])
    if r['security'] == 'reality':
        stream['realitySettings'] = dict(show=False, target=r['target'], xver=0,
            # Owner policy: never gate REALITY clients by their reported version.
            minClientVer='0.0.0',
            serverNames=[r['sni']], privateKey=keys['privateKey'], shortIds=keys.get('shortIds', [keys['shortId']]),
            settings=dict(publicKey=keys['publicKey'], fingerprint=r.get('fingerprint', 'chrome'), serverName=r['sni'], spiderX='/'))
    else:
        stream['tlsSettings'] = dict(serverName=r['sni'], minVersion='1.2',
            alpn=['h2', 'http/1.1'], certificates=[dict(certificateFile=r['certificate'], keyFile=r['certificateKey'], usage='encipherment')])
    if r['transport'] == 'xhttp':
        stream['xhttpSettings'] = dict(path=r['path'], host=r['host'], mode=r['mode'], **copy.deepcopy(r.get('xhttp', {})))
        if 'sessionIDTable' in stream['xhttpSettings']:
            stream['xhttpSettings'].setdefault('sessionIDLength', '16-32')
    wanted = dict(remark=marker(payload['workspaceId'], r['id']), enable=r['enabled'],
        listen=r['listen'], port=r['port'], protocol='vless', expiryTime=0,
        settings=canonical(dict(clients=clients, decryption='none', fallbacks=[])),
        streamSettings=canonical(stream), sniffing=canonical(dict(enabled=True, destOverride=['http', 'tls', 'quic', 'fakedns'], metadataOnly=False, routeOnly=False)))
    if current:
        # Retain unknown unrelated panel fields. Only managed transport/client
        # configuration is replaced, after comparison with our last observation.
        return {**current, **wanted}
    return {**wanted, 'up': 0, 'down': 0, 'total': 0}


def owned_rows(store):
    return {row['id']: json.loads(row['data']) for row in store.db.execute('SELECT * FROM vless_resources')}


def locate(rows, workspace, resource):
    matches = [r for r in rows if r.get('remark') == marker(workspace, resource)]
    if len(matches) > 1: raise VlessError('vless_conflict')
    return matches[0] if matches else None


# Top-level panel columns TunHub never relies on for equality when they are
# absent from an older observation. 3x-ui adds such columns on upgrade with a
# default value (3.11: excludeFromSub=false); that is not a foreign edit.
_STRUCTURAL_KEYS = {'id', 'remark', 'enable', 'listen', 'port', 'protocol', 'settings', 'streamSettings', 'sniffing', 'tag'}


def _is_default(value):
    return value is None or value is False or value == 0 or value == '' or value == [] or value == {}


def observed_fingerprint(normalized, expected_hash=None):
    """digest(normalized), or expected_hash when the row differs from that observation
    only by panel-added top-level columns that still hold their default value."""
    actual = digest(normalized)
    if expected_hash is None or actual == expected_hash or not isinstance(normalized, dict):
        return actual
    import itertools
    optional = sorted(k for k, v in normalized.items() if k not in _STRUCTURAL_KEYS and _is_default(v))
    for size in range(1, min(len(optional), 6) + 1):
        for dropped in itertools.combinations(optional, size):
            if digest({k: v for k, v in normalized.items() if k not in dropped}) == expected_hash:
                return expected_hash
    return actual


def matches_observation(api, row, workspace, resource, observed_hash):
    """Confirm drift against the same endpoint used for saved readback.

    The list API may enrich a row with read-only fields absent from /get/:id.
    Only fetch the detail when the cheap list comparison differs; a genuine
    change in the persisted row must still fail the ownership check.
    """
    if row is None or observed_hash is None:
        return False
    normalized = normal(row)
    if observed_fingerprint(normalized, observed_hash) == observed_hash:
        return True
    # v41 and older saved /list fingerprints before originNodeGuid and
    # fallbackParent became read-only annotations in the current normalizer.
    # Accept that exact legacy representation during upgrade; the next
    # successful write replaces it with the current detail fingerprint.
    annotated = copy.deepcopy(normalized)
    for key in ('originNodeGuid', 'fallbackParent'):
        if key in row:
            annotated[key] = copy.deepcopy(row[key])
    if annotated != normalized and digest(annotated) == observed_hash:
        return True
    detail = api.call('/panel/api/inbounds/get/%d' % row['id'])
    if not isinstance(detail, dict) or detail.get('id') != row['id'] or detail.get('remark') != marker(workspace, resource):
        raise VlessError('vless_api_failed')
    return observed_fingerprint(normal(detail), observed_hash) == observed_hash


def preflight(store, payload, api, rows=None):
    check_revocations(store, payload)
    if rows is None:
        rows = api.call('/panel/api/inbounds/list')
    if not isinstance(rows, list): raise VlessError('vless_api_failed')
    saved = owned_rows(store)
    adopted = {}
    from relay_inbound import guard as relay_guard
    for r in payload['resources']:
        if 'adoption' in r:
            # A relay inbound stays internal and present until relay is off.
            if r['deleted'] or not r.get('internal', False):
                for row in rows:
                    if str(row.get('id')) == str(r['adoption'].get('sourceId')):
                        relay_guard(payload['panelId'], row['id'])
            import managed_existing
            adopted[r['id']] = managed_existing.preflight(store, payload, r, saved.get(r['id']), 'vless', inbounds=rows)
            continue
        current = locate(rows, payload['workspaceId'], r['id'])
        if current and (r['deleted'] or not r.get('internal', False)):
            relay_guard(payload['panelId'], current['id'])
        previous = saved.get(r['id'])
        if previous and previous['workspaceId'] != payload['workspaceId']: raise VlessError('vless_conflict')
        if current:
            matched = False
            if previous and previous.get('observedHash'):
                matched = matches_observation(api, current, payload['workspaceId'], r['id'], previous['observedHash'])
            if not matched:
                wanted = wanted_inbound(payload, r, current)
                desired = normal(wanted)
                actual = normal(current)
                for k in ('id', 'tag', 'up', 'down', 'total', 'userId', 'nodeId'):
                    desired.pop(k, None)
                    actual.pop(k, None)
                if subset(desired, actual) and not r.get('deleted'):
                    has_active_job = bool(store.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone())
                    if not has_active_job and previous and not previous.get('deleted'):
                        try:
                            detail = api.call('/panel/api/inbounds/get/%d' % current['id'])
                            detail_row = detail if isinstance(detail, dict) and detail.get('id') == current['id'] and detail.get('remark') == marker(payload['workspaceId'], r['id']) else current
                            previous['observedHash'] = digest(normal(detail_row))
                            previous['panelId'] = payload['panelId']
                            with store.db:
                                store.db.execute('INSERT INTO vless_resources VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data',
                                    (r['id'], canonical(previous)))
                        except Exception:
                            pass
                    matched = True
            if not matched:
                raise VlessError('vless_conflict')
        if previous and not current and not (previous.get('deleted') or r.get('deleted')): raise VlessError('vless_conflict')
    # Every currently managed resource in this workspace must participate, so a
    # stale device cannot silently drop clients/resources through a partial list.
    if any(p['workspaceId'] == payload['workspaceId'] and not p.get('deleted') and locate(rows, p['workspaceId'], rid) is not None and rid not in {r['id'] for r in payload['resources']} for rid, p in saved.items()):
        raise VlessError('vless_conflict')
    active = [r for r in payload['resources'] if r['enabled'] and not r['deleted'] and 'adoption' not in r]
    reserved = [(r['listen'], r['port'], r['id']) for r in active]
    # Rows this plan deletes free their port before anything is created
    # (VlessApply runs deletions first): replacing RAW by XHTTP on one port.
    removing = [row for r in payload['resources'] if r['deleted'] and 'adoption' not in r
                for row in [locate(rows, payload['workspaceId'], r['id'])] if row is not None]
    removing_ids = {row['id'] for row in removing}
    for i, (address, port, rid) in enumerate(reserved):
        for other_address, other_port, other_id in reserved[:i]:
            if port == other_port and (address == other_address or address in ('0.0.0.0','::') or other_address in ('0.0.0.0','::')):
                raise VlessError('vless_port_busy')
        current = locate(rows, payload['workspaceId'], rid)
        for other in rows:
            if other['id'] in removing_ids: continue
            if other.get('enable') and other.get('port') == port and (not current or other['id'] != current['id']):
                other_listen = other.get('listen') or ''
                # Two specific non-wildcard addresses on the same port can coexist.
                if other_listen not in ('', '0.0.0.0', '::') and address not in ('0.0.0.0', '::') and other_listen != address:
                    continue
                raise VlessError('vless_port_busy')
        freed = any(holds_listener(row, address, port) for row in removing + [current])
        if not freed and not port_available(_wild(address), port):
            raise VlessError('vless_port_busy')
    for r in active:
        if r['security'] == 'tls':
            matched = command(['/usr/bin/openssl','x509','-in',r['certificate'],'-noout','-checkhost',r['sni']])
            if b'does match certificate' not in matched: raise VlessError('vless_invalid')
            command(['/usr/bin/openssl','x509','-in',r['certificate'],'-noout','-checkend','3600'])
            # Xray validates key matching and file readability below.
        config = wanted_inbound(payload, r)
        inbound = dict(listen=r['listen'], port=r['port'], protocol='vless',
            settings=json.loads(config['settings']), streamSettings=json.loads(config['streamSettings']))
        inbound['settings']['clients'] = [c for c in inbound['settings']['clients'] if c['enable']]
        command([str(PANEL / 'bin/xray-linux-amd64'),'run','-test','-config','stdin:'], input_data=canonical(dict(inbounds=[inbound],outbounds=[dict(protocol='freedom')])).encode())
    fingerprint = digest(dict(rows=sorted([normal(r) for r in rows], key=lambda r:r['id']), saved=saved, desired=payload, adopted=adopted))
    return dict(fingerprint=fingerprint, resources=len(payload['resources']), users=len(payload['users']),
                creates=sum(locate(rows,payload['workspaceId'],r['id']) is None and not r['deleted'] for r in payload['resources']),
                deletes=sum(r['deleted'] and locate(rows,payload['workspaceId'],r['id']) is not None for r in payload['resources']),
                updates=sum(locate(rows,payload['workspaceId'],r['id']) is not None and not r['deleted'] for r in payload['resources']))


def plan(store, req):
    payload = parse_payload(req['payload'])
    if payload['panelId'] != req['id']: raise VlessError()
    return preflight(store, payload, panel_for(store, payload['panelId']))


def state(store, panel_id, pending_job=None, api=None):
    if api is None:
        api = panel_for(store, panel_id)
    rows = api.call('/panel/api/inbounds/list')
    result = []
    for rid, saved in owned_rows(store).items():
        if saved.get('adopted'):
            import managed_existing
            result.append(managed_existing.state(store, saved, 'vless', pending_job, inbounds=rows))
            continue
        current = locate(rows, saved['workspaceId'], rid)
        if current is None:
            is_deleted = True
            confirmed = True
            exists = False
            if not saved.get('deleted'):
                saved['deleted'] = True
                saved['observedHash'] = None
                with store.db:
                    store.db.execute('INSERT INTO vless_resources VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data',
                        (rid, canonical(saved)))
        else:
            is_deleted = False
            exists = True
            deleted_changed = False
            if saved.get('deleted'):
                saved['deleted'] = False
                if not saved.get('observedHash'):
                    saved['observedHash'] = digest(normal(current))
                deleted_changed = True
            panel_updated = False
            if saved.get('panelId') != panel_id:
                saved['panelId'] = panel_id
                panel_updated = True
            if deleted_changed or panel_updated:
                with store.db:
                    store.db.execute('INSERT INTO vless_resources VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data',
                        (rid, canonical(saved)))
            confirmed = matches_observation(api, current, saved['workspaceId'], rid, saved.get('observedHash'))
            if not confirmed:
                try:
                    payload = dict(
                        workspaceId=saved['workspaceId'],
                        panelId=panel_id,
                        resources=[saved['spec']],
                        users=[{'id': c['id'], 'enabled': c.get('enable', c.get('enabled', True))} for c in saved.get('clients', [])]
                    )
                    wanted = wanted_inbound(payload, saved['spec'], current)
                    ok, _ = verify_inbound_spec(wanted, current)
                    if ok:
                        confirmed = True
                except Exception:
                    pass
        observation = dict(id=rid, spec=saved['spec'], workspaceId=saved['workspaceId'],
            confirmed=confirmed, deleted=is_deleted, exists=exists,
            publicKey=saved['publicKey'], shortId=saved['shortId'],
            clients=saved['clients'], revision=saved['revision'])
        if not confirmed and current is not None:
            observation['reason'] = unconfirmed_reason(current)
        result.append(observation)
    return result


PROBE_EMAIL = 'ar_probe_'


def unconfirmed_reason(row):
    """Why a readable row differs from what was confirmed: a diagnostic
    client of a connection check is still in it (it goes with the check), or
    the row itself changed."""
    settings = normal(row).get('settings')
    clients = settings.get('clients') if isinstance(settings, dict) else None
    if any(isinstance(c, dict) and str(c.get('email') or '').startswith(PROBE_EMAIL) for c in clients or []):
        return 'probe_client'
    return 'changed'


def _skeleton(row):
    """A row without its clients: what a client change leaves as it was."""
    value = normal(row)
    if isinstance(value.get('settings'), dict):
        value['settings'].pop('clients', None)
    return canonical(value)


def _api_address():
    """host:port of the running Xray's API inbound, from the config 3x-ui
    generated for it, or None when it cannot be read."""
    path = PANEL / 'bin/config.json'
    try:
        safe_file(path, 16777216)
        config = json.loads(path.read_text())
        tag = config['api']['tag']
        for inbound in config.get('inbounds') or []:
            if isinstance(inbound, dict) and tag and inbound.get('tag') == tag:
                port = inbound.get('port')
                if type(port) is int and (inbound.get('listen') or '127.0.0.1') == '127.0.0.1':
                    return '127.0.0.1:%d' % port
    except (OSError, ValueError, KeyError, TypeError, PanelError):
        pass
    return None


def _live_clients(address, tag):
    """(email, id, flow) of every user the running Xray serves on inbound
    tag, or None when its API does not answer. Kept in memory only: the
    reply carries client UUIDs."""
    if not isinstance(tag, str) or not tag:
        return None
    try:
        reply = json.loads(command([str(PANEL / 'bin/xray-linux-amd64'), 'api', 'inbounduser',
                                    '-server=' + address, '-timeout=3', '-tag=' + tag], timeout=10).decode())
        return {(u['email'], u['account']['id'], u['account'].get('flow') or '')
                for u in reply.get('users') or []}
    except (OSError, ValueError, KeyError, TypeError, AttributeError, PanelError, subprocess.SubprocessError):
        return None


def _wanted_clients(row):
    try:
        return {(c['email'], c['id'], c.get('flow') or '')
                for c in normal(row)['settings']['clients'] if c.get('enable', True)}
    except (KeyError, TypeError):
        return None


def job_rows(rows, p):
    """The live rows of the job's resources that are not being deleted."""
    found = []
    for r in p['resources']:
        if r['deleted']:
            continue
        if 'adoption' in r:
            row = next((row for row in rows if str(row.get('id')) == r['adoption']['sourceId']), None)
        else:
            row = locate(rows, p['workspaceId'], r['id'])
        if row is not None:
            found.append(row)
    return found


def needs_restart(store, p, rows, job_id):
    """Whether Xray must restart to serve what this job wrote.

    3x-ui applies a client change to the running Xray through its API, and
    a restart costs every VLESS user the connection (REALITY inbounds take
    10-15 s to pass traffic again). It is skipped only when every inbound of
    the job differs from its state before the job in clients alone, and the
    running Xray serves exactly the enabled clients of each such inbound.
    Anything else, or an API that does not answer, restarts as before."""
    if any('adoption' in r for r in p['resources']):
        return True
    backup = store.directory / ('vless-backup-' + job_id + '.json')
    try:
        safe_file(backup, 16777216)
        before_rows = json.loads(backup.read_text()).get('rows', [])
    except (OSError, ValueError, AttributeError, PanelError):
        return True
    address = None
    for r in p['resources']:
        before = locate(before_rows, p['workspaceId'], r['id'])
        after = locate(rows, p['workspaceId'], r['id'])
        if before is None and after is None:
            continue
        if before is None or after is None or _skeleton(before) != _skeleton(after):
            return True
        if canonical(normal(before)) == canonical(normal(after)) or not after.get('enable'):
            continue  # Untouched, or an inbound the running Xray does not serve.
        address = address or _api_address()
        wanted = _wanted_clients(after)
        if address is None or wanted is None or _live_clients(address, after.get('tag')) != wanted:
            return True
    return False


class VlessApply:
    def __init__(self, store, req):
        self.store, self.req = store, req
        self.payload = parse_payload(req['payload'])
        if req['count'] != len(self.payload['resources']) + 2 or req['interval'] != 1: raise VlessError()
        # Deletions first so a freed port can be reused in the same job; a
        # stable sort keeps the order deterministic for resumed checkpoints.
        self.order = sorted(range(len(self.payload['resources'])), key=lambda i: not self.payload['resources'][i]['deleted'])

    def step(self, checkpoint):
        p, db = self.payload, self.store.db
        check_revocations(self.store, p)
        api = panel_for(self.store, p['panelId'])
        job_id = self.req['id']
        readiness = None
        if checkpoint == 0:
            rows = api.call('/panel/api/inbounds/list')
            preview = preflight(self.store, p, api, rows=rows)
            if preview['fingerprint'] != self.req['fingerprint']: raise VlessError('vless_conflict')
            check_revocations(self.store, p, persist=True)
            backup = self.store.directory / ('vless-backup-' + job_id + '.json')
            if not backup.exists():
                from panel_clients import capture
                deleted = [r for r in p['resources'] if r['deleted'] and 'adoption' not in r]
                listed = api.call('/panel/api/clients/list') if deleted else []
                refs = {r['id']: capture(row, listed) for r in deleted
                        if (row := locate(rows, p['workspaceId'], r['id'])) is not None}
                atomic_file(backup, canonical(dict(rows=rows, resources=owned_rows(self.store), clientRefs=refs)).encode())
            code = 'vless_preparing'
        elif checkpoint <= len(p['resources']):
            r = p['resources'][self.order[checkpoint - 1]]
            if 'adoption' in r:
                import managed_existing
                managed_existing.apply(self.store, self.req, p, r, owned_rows(self.store).get(r['id']), 'vless', checkpoint)
                return
            rows = api.call('/panel/api/inbounds/list')
            current = locate(rows, p['workspaceId'], r['id'])
            previous = owned_rows(self.store).get(r['id'])
            wanted = wanted_inbound(p, r, current)
            desired = normal(wanted)
            for k in ('id','tag','up','down','total','userId','nodeId'): desired.pop(k,None)
            already = current is None if r['deleted'] else current is not None and subset(desired, normal(current))
            created_id = observed = None
            if not already:
                if current and (not previous or not matches_observation(api, current, p['workspaceId'], r['id'], previous['observedHash'])) \
                        and not self.resumable(r, wanted, current): raise VlessError('vless_conflict')
                if not current and previous and not (previous.get('deleted') or r.get('deleted')): raise VlessError('vless_conflict')
                if r['deleted']:
                    if current: api.call('/panel/api/inbounds/del/%d' % current['id'], {})
                elif current:
                    from panel_clients import converge
                    observed = converge(api, current['id'], wanted)
                else:
                    created = api.call('/panel/api/inbounds/add', wanted)
                    if isinstance(created, dict) and isinstance(created.get('id'), int):
                        created_id = created['id']
            readback_id = current['id'] if current and not r['deleted'] else created_id
            if readback_id is not None:
                if observed is None:
                    observed = api.call('/panel/api/inbounds/get/%d' % readback_id)
                if not isinstance(observed, dict) or observed.get('remark') != marker(p['workspaceId'], r['id']):
                    raise VlessError('vless_api_failed')
            else:
                observed = locate(api.call('/panel/api/inbounds/list'), p['workspaceId'], r['id'])
            if r['deleted']:
                if observed is not None: raise VlessError('vless_api_failed')
                from panel_clients import cleanup
                backup = self.store.directory / ('vless-backup-' + job_id + '.json')
                safe_file(backup, 16777216)
                refs = json.loads(backup.read_text()).get('clientRefs', {}).get(r['id'], [])
                cleanup(api, refs)
            elif observed is None or not subset(desired, normal(observed)):
                raise VlessError('vless_api_failed')
            keys = material(p['workspaceId'], r['id'], r.get('realitySeed'))
            data = dict(workspaceId=p['workspaceId'], panelId=p['panelId'], spec=r,
                observedHash=digest(normal(observed)) if observed else None, deleted=r['deleted'],
                publicKey=keys['publicKey'], shortId=keys['shortId'], revision=digest(p),
                clients=[dict(id=u['id'], uuid=client_id(p['workspaceId'],r['id'],u['id']),enabled=u['enabled']) for u in p['users'] if not r.get('internal', False)])
            with db:
                db.execute('INSERT INTO vless_resources VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data', (r['id'], canonical(data)))
                self.store.checkpoint(job_id, checkpoint + 1, 'vless_applying', self.req['count'])
            return
        else:
            restarted = needs_restart(self.store, p, api.call('/panel/api/inbounds/list'), job_id)
            if restarted:
                restart(api)
            for r in state(self.store, p['panelId'], pending_job=job_id, api=api):
                if r['workspaceId'] == p['workspaceId'] and not r['confirmed']: raise VlessError('vless_conflict')
            # The device checks right after the job and repeats a failure
            # only when told the inbounds may still be starting (v112+).
            # Without a restart the running Xray already serves them. After
            # one a TLS handshake confirms a TLS row, not a REALITY one: it
            # holds authenticated handshakes until its probe of the target
            # ended (VM: 5 s more), and only a client with its keys sees that.
            rows = job_rows(api.call('/panel/api/inbounds/list'), p) if restarted else []
            late = await_inbounds(rows) if restarted else 0
            readiness = 'inbound_not_ready' if late or any(map(is_reality, rows)) else 'inbound_ready'
            code = 'vless_checking'
        with db:
            if readiness:
                self.store.event(job_id, readiness, checkpoint + 1, self.req['count'])
            self.store.checkpoint(job_id, checkpoint + 1, code, self.req['count'])

    def resumable(self, r, wanted, current):
        """current is this job's own unfinished write: on 3x-ui 3.9+ one
        resource takes several panel calls, and a crash between them leaves
        a row that matches neither the observation nor the wanted row."""
        backup = self.store.directory / ('vless-backup-' + self.req['id'] + '.json')
        if not backup.exists():
            return False
        safe_file(backup, 16777216)
        before = locate(json.loads(backup.read_text()).get('rows', []), self.payload['workspaceId'], r['id'])
        from panel_clients import in_transition
        return in_transition(before, wanted, current)

    def recover(self, checkpoint):
        """After a failed resource step, put an adopted inbound back as it was
        inspected before the step. Returns the job status, or None when there
        is nothing this job may undo (own inbounds keep the resumable
        partially applied state; the final restart/verification step is not
        a single resource). Raises when restoring failed."""
        p = self.payload
        if not 1 <= checkpoint <= len(p['resources']):
            return None
        r = p['resources'][self.order[checkpoint - 1]]
        if 'adoption' not in r:
            return None
        import managed_existing
        status = 'failed' if checkpoint == 1 else 'partially_applied'
        return status if managed_existing.restore(self.store, self.req, p, r, owned_rows(self.store).get(r['id']), 'vless') else None

    def rollback(self):
        """Cancellation before checkpoint 1 (the only caller): no panel effect
        exists yet, since step 0 only reads the panel and writes the backup.
        Restore just the registry rows of this workspace; a panel restore here
        would overwrite edits made by others since the backup was taken."""
        workspace = self.payload['workspaceId']

        def restore(data):
            with self.store.db:
                for rid, saved in owned_rows(self.store).items():
                    if isinstance(saved, dict) and saved.get('workspaceId') == workspace:
                        self.store.db.execute('DELETE FROM vless_resources WHERE id=?', (rid,))
                for rid, saved in data.get('resources', {}).items():
                    if isinstance(saved, dict) and saved.get('workspaceId') == workspace:
                        self.store.db.execute('INSERT OR REPLACE INTO vless_resources VALUES (?,?)', (rid, canonical(saved)))
        restore_backup(self.store.directory / ('vless-backup-' + self.req['id'] + '.json'), restore)


def is_reality(row):
    """An enabled REALITY row."""
    value = normal(row) if isinstance(row, dict) else {}
    stream = value.get('streamSettings')
    return bool(value.get('enable')) and isinstance(stream, dict) and stream.get('security') == 'reality'


def tls_endpoints(rows):
    """(host, port, sni) a local client reaches each enabled REALITY or TLS
    row on, with the SNI the row answers to. Rows without TLS (a foreign
    inbound) have nothing to wait for."""
    from upgrade_probe import probe_address
    found = []
    for row in rows:
        value = normal(row) if isinstance(row, dict) else {}
        stream = value.get('streamSettings')
        if not value.get('enable') or not isinstance(stream, dict):
            continue
        if stream.get('security') == 'reality':
            names = (stream.get('realitySettings') or {}).get('serverNames') or []
        elif stream.get('security') == 'tls':
            names = [(stream.get('tlsSettings') or {}).get('serverName')]
        else:
            continue
        host, port = probe_address(value.get('listen')), value.get('port')
        if host and type(port) is int and names and isinstance(names[0], str) and names[0]:
            found.append((host, port, names[0]))
    return found


def await_inbounds(rows, budget=INBOUND_WAIT, label='vless'):
    """After an Xray restart, wait (bounded) until every enabled REALITY or
    TLS row completes a TLS handshake to its own SNI: Xray listens and TLS
    works. For a REALITY row that is not yet its clients' handshake (see
    upgrade_probe.tls_ready). Not ready only logs counts: the job's own
    result is already confirmed by reading the panel.
    Returns how many rows were not ready."""
    from upgrade_probe import tls_ready
    endpoints = tls_endpoints(rows)
    if not endpoints:
        return 0
    started = time.monotonic()
    deadline = started + budget
    late = sum(1 for host, port, sni in endpoints if tls_ready(host, port, sni, deadline) is None)
    if late:
        sys.stderr.write('[runner] %s inbounds not ready after %.1f s: %d of %d\n'
                         % (label, time.monotonic() - started, late, len(endpoints)))
    else:
        sys.stderr.write('[runner] %s inbounds answer TLS after %.1f s: %d\n'
                         % (label, time.monotonic() - started, len(endpoints)))
    return late


def restart(api):
    """Restart the panel's Xray and wait until it runs again."""
    from panel_api import restart_xray
    try:
        restart_xray(api)
    except ValueError:
        raise VlessError('vless_api_failed') from None
