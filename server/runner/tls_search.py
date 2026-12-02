"""REALITY target search run by this server (FR-SNI; owner, 2026-12-02).

A search from the device knocked on the server's neighbours from the home
network, and the provider then limited VPN from that network to the server's
range for a while. Here the server knocks itself, as XTLS/RealiTLScanner is
usually run, and the search goes on while the app is closed.

A probe is the device scanner's (native/mihomo/scanner) in the same JSON:
an IP:port with an optional SNI, the certificate observed and checked
separately. Python's ssl cannot name the negotiated key exchange, so only
X25519 is offered: a completed handshake means the target accepts it. With
an OpenSSL that cannot restrict the groups the group is reported as unknown.

The search has the device search's phases (discovery without SNI, names of
TLS 1.3 certificates confirmed with SNI and DNS, a repeat for stability) and
the device's checkpoint format, so the app reads its state as its own. The
repeat covers every pair passing the hard gates, a superset of the best few
the app picks by score. One daemon thread runs searches; the RPC only
creates a search, marks it cancelled or reads it. Read-only towards the
system: nothing but its own state files is written.
"""
import ipaddress
import json
import random
import re
import socket
import ssl
import threading
import time
from pathlib import Path

from panel import atomic_file, safe_file

ROOT = Path('/var/lib/antirkn-runner/tls-search')
KEEP = 8
MAX_ADDRESSES = 1024
MAX_NAMES = 8
# A search that has not finished by then is stopped: a lost one must not
# knock on its range forever.
MAX_RUNTIME = 3 * 3600
ACTIVE = ('discovery', 'confirmation', 'stability')
_ID = re.compile('[a-f0-9]{32}')
_HOST = re.compile(r'([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?')
_WILDCARD = re.compile(r'\*\.([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?')
# IANA special-purpose ranges, as in the device scanner and
# IpAddress.isGloballyReachableUnicast.
_SPECIAL = [ipaddress.ip_network(p) for p in (
    '0.0.0.0/8', '100.64.0.0/10', '192.0.0.0/24', '192.0.2.0/24', '192.88.99.0/24', '198.18.0.0/15',
    '198.51.100.0/24', '203.0.113.0/24', '240.0.0.0/4',
    '::/8', '64:ff9b::/96', '64:ff9b:1::/48', '100::/64', '2001::/32', '2001:2::/48', '2001:10::/28',
    '2001:db8::/32', '3fff::/20', '5f00::/16')]
_GROUPS = ('X25519', 'X25519MLKEM768', '')


class SearchError(Exception):
    def __init__(self, code='invalid'):
        super().__init__(code)
        self.code = code


def public(text):
    """The canonical global unicast address ``text`` or None."""
    try:
        ip = ipaddress.ip_address(text)
    except ValueError:
        return None
    if str(ip) != text or ip.version == 6 and ip.ipv4_mapped is not None:
        return None
    if (ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_multicast or ip.is_unspecified
            or ip.is_reserved or any(ip in n for n in _SPECIAL if n.version == ip.version)):
        return None
    return ip


def valid_sni(name):
    if not name or len(name) > 253 or not _HOST.fullmatch(name):
        return False
    try:
        ipaddress.ip_address(name)
        return False
    except ValueError:
        return True


def _text(value):
    """A short printable hint; certificate fields are untrusted input."""
    out, size = [], 0
    for ch in str(value):
        if not ch.isprintable():
            continue
        size += len(ch.encode('utf-8'))
        if size > 64:
            break
        out.append(ch)
    return ''.join(out)


def _field(name, key):
    for rdn in name or ():
        for k, v in rdn:
            if k == key:
                return v
    return ''


def _certificate(cert, sni):
    names, seen = [], set()
    total = 0
    for kind, raw in cert.get('subjectAltName', ()):
        if kind != 'DNS':
            continue
        name = raw.lower().rstrip('.')
        if name in seen or len(name) > 253 or not (_HOST.fullmatch(name) or _WILDCARD.fullmatch(name)):
            continue
        seen.add(name)
        total += 1
        if len(names) < MAX_NAMES:
            names.append(name)
    issuer = _field(cert.get('issuer'), 'organizationName') or _field(cert.get('issuer'), 'commonName')
    return dict(names=names, namesTotal=total, commonName=_text(_field(cert.get('subject'), 'commonName')),
                issuer=_text(issuer), notBefore=int(ssl.cert_time_to_seconds(cert['notBefore'])),
                notAfter=int(ssl.cert_time_to_seconds(cert['notAfter'])),
                verify='valid' if sni else 'chain_only')


