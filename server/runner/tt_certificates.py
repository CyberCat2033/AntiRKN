"""Certificate issuance, imported/server PEM pairs and independent renewal.

External issuers retain ownership. Only valid pairs are activated, and every
active linked TrustTunnel service is RESTARTED after an actual certificate
change. The timer uses the same lock as endpoint jobs.
"""
import sys
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import ssl
import tempfile
import time
sys.path.insert(0, str(Path(__file__).resolve().parent))

from tt_common import (CERT_ROOT, STATE, TtError, active, address, available,
    canonical, digest, domain, identifier, ip, lock, mkdir, read, run, safe_path)
from apt import AptError, run as apt_run
from panel import atomic_file, sync_directory
from sysutil import resolve

SCRIPT = str(Path(__file__).resolve())
UNITS = Path('/etc/systemd/system')
REFRESH = 3600  # An unchanged record is rewritten at most this often.
RENEW_RETRY = (3600, 86400)  # ACME failure backoff: 1 h doubling to 24 h.
CHECK_RETRY = (60, 3600)  # Invalid source pair: 1 min doubling to 1 h.
TIMES = ('lastCheck', 'lastSuccess', 'nextCheck')


def path_for(cid):
    return CERT_ROOT / identifier(cid)


def record_path(cid):
    return path_for(cid) / 'record.json'


def records():
    return [json.loads(read(p)) for p in sorted(CERT_ROOT.glob('*/record.json'))]


def record(cid):
    return json.loads(read(record_path(cid)))


def dns_check(spec):
    name = domain(spec['domain'])
    listen = ip(spec['listen'], wildcard=True)
    expected = {ip(v) for v in spec['expectedIps']}
    automatic = spec.get('autoDetectIps', False)
    if (not expected and not automatic) or len(expected) > 8:
        raise TtError()
    if not automatic and listen not in ('0.0.0.0', '::') and expected != {listen}:
        raise TtError('tt_dns_mismatch')
    found = resolve(name, 80)
    if found is None:
        raise TtError('tt_dns_failed')
    resolved = {ip(v) for v in found}
    if not automatic and resolved != expected:
        raise TtError('tt_dns_mismatch')
    local = json.loads(run(['/usr/sbin/ip', '-j', 'address', 'show']).stdout)
    assigned = {ip(a['local'], wildcard=True) for row in local for a in row.get('addr_info', [])}
    if automatic:
        # DNS supplies the domain's addresses, never the trusted server IP set.
        # The SSH peer supplied by the app covers a public NAT address.
        expected |= {v for v in assigned if not (ipaddress.ip_address(v).is_loopback or
            ipaddress.ip_address(v).is_link_local or ipaddress.ip_address(v).is_multicast or
            ipaddress.ip_address(v).is_unspecified)}
        if not resolved or not resolved.issubset(expected):
            raise TtError('tt_dns_mismatch')
    if listen not in ('0.0.0.0', '::') and listen not in assigned:
        raise TtError('tt_dns_mismatch')
    return dict(domain=name, addresses=sorted(resolved), expected=sorted(expected))


def _inspect_pair(cert, key, name):
    """Validate PEM, name, validity, chain and matching public/private keys."""
    cert, key = source_path(cert), source_path(key)
    if cert.stat().st_size > 262144 or key.stat().st_size > 65536:
        raise TtError('tt_certificate_invalid')
    verify = run(['/usr/bin/openssl', 'verify', '-purpose', 'sslserver', '-verify_hostname', domain(name),
                  '-untrusted', str(cert), str(cert)], check=False)
    if verify.returncode:
        raise TtError('tt_certificate_invalid')
    pub = run(['/usr/bin/openssl', 'x509', '-in', str(cert), '-pubkey', '-noout']).stdout
    keypub = run(['/usr/bin/openssl', 'pkey', '-in', str(key), '-passin', 'pass:', '-pubout']).stdout
    if pub != keypub:
        raise TtError('tt_certificate_invalid')
    decoded = ssl._ssl._test_decode_cert(str(cert))
    der = run(['/usr/bin/openssl', 'x509', '-in', str(cert), '-outform', 'DER']).stdout
    return dict(domain=name, expiresAt=ssl.cert_time_to_seconds(decoded['notAfter']),
        notBefore=ssl.cert_time_to_seconds(decoded['notBefore']),
        fingerprint=hashlib.sha256(der).hexdigest(),
        pairHash=digest([cert.read_text(), key.read_text()]))