def _context(sni):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_default_certs()
    ctx.set_alpn_protocols(['h2', 'http/1.1'])
    ctx.check_hostname = bool(sni)
    try:
        ctx.set_ecdh_curve('X25519')
        group = 'X25519'
    except (ValueError, ssl.SSLError):
        group = ''
    return ctx, group


def _resolve(sni, ip, limit, out):
    def work():
        try:
            family = socket.AF_INET6 if ip.version == 6 else socket.AF_INET
            found = {ipaddress.ip_address(a[4][0].split('%')[0]) for a in
                     socket.getaddrinfo(sni, None, family, socket.SOCK_STREAM)}
            out['dns'] = 'match' if ip in found else 'mismatch' if found else 'unresolved'
        except (OSError, ValueError, UnicodeError):
            out['dns'] = 'unresolved'
    thread = threading.Thread(target=work, daemon=True)
    thread.start()
    return lambda: thread.join(limit) or out.get('dns', 'unresolved')


def _handshake_failure(error):
    if isinstance(error, socket.timeout):
        return 'timeout'
    if isinstance(error, ssl.SSLError) and 'ALERT' in (error.reason or '').upper():
        return 'alert'
    if isinstance(error, (ConnectionResetError, BrokenPipeError, ssl.SSLEOFError, ssl.SSLZeroReturnError)):
        return 'reset'
    text = str(error).lower()
    return 'reset' if 'eof' in text or 'reset' in text else 'failed'


def probe(target, connect_ms, handshake_ms, resolve):
    """One observation of ``target`` (ip, port, sni) in the scanner's form."""
    ip = ipaddress.ip_address(target['ip'])
    sni = target['sni']
    p = dict(ip=target['ip'], port=target['port'], sni=sni, reach='', tls='', tcpMs=0, tlsMs=0,
             version='', alpn='', group='', dns='')
    dns = None
    if resolve and sni:
        dns = _resolve(sni, ip, min(3.0, (connect_ms + handshake_ms) / 1000), {})
    try:
        started = time.monotonic()
        try:
            sock = socket.create_connection((target['ip'], target['port']), timeout=connect_ms / 1000)
        except ConnectionRefusedError:
            p['reach'] = 'refused'
            return p
        except socket.timeout:
            p['reach'] = 'timeout'
            return p
        except OSError as error:
            p['reach'] = 'timeout' if 'timed out' in str(error).lower() else 'unreachable'
            return p
        p['reach'], p['tcpMs'] = 'ok', int((time.monotonic() - started) * 1000)
        with sock:
            sock.settimeout(handshake_ms / 1000)
            ctx, group = _context(sni)
            started = time.monotonic()
            try:
                tls = ctx.wrap_socket(sock, server_hostname=sni or None)
            except ssl.SSLCertVerificationError as error:
                # The handshake reached the certificate; what it offered
                # beyond it is unknown, so it is never suitable.
                p['tls'], p['tlsMs'] = 'ok', int((time.monotonic() - started) * 1000)
                p['version'] = 'other'
                code = getattr(error, 'verify_code', 0)
                p['certificate'] = dict(
                    names=[], namesTotal=0, commonName='', issuer='', notBefore=0, notAfter=0,
                    verify='expired' if code in (9, 10) else 'name_mismatch' if code == 62 else 'untrusted')
                return p
            except (OSError, ValueError) as error:
                p['tls'] = _handshake_failure(error)
                return p
            with tls:
                p['tls'], p['tlsMs'] = 'ok', int((time.monotonic() - started) * 1000)
                p['version'] = {'TLSv1.3': '1.3', 'TLSv1.2': '1.2'}.get(tls.version(), 'other')
                alpn = tls.selected_alpn_protocol()
                p['alpn'] = alpn if alpn in ('h2', 'http/1.1') else ''
                p['group'] = group
                cert = tls.getpeercert()
                if cert:
                    try:
                        p['certificate'] = _certificate(cert, sni)
                    except (KeyError, ValueError, TypeError):
                        pass
        return p
    finally:
        if dns is not None:
            p['dns'] = dns()