def source_path(path):
    # Existing deployments and their issuer may belong to the SSH admin.
    # Only that owner or root may control each ancestor; writable groups fail.
    return safe_path(path, owner_uid=Path(path).stat().st_uid)


def inspect_pair(cert, key, name):
    try:
        return _inspect_pair(cert, key, name)
    except (TtError, OSError, ValueError, ssl.SSLError):
        raise TtError('tt_certificate_invalid')


def source_pair(spec):
    if spec['mode'] == 'acme':
        base = path_for(spec['id']) / 'acme' / 'live' / 'endpoint'
        return base / 'fullchain.pem', base / 'privkey.pem'
    if spec['mode'] == 'import':
        base = path_for(spec['id']) / 'imported'
        return base / 'fullchain.pem', base / 'privkey.pem'
    return Path(spec['certificate']), Path(spec['privateKey'])


def public(r):
    res = {**{k: r.get(k) for k in ('id', 'domain', 'mode', 'expiresAt', 'fingerprint',
        'lastCheck', 'lastSuccess', 'nextCheck', 'lastRenewal', 'error', 'sourceCertificate', 'sourceKey')}, 'configuration': r['spec']}
    return res


def candidates():
    result = []
    for pattern, key in [('/root/cert/*/fullchain.pem', 'privkey.pem'),
                         ('/etc/letsencrypt/live/*/fullchain.pem', 'privkey.pem'),
                         ('/root/.acme.sh/*/fullchain.cer', None)]:
        for cert in sorted(Path('/').glob(pattern.lstrip('/')))[:64]:
            keypath = cert.with_name(key or (re.sub('_ecc$', '', cert.parent.name) + '.key'))
            try:
                source_path(cert); source_path(keypath)
                info = ssl._ssl._test_decode_cert(str(cert))
                result.append(dict(certificate=str(cert), privateKey=str(keypath),
                    domains=[v for k, v in info.get('subjectAltName', []) if k == 'DNS'],
                    expiresAt=ssl.cert_time_to_seconds(info['notAfter'])))
            except (OSError, ValueError, ssl.SSLError, TtError):
                continue
    return result


def inventory():
    return dict(certificates=[public(r) for r in records()], candidates=candidates())


def decode(raw):
    p = json.loads(raw)
    if type(p) is dict and set(p) == {'id', 'remove'}:
        if p['remove'] is not True:
            raise TtError()
        identifier(p['id'])
        return p
    fields = {'id', 'domain', 'mode', 'listen', 'expectedIps', 'email', 'certificate', 'privateKey', 'certificatePem', 'privateKeyPem'}
    if type(p) is not dict or set(p) - {'autoDetectIps'} != fields or type(p.get('autoDetectIps', False)) is not bool or p['mode'] not in ('files', 'import', 'acme'):
        raise TtError()
    identifier(p['id']); domain(p['domain']); ip(p['listen'], wildcard=True)
    if type(p['expectedIps']) is not list or len(p['expectedIps']) > 8 or p['mode'] == 'acme' and not p['expectedIps'] and not p.get('autoDetectIps', False):
        raise TtError()
    for v in p['expectedIps']: ip(v)
    for k in fields - {'expectedIps'}:
        if type(p[k]) is not str or '\x00' in p[k]: raise TtError()
    if len(p['certificatePem']) > 196608 or len(p['privateKeyPem']) > 32768:
        raise TtError()
    if p['mode'] == 'acme' and p['email'] and not re.fullmatch(r'[^\s@]{1,64}@[^\s@]{1,190}\.[^\s@]{2,63}', p['email']):
        raise TtError()
    if any(p[k] for k in ('certificatePem', 'privateKeyPem')) and p['mode'] != 'import':
        raise TtError()
    return p


def package_plan():
    binary = Path('/usr/bin/certbot')
    if binary.exists():
        safe_path(binary)
        return dict(installed=True, version=run([str(binary), '--version']).stdout.decode().strip())
    # Planning stays read-only. An approved installation always refreshes APT
    # indexes before resolving and pinning the package candidate.
    return dict(installed=False, version=None)


def certbot_candidate():
    policy = run(['/usr/bin/apt-cache', 'policy', 'certbot']).stdout.decode()
    match = re.search(r'Candidate: ([^\s]+)', policy)
    if not match or match[1] == '(none)' or not re.fullmatch('[A-Za-z0-9.+:~_-]+', match[1]):
        raise TtError('tt_certbot_required')
    return match[1]


def install_certbot(package, job_id):
    """Refresh stale indexes if needed, then install an exact APT candidate."""
    if package['installed'] or Path('/usr/bin/certbot').exists():
        return
    try:
        apt_run(['-o', 'APT::Update::Error-Mode=any', 'update'],
                unit='antirkn-tt-certbot-' + identifier(job_id) + '-update')
        version = certbot_candidate()
        apt_run(['--assume-yes', '--no-install-recommends', 'install',
                 'certbot=' + version],
                unit='antirkn-tt-certbot-' + identifier(job_id))
    except AptError:
        raise TtError('tt_certbot_required')
    installed = package_plan()
    if installed.get('installed') is not True:
        raise TtError('tt_certbot_required')


def preview_pair(p):
    if p['mode'] == 'files':
        return inspect_pair(p['certificate'], p['privateKey'], p['domain'])
    if p['mode'] == 'import':
        # These files are private, short-lived validation inputs, never logs.
        with tempfile.TemporaryDirectory(prefix='tt-cert-', dir=STATE) as d:
            cert, key = Path(d) / 'cert.pem', Path(d) / 'key.pem'
            atomic_file(cert, p['certificatePem'].encode()); atomic_file(key, p['privateKeyPem'].encode())
            return inspect_pair(cert, key, p['domain'])
    return None


def users(store, cid):
    """Endpoints that use certificate ``cid``: bound services and managed
    resources whose settings name it."""
    found = [r['unit'] for r in links(cid)]
    if store is not None:
        for (data,) in store.db.execute('SELECT data FROM tt_resources'):
            try:
                spec = json.loads(data).get('spec') or {}
            except (ValueError, AttributeError):
                continue
            if spec.get('certificateId') == cid and not spec.get('deleted'):
                found.append(spec.get('id') or cid)
    return found


def removal_plan(p, store):
    if not record_path(p['id']).exists():
        raise TtError('tt_conflict')
    if users(store, p['id']):
        raise TtError('tt_certificate_in_use')
    r = record(p['id'])
    return dict(fingerprint=digest(dict(remove=p['id'], pairHash=r.get('pairHash'), mode=r.get('mode'))),
                remove=True, mode=r.get('mode'))


def removed_path(cid):
    """Outside CERT_ROOT (records() reads every subdirectory), on its mount."""
    return CERT_ROOT.parent / ('.antirkn-certificate-removed-' + identifier(cid))


def plan(req, store=None):
    p = decode(req['payload'])
    if p.get('remove'):
        return removal_plan(p, store)
    before = record(p['id']) if record_path(p['id']).exists() else None
    if before: before = {k: before[k] for k in ('id', 'domain', 'mode', 'spec', 'pairHash')}
    if before and (before['domain'] != p['domain'] or before['mode'] != p['mode']):
        raise TtError('tt_conflict')
    # DNS is required BEFORE ACME; imported certificates also verify hostname.
    dns = dns_check(p) if p['mode'] == 'acme' else None
    package = package_plan() if p['mode'] == 'acme' else None
    if p['mode'] == 'acme' and not available('0.0.0.0', 80):
        raise TtError('tt_acme_port_busy')
    info = preview_pair(p)
    return dict(fingerprint=digest(dict(payload=p, before=before, dns=dns, package=package, pair=info)),
        dns=dns, package=package, certificate=info, restart=True, mode=p['mode'])