def _round(targets, settings, resolve):
    """Probes ``targets`` at once (at most the concurrency), in order."""
    out = [None] * len(targets)

    def work(i):
        try:
            out[i] = probe(targets[i], settings['connectMs'], settings['handshakeMs'], resolve)
        except Exception:
            out[i] = dict(targets[i], reach='unreachable', tls='', tcpMs=0, tlsMs=0, version='', alpn='',
                          group='', dns='unresolved' if resolve and targets[i]['sni'] else '')
    threads = [threading.Thread(target=work, args=(i,), daemon=True) for i in range(len(targets))]
    for t in threads:
        t.start()
    limit = (settings['connectMs'] + settings['handshakeMs']) / 1000 + 4
    for t in threads:
        t.join(limit)
    return [p for p in out if p is not None]


def candidates(cert):
    """The device's realitySniCandidates: certificate names usable as SNI."""
    names = [n for n in cert['names'] if valid_sni(n)]
    common = cert['commonName'].lower()
    if valid_sni(common):
        names.append(common)
    return list(dict.fromkeys(names))


def pairs_for(state):
    settings = state['settings']
    port = state['plan']['port']
    eligible = [p for p in state['discoveries'] if p['tls'] == 'ok' and p['version'] == '1.3'
                and p.get('certificate') and candidates(p['certificate'])]
    eligible.sort(key=lambda p: (p['tlsMs'], ipaddress.ip_address(p['ip'])))
    out = []
    for p in eligible:
        for name in candidates(p['certificate'])[:settings['namesPerAddress']]:
            if len(out) >= settings['maxPairs']:
                return out
            out.append(dict(ip=p['ip'], port=port, sni=name))
    return out


def passes_gates(p):
    cert = p.get('certificate') or {}
    return (p['tls'] == 'ok' and p['version'] == '1.3' and p['alpn'] == 'h2' and p['group'] in _GROUPS
            and cert.get('verify') == 'valid')


def _key(p):
    return '%s|%d|%s' % (p['ip'], p['port'], p['sni'])


def decode(payload):
    """The start request, checked as strictly as the device scanner's."""
    try:
        value = json.loads(payload)
        keys = {'id', 'plan', 'concurrency', 'connectMs', 'handshakeMs', 'pauseMs', 'jitterMs', 'maxPairs',
                'namesPerAddress'}
        if type(value) is not dict or set(value) != keys or not _ID.fullmatch(str(value['id'])):
            raise ValueError()
        for key, low, high in (('concurrency', 1, 16), ('connectMs', 300, 3000), ('handshakeMs', 500, 5000),
                               ('pauseMs', 0, 10000), ('jitterMs', 0, 10000), ('maxPairs', 1, 64),
                               ('namesPerAddress', 1, 4)):
            if type(value[key]) is not int or not low <= value[key] <= high:
                raise ValueError()
        plan = value['plan']
        if type(plan) is not dict or set(plan) != {'addresses', 'port', 'server'}:
            raise ValueError()
        addresses = plan['addresses']
        if (type(addresses) is not list or not 1 <= len(addresses) <= MAX_ADDRESSES
                or type(plan['port']) is not int or not 1 <= plan['port'] <= 65535
                or type(plan['server']) is not str or len(plan['server']) > 45
                or len(set(map(str, addresses))) != len(addresses)
                or any(type(a) is not str or public(a) is None for a in addresses)):
            raise ValueError()
        return value
    except (ValueError, TypeError, KeyError):
        raise SearchError('invalid') from None


def _path(search_id):
    return ROOT / (search_id + '.json')


def _marker(search_id):
    return ROOT / (search_id + '.cancel')


def _root():
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    meta = ROOT.lstat()
    if ROOT.is_symlink() or not ROOT.is_dir() or meta.st_uid != 0 or meta.st_mode & 0o022:
        raise SearchError('conflict')


def _read(path):
    safe_file(path, max_size=4194304)
    return json.loads(path.read_text())


def _write(state):
    state['updatedAt'] = int(time.time())
    atomic_file(_path(state['id']), json.dumps(state, separators=(',', ':')).encode())


def _states():
    if not ROOT.exists():
        return []
    out = []
    for path in sorted(ROOT.glob('*.json')):
        if not _ID.fullmatch(path.stem):
            continue
        try:
            out.append(_read(path))
        except Exception:
            continue
    return out