def certificate_paths(cid):
    r = record(cid)
    base = path_for(cid) / 'current'
    return str(base / 'fullchain.pem'), str(base / 'privkey.pem'), r


def links(cid):
    # Only records established by a confirmed endpoint/edit job are restartable.
    result = []
    for p in (path_for(cid) / 'links').glob('*.json'):
        r = json.loads(read(p))
        if not re.fullmatch(r'[A-Za-z0-9_.@:-]+\.service', r['unit']):
            raise TtError('tt_conflict')
        result.append(r)
    return result


def bind(cid, rid, unit, host, port):
    mkdir(path_for(cid) / 'links')
    atomic_file(path_for(cid) / 'links' / (identifier(rid) + '.json'), canonical(dict(unit=unit, host=host, port=port)).encode())


def unbind(rid):
    for r in records():
        (path_for(r['id']) / 'links' / (identifier(rid) + '.json')).unlink(missing_ok=True)


def links_of(unit, link):
    """Link records a TT edit may change: the unit's and the edited host's."""
    result = []
    for certificate in records():
        for path in sorted((path_for(certificate['id']) / 'links').glob('*.json')):
            r = json.loads(read(path))
            if r['unit'] == unit or path.stem == link:
                result.append(dict(cid=certificate['id'], name=path.name, data=r))
    return result


def restore_links(unit, link, saved):
    for entry in saved:
        identifier(entry['cid'])
        if not re.fullmatch(r'[a-f0-9]{32}\.json', entry['name']):
            raise TtError('tt_conflict')
    for certificate in records():
        for path in (path_for(certificate['id']) / 'links').glob('*.json'):
            r = json.loads(read(path))
            if r['unit'] == unit or path.stem == link:
                path.unlink()
    for entry in saved:
        mkdir(path_for(entry['cid']) / 'links')
        atomic_file(path_for(entry['cid']) / 'links' / entry['name'], canonical(entry['data']).encode())


def move_listener(unit, host, port):
    # A native service may serve several certificates on the same listener.
    for certificate in records():
        for path in (path_for(certificate['id']) / 'links').glob('*.json'):
            r = json.loads(read(path))
            if r['unit'] == unit:
                atomic_file(path, canonical(dict(r, host=host, port=port)).encode())


def verify_service(unit, host, port, name, fingerprint):
    host = '127.0.0.1' if host == '0.0.0.0' else '::1' if host == '::' else host
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        try:
            if active(unit):
                context = ssl.create_default_context()
                context.set_alpn_protocols(['h2'])
                with socket.create_connection((host, port), timeout=2) as sock:
                    with context.wrap_socket(sock, server_hostname=name) as tls:
                        if hashlib.sha256(tls.getpeercert(binary_form=True)).hexdigest() == fingerprint:
                            return
        except (OSError, ssl.SSLError):
            pass
        time.sleep(.2)
    raise TtError('tt_restart_failed')


def set_current(base, target):
    temporary = base / ('.current-' + secrets.token_hex(8))
    temporary.symlink_to(target)
    os.replace(temporary, base / 'current')
    fd = os.open(str(base), os.O_DIRECTORY)
    try: os.fsync(fd)
    finally: os.close(fd)


def source_signature(cert, key):
    """Identity of the source pair as the issuer left it (links followed)."""
    try:
        return [[st.st_dev, st.st_ino, st.st_mtime_ns, st.st_size] for st in (os.stat(str(cert)), os.stat(str(key)))]
    except OSError:
        return None


def public_spec(spec):
    return {k: v for k, v in spec.items() if k not in ('certificatePem', 'privateKeyPem')}


PAIR_FILES = ('fullchain.pem', 'privkey.pem')


def publish_generation(base, name, contents):
    """The pair directory ``base/name``, appearing only with both files;
    ``contents()`` gives (chain, key) and is read only when it is written.

    Both files are written into a staging directory that is renamed into
    place, so a crash leaves either no generation or a complete one. A
    generation left incomplete by an earlier runner, never activated since the
    pointer switches only after its files are checked, is rebuilt."""
    generation = base / name
    current = base / 'current'
    if generation.is_dir() and not generation.is_symlink():
        if all((generation / f).is_file() and not (generation / f).is_symlink() for f in PAIR_FILES):
            return generation
        if current.is_symlink() and os.readlink(current) == name:
            raise TtError('tt_conflict')
        shutil.rmtree(str(generation))
    elif generation.exists() or generation.is_symlink():
        raise TtError('tt_conflict')
    staging = base / ('.' + name + '.staging')
    if staging.is_symlink() or staging.is_file():
        staging.unlink()
    elif staging.exists():
        shutil.rmtree(str(staging))
    chain, key = contents()
    mkdir(staging)
    atomic_file(staging / 'fullchain.pem', chain)
    atomic_file(staging / 'privkey.pem', key)
    os.rename(str(staging), str(generation))
    sync_directory(base)
    return generation


def unchanged(spec, old, signature, now):
    """The active pair is the one already validated: same source files, same
    pointer, no pending activation, still within its validity period."""
    if not old or signature is None or old.get('sourceStat') != signature or old.get('failures'):
        return False
    if old.get('spec') != public_spec(spec) or old.get('mode') != spec['mode']:
        return False
    base = path_for(spec['id'])
    current = base / 'current'
    if (base / 'activation.json').exists() or not current.is_symlink():
        return False
    return (os.readlink(current) == 'pair-' + str(old.get('pairHash')) and
            old.get('notBefore', now + 1) <= now < old.get('expiresAt', 0))


def activate(spec, old=None, cached=False):
    """Validate and switch to the source pair, restarting linked services
    after an actual change. ``cached`` (the minute timer) skips the openssl
    checks and the record write while nothing changed."""
    cert, key = source_pair(spec)
    now = time.time()
    signature = source_signature(cert, key)
    if cached and unchanged(spec, old, signature, now):
        if now - old.get('lastCheck', 0) < REFRESH:
            return old
        saved = dict(old, lastCheck=now, lastSuccess=now, nextCheck=now + 60)
        atomic_file(record_path(spec['id']), canonical(saved).encode())
        return saved
    info = inspect_pair(cert, key, spec['domain'])
    base = path_for(spec['id'])
    mkdir(base)
    generation = publish_generation(base, 'pair-' + info['pairHash'],
                                    lambda: (source_path(cert).read_bytes(), source_path(key).read_bytes()))
    copied = inspect_pair(generation / 'fullchain.pem', generation / 'privkey.pem', spec['domain'])
    if copied != info:
        raise TtError('tt_conflict')  # Issuer changed a file during the read.
    current = base / 'current'
    previous = os.readlink(current) if current.is_symlink() else None
    if current.exists() and not current.is_symlink():
        raise TtError('tt_conflict')
    pending = base / 'activation.json'
    recovery = json.loads(read(pending)) if pending.exists() else None
    if recovery and recovery['after'] != generation.name:
        raise TtError('tt_conflict')
    changed = previous != generation.name or recovery is not None
    if changed:
        if recovery is None:
            restarting = [r for r in links(spec['id']) if active(r['unit'])]
            recovery = dict(before=previous, after=generation.name, services=restarting)
            atomic_file(pending, canonical(recovery).encode())
        restarting = recovery['services']
        set_current(base, generation.name)
        try:
            for r in restarting:
                run(['/usr/bin/systemctl', 'restart', r['unit']], timeout=60)
                verify_service(r['unit'], r['host'], r['port'], spec['domain'], info['fingerprint'])
        except Exception:
            if recovery['before']:
                set_current(base, recovery['before'])
                for r in restarting:
                    run(['/usr/bin/systemctl', 'restart', r['unit']], timeout=60, check=False)
            raise
    saved = dict(old or {}, **info, id=spec['id'], mode=spec['mode'], spec=public_spec(spec),
        sourceCertificate=str(cert), sourceKey=str(key), sourceStat=signature, lastCheck=now, lastSuccess=now,
        nextCheck=now+60)
    saved.pop('failures', None)
    # A failing ACME renewal stays visible while the current pair is valid.
    saved['error'] = saved.get('renewError')
    stale = {k: v for k, v in (old or {}).items() if k not in TIMES}
    if changed or {k: v for k, v in saved.items() if k not in TIMES} != stale or now - (old or {}).get('lastCheck', 0) >= REFRESH:
        atomic_file(record_path(spec['id']), canonical(saved).encode())
    else:
        saved = old
    pending.unlink(missing_ok=True)
    if changed:
        prune_generations(base, {generation.name, recovery['before']})
    return saved