def start(payload):
    """Creates the search, or returns it when it exists (a repeated start).
    A new search stops the others: one range is knocked on at a time."""
    value = decode(payload)
    _root()
    path = _path(value['id'])
    if path.exists():
        return public_state(_read(path))
    for other in _states():
        if other.get('phase') in ACTIVE:
            atomic_file(_marker(other['id']), b'')
    settings = {k: value[k] for k in value if k not in ('id', 'plan')}
    state = dict(version=1, id=value['id'], plan=value['plan'], network='server',
                 startedAt=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), started=int(time.time()),
                 settings=settings, phase='discovery', code='', processed=0, total=len(value['plan']['addresses']),
                 discoveries=[], pairs=[], repeats=[])
    _write(state)
    return public_state(state)


def public_state(state):
    return {k: v for k, v in state.items() if k not in ('settings', 'started')}


def read(search_id):
    path = _path(search_id)
    if not path.exists():
        return dict(id=search_id, phase='failed', code='search_missing')
    state = _read(path)
    if state.get('phase') in ACTIVE and _marker(search_id).exists():
        state = dict(state, phase='cancelled', code='cancelled')
    return public_state(state)


def cancel(search_id):
    _root()
    if _path(search_id).exists():
        atomic_file(_marker(search_id), b'')


def _cleanup():
    states = _states()
    done = sorted((s for s in states if s.get('phase') not in ACTIVE), key=lambda s: s.get('updatedAt', 0))
    for old in done[:max(0, len(states) - KEEP)]:
        for path in (_path(old['id']), _marker(old['id'])):
            try:
                path.unlink()
            except FileNotFoundError:
                pass


def run(state, stop):
    """Runs ``state`` from its checkpoint to the end, writing it after every
    round. Returns early when ``stop`` is set; the next daemon resumes."""
    settings = state['settings']
    first = [True]

    def cancelled():
        return _marker(state['id']).exists() or time.time() - state.get('started', 0) > MAX_RUNTIME

    def rounds(todo, resolve, store):
        size = settings['concurrency']
        for offset in range(0, len(todo), size):
            if not first[0]:
                pause = settings['pauseMs'] + random.randint(0, settings['jitterMs'])
                if stop.wait(pause / 1000):
                    return False
            first[0] = False
            if stop.is_set():
                return False
            if cancelled():
                timeout = not _marker(state['id']).exists()
                state.update(phase='failed' if timeout else 'cancelled', code='timeout' if timeout else 'cancelled')
                return False
            for p in _round(todo[offset:offset + size], settings, resolve):
                store.append(p)
                state['processed'] += 1
            _write(state)
        return True

    def begin(phase, done, total):
        state.update(phase=phase, processed=done, total=total)
        _write(state)

    if state['phase'] == 'discovery':
        seen = {p['ip'] for p in state['discoveries']}
        todo = [dict(ip=a, port=state['plan']['port'], sni='') for a in state['plan']['addresses'] if a not in seen]
        # Not in address order: a sweep through a subnet is a port scan's shape.
        random.shuffle(todo)
        if not rounds(todo, False, state['discoveries']):
            return _finish(state)
        begin('confirmation', 0, 0)
    if state['phase'] == 'confirmation':
        pairs = pairs_for(state)
        seen = {_key(p) for p in state['pairs']}
        begin('confirmation', len(seen), len(pairs))
        if not rounds([p for p in pairs if _key(p) not in seen], True, state['pairs']):
            return _finish(state)
        begin('stability', 0, 0)
    if state['phase'] == 'stability':
        best = sorted((p for p in state['pairs'] if passes_gates(p)), key=lambda p: p['tlsMs'])
        seen = {_key(p) for p in state['repeats']}
        begin('stability', len(seen), len(best))
        todo = [dict(ip=p['ip'], port=p['port'], sni=p['sni']) for p in best if _key(p) not in seen]
        if not rounds(todo, False, state['repeats']):
            return _finish(state)
        state.update(phase='done', code='done')
    return _finish(state)


def _finish(state):
    if state['phase'] not in ACTIVE:
        _write(state)
        try:
            _marker(state['id']).unlink()
        except FileNotFoundError:
            pass
    return state


def serve(stop, interval=2.0):
    """The daemon thread: runs active searches, oldest first."""
    while not stop.is_set():
        try:
            _cleanup()
            active = sorted((s for s in _states() if s.get('phase') in ACTIVE), key=lambda s: s.get('started', 0))
            if active:
                run(active[0], stop)
                continue
        except Exception as error:
            import sys
            sys.stderr.write('[runner] tls search skipped: %s\n' % type(error).__name__)
        stop.wait(interval)