def timer_sources():
    return {
        'antirkn-tt-certificates.service': ('[Unit]\nDescription=AntiRKN TrustTunnel certificate renewal and restart\nAfter=network-online.target\n'
            '[Service]\nType=oneshot\nUMask=0077\nExecStart=/usr/bin/python3 -I ' + SCRIPT + ' watch\nTimeoutStartSec=900\n').encode(),
        'antirkn-tt-certificates.timer': b'[Unit]\nDescription=Check TrustTunnel certificates\n[Timer]\nOnBootSec=1min\nOnUnitInactiveSec=1min\n[Install]\nWantedBy=timers.target\n',
    }


RUNNER_DIRECTORY = re.compile(rb'/usr/local/lib/antirkn-runner/v[0-9]{1,6}(?=/tt_certificates\.py )')


def managed_unit(current, source):
    """Whether an existing unit is ours: the current text, or the same
    template written by any earlier runner version from its own directory."""
    here = str(Path(SCRIPT).parent).encode()
    return current == source or RUNNER_DIRECTORY.sub(lambda _: here, current) == source


def install_timer():
    for name, source in timer_sources().items():
        p = UNITS / name
        if p.exists() and not managed_unit(read(p), source):
            raise TtError('tt_conflict')
        atomic_file(p, source, 0o644)
    run(['/usr/bin/systemctl', 'daemon-reload'])
    run(['/usr/bin/systemctl', 'enable', '--now', 'antirkn-tt-certificates.timer'])


LOG_BACKUPS = 10  # Certbot's default of 1000 rotated logs grew with every 12-hour renewal.


def prune_logs(directory):
    """Rotated certbot logs above LOG_BACKUPS, left by its earlier default:
    a lower limit only stops new ones."""
    if directory.is_symlink() or not directory.is_dir():
        return
    for path in directory.iterdir():
        match = re.fullmatch(r'letsencrypt\.log\.([0-9]{1,6})', path.name)
        if match and int(match.group(1)) > LOG_BACKUPS and path.is_file() and not path.is_symlink():
            path.unlink(missing_ok=True)


def prune_generations(base, keep):
    """Pair generations and staging leftovers other than ``keep`` (the
    active pair and the one it replaced): each renewal added one for good."""
    for path in base.iterdir():
        if path.name in keep:
            continue
        if re.fullmatch(r'\.current-[0-9a-f]{16}', path.name) and path.is_symlink():
            path.unlink(missing_ok=True)  # A pointer switch interrupted before its rename.
        elif re.fullmatch(r'\.?pair-[0-9a-f]{64}(\.staging)?', path.name) and path.is_dir() and not path.is_symlink():
            shutil.rmtree(str(path), ignore_errors=True)


def issue(p, renew=False):
    dns_check(p)
    if not available('0.0.0.0', 80):
        raise TtError('tt_acme_port_busy')
    base = path_for(p['id'])
    args = ['/usr/bin/certbot', 'renew' if renew else 'certonly', '--non-interactive',
        '--config-dir', str(base / 'acme'), '--work-dir', str(base / 'work'),
        '--logs-dir', str(base / 'logs'), '--max-log-backups', str(LOG_BACKUPS), '--cert-name', 'endpoint']
    if not renew:
        args += ['--standalone', '--preferred-challenges', 'http', '--agree-tos',
            '-d', p['domain'], '--keep-until-expiring']
        args += ['--email', p['email']] if p['email'] else ['--register-unsafely-without-email']
    result = run(args, timeout=600, check=False)
    prune_logs(base / 'logs')
    try:
        # Certbot's own text left by runner v83 and earlier: it is upstream
        # output and never leaves the server (certbot keeps its own logs).
        (base / 'last_error.log').unlink()
    except OSError:
        pass
    if result.returncode:
        # Only the classified code is kept and reported.
        err_lower = (result.stderr or result.stdout or b'').decode('utf-8', errors='replace').lower()
        if 'problem binding to port' in err_lower or 'could not bind to ipv4 or ipv6' in err_lower:
            code = 'tt_acme_port_busy'
        elif 'rate' in err_lower and 'limit' in err_lower:
            code = 'tt_acme_rate_limited'
        elif 'nxdomain' in err_lower or 'dns problem' in err_lower:
            code = 'tt_acme_dns_failed'
        elif 'connection refused' in err_lower or 'timeout during connect' in err_lower:
            code = 'tt_acme_unreachable'
        else:
            code = 'tt_acme_failed'
        raise TtError(code)


class CertificateJob:
    def __init__(self, store, req):
        self.store, self.req, self.p = store, req, decode(req['payload'])
        self.intent = store.directory / ('tt-certificate-' + req['id'] + '.json')

    def remove(self, checkpoint):
        """0: plan and use check, 1: move the certificate out of the records,
        2: delete it (keys, ACME account, logs), 3: stop renewal when no
        certificate is left. Every step is repeatable after a crash."""
        cid, moved = self.p['id'], removed_path(self.p['id'])
        if checkpoint == 0:
            if removal_plan(self.p, self.store)['fingerprint'] != self.req['fingerprint']:
                raise TtError('tt_conflict')
            return 'tt_preparing'
        if checkpoint == 1:
            if users(self.store, cid):
                raise TtError('tt_certificate_in_use')
            if path_for(cid).exists() or path_for(cid).is_symlink():
                if path_for(cid).is_symlink() or moved.exists() or moved.is_symlink():
                    raise TtError('tt_conflict')
                os.rename(str(path_for(cid)), str(moved))
                sync_directory(CERT_ROOT.parent)
            return 'tt_applying'
        if checkpoint == 2:
            if moved.is_symlink():
                raise TtError('tt_conflict')
            if moved.exists():
                shutil.rmtree(str(moved))
            return 'tt_applying'
        if not records() and (UNITS / 'antirkn-tt-certificates.timer').exists():
            run(['/usr/bin/systemctl', 'disable', '--now', 'antirkn-tt-certificates.timer'], check=False)
        return 'tt_checking'

    def step(self, checkpoint):
        with lock():
            p = self.p
            if p.get('remove'):
                code = self.remove(checkpoint)
                with self.store.db:
                    self.store.db.execute('UPDATE jobs SET checkpoint=? WHERE id=?', (checkpoint+1, self.req['id']))
                    self.store.event(self.req['id'], code, checkpoint+1, self.req['count'])
                return
            if checkpoint == 0:
                preview = plan(self.req, self.store)
                if preview['fingerprint'] != self.req['fingerprint']:
                    raise TtError('tt_conflict')
                if not self.intent.exists():
                    atomic_file(self.intent, canonical(dict(payloadHash=digest(p), package=preview['package'])).encode())
                code = 'tt_preparing'
            else:
                intent = json.loads(read(self.intent))
                if intent['payloadHash'] != digest(p): raise TtError('tt_conflict')
                base = path_for(p['id']); mkdir(base)
                if checkpoint == 1:
                    if p['mode'] == 'acme':
                        dns_check(p)
                        package = intent['package']
                        install_certbot(package, self.req['id'])
                        issue(p)
                    elif p['mode'] == 'import':
                        mkdir(base / 'imported')
                        atomic_file(base / 'imported/fullchain.pem', p['certificatePem'].encode())
                        atomic_file(base / 'imported/privkey.pem', p['privateKeyPem'].encode())
                    code = 'tt_certificate_ready'
                elif checkpoint == 2:
                    old = record(p['id']) if record_path(p['id']).exists() else None
                    if old and p['mode'] == 'acme':
                        # Checkpoint 1 has just issued: earlier renewal failures are over.
                        old = {k: v for k, v in old.items() if k not in ('renewFailures', 'renewRetryAt', 'renewError')}
                        old['lastRenewal'] = time.time()
                    activate(p, old)
                    install_timer()
                    code = 'tt_restarting'
                else:
                    cert, key, saved = certificate_paths(p['id'])
                    if inspect_pair(cert, key, p['domain'])['fingerprint'] != saved['fingerprint']:
                        raise TtError('tt_certificate_invalid')
                    code = 'tt_checking'
            with self.store.db:
                self.store.db.execute('UPDATE jobs SET checkpoint=? WHERE id=?', (checkpoint+1, self.req['id']))
                self.store.event(self.req['id'], code, checkpoint+1, self.req['count'])


def watch():
    with lock():
        # Let admitted endpoint jobs finish their preconditions and bindings.
        import sqlite3
        if (STATE / 'jobs.sqlite').exists():
            db = sqlite3.connect('file:' + str(STATE / 'jobs.sqlite') + '?mode=ro', uri=True)
            try:
                if db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone():
                    return
            finally:
                db.close()
        for r in records():
            check(r)


def backoff(failures, limits):
    return min(limits[0] * 2 ** min(failures - 1, 16), limits[1])


def check(r, now=None):
    """One timer pass for one certificate. Failures back off and are written
    once per attempt; an unchanged valid pair costs a few stat() calls."""
    now = time.time() if now is None else now
    try:
        if r['mode'] == 'acme' and now - r.get('lastRenewal', 0) >= 43200 and now >= r.get('renewRetryAt', 0):
            try:
                issue(r['spec'], renew=True)
            except Exception as e:
                # Let's Encrypt limits failed validations: never retry each minute.
                failures = r.get('renewFailures', 0) + 1
                r.update(renewFailures=failures, renewRetryAt=now + backoff(failures, RENEW_RETRY),
                         renewError=e.code if isinstance(e, TtError) else 'tt_acme_failed', lastCheck=now)
                r['error'] = r['renewError']
                atomic_file(record_path(r['id']), canonical(r).encode())
            else:
                # Persisted at once: an unchanged pair (certbot renews only
                # near expiry) skips the record write below.
                if r.get('error') is not None and r.get('error') == r.pop('renewError', None):
                    r['error'] = None
                for k in ('renewFailures', 'renewRetryAt', 'renewError'):
                    r.pop(k, None)
                r['lastRenewal'] = now
                atomic_file(record_path(r['id']), canonical(r).encode())
        if r.get('failures') and now < r.get('nextCheck', 0) and r.get('sourceStat') == source_signature(*source_pair(r['spec'])):
            return
        activate(r['spec'], r, cached=True)
    except Exception as e:
        failures = r.get('failures', 0) + 1
        try:
            signature = source_signature(*source_pair(r['spec']))
        except Exception:
            signature = None
        r.update(lastCheck=now, nextCheck=now + backoff(failures, CHECK_RETRY), failures=failures,
                 sourceStat=signature, error=e.code if isinstance(e, TtError) else 'tt_certificate_invalid')
        atomic_file(record_path(r['id']), canonical(r).encode())


if __name__ == '__main__':
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    if sys.argv[1:] != ['watch']:
        raise SystemExit(2)
    try:
        watch()
    except TtError:
        raise SystemExit(1)
