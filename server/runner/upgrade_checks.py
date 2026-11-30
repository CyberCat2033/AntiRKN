"""Device connection checks around a 3x-ui, TrustTunnel or AmneziaWG upgrade.

3x-ui upgrades run as component_upgrade_apply; TrustTunnel and AmneziaWG
installed by AntiRKN update through the component installer
(component_install), whose payload carries the same deviceCheck.

As for the Xray core (xray_transaction): before submitting the upgrade the
device checks every enabled resource of the component through a diagnostic
lease (connectivity_probe) and sends the results with the job. The job keeps
the leases alive across the switch, and its confirmation window
(component_upgrade, "deadman") then waits for the same checks from the same
device network. Only a commit with results at least as good as before keeps
the new version; anything else, or no answer in time, rolls it back through
the job's own backup.

Without enabled resources there is nothing a device could check and the
upgrade keeps the plain confirmation window.
"""
from __future__ import annotations

import hashlib
import http.client
import json
import re
import sys
import time
from urllib.error import HTTPError

from component_upgrade import (DEADMAN_SECONDS, ComponentUpgradeError, _deadman_path, _read_window,
                               _start_deadman_timer, confirm_upgrade, upgrade_lock, window_open)
import connectivity_probe as probes

# Component of an upgrade -> protocol of the leases that cover it.
CHECKED = {'panel': 'vless', 'trusttunnel': 'tt', 'amneziawg': 'awg'}
# Job kinds whose payload may carry a deviceCheck.
KINDS = ('component_upgrade_apply', 'component_install')
FIELDS = {'leases', 'baseline', 'network', 'keyHash'}
MAX_LEASES = 32
# A lease must outlive the whole upgrade: at submission, before the switch
# (verification, the shortest window and a margin) and when the window opens.
MIN_LEASE = 600
SWITCH_RESERVE = 360
MIN_WINDOW = 90
MARGIN = 60
HEX = re.compile('[0-9a-f]{64}')
# Right after the switch 3x-ui opens its listener only once its database
# migrations ran (3.11 has dozens on the first start) and may restart once:
# the API check waits for it instead of judging the first refused connection.
PANEL_WAIT = 90
COMMIT_WAIT = 15
PANEL_RETRY = 2
# 3x-ui blocks a login for 15 minutes after 5 failures in 5 minutes.
LOGIN_ATTEMPTS = 2


def subject(request):
    """{'component', 'deviceCheck'?} of a request of KINDS: the payload of an
    upgrade, or the component and the deviceCheck of an install."""
    raw = request.get('payload')
    if request.get('kind') != 'component_install':
        return json.loads(raw) if isinstance(raw, str) else raw or {}
    from components import ComponentError, split_payload
    try:
        _, check = split_payload(raw)
    except ComponentError:
        raise ComponentUpgradeError('upgrade_checks_coverage') from None
    value = dict(component=request.get('component'))
    if check is not None:
        value['deviceCheck'] = check
    return value


def device_check(payload):
    """The validated deviceCheck of a job payload, or None."""
    value = payload.get('deviceCheck') if isinstance(payload, dict) else None
    if value is None:
        return None
    component = payload.get('component')
    expected = FIELDS | ({'panelId'} if component == 'panel' else set())
    if component not in CHECKED or not isinstance(value, dict) or set(value) != expected:
        raise ComponentUpgradeError('upgrade_checks_coverage')
    leases, baseline = value['leases'], value['baseline']
    if (not isinstance(leases, list) or len(leases) > MAX_LEASES or len(set(leases)) != len(leases) or
            not all(isinstance(k, str) and re.fullmatch('[a-f0-9]{32}', k) for k in leases)):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    if not all(isinstance(value[k], str) and HEX.fullmatch(value[k]) for k in ('network', 'keyHash')):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    if component == 'panel' and not (isinstance(value['panelId'], str) and re.fullmatch('[a-f0-9]{32}', value['panelId'])):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    results(baseline, leases)
    return value


def checked(payload):
    """Whether the window of this job waits for the device's checks."""
    value = device_check(payload)
    return bool(value and value['leases'])


def results(checks, leases):
    """{lease: (tcp, udp)} for exactly these leases; each worked somehow."""
    if not isinstance(checks, list) or len(checks) != len(leases):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    found = {}
    for row in checks:
        if (not isinstance(row, dict) or set(row) != {'lease', 'tcp', 'udp'} or
                not isinstance(row['tcp'], bool) or not isinstance(row['udp'], bool) or not (row['tcp'] or row['udp'])):
            raise ComponentUpgradeError('upgrade_checks_coverage')
        found[row['lease']] = (row['tcp'], row['udp'])
    if set(found) != set(leases):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    return found


def panel_failed(reason):
    """Only a stable reason goes to stderr (never upstream text)."""
    sys.stderr.write('[runner] upgrade_checks panel_api: %s\n' % reason)
    return ComponentUpgradeError('upgrade_checks_panel_api')


def retryable(error, logins):
    """(reason, whether another attempt may succeed) for one failed call."""
    if isinstance(error, HTTPError):
        return 'http_%d' % error.code, error.code >= 500
    if isinstance(error, ValueError) and str(error) == 'panel_login_limited':
        return 'login_limited', False
    if isinstance(error, ValueError) and str(error) == 'panel_auth_failed':
        return 'auth', logins < LOGIN_ATTEMPTS
    if isinstance(error, (OSError, http.client.HTTPException)):
        return 'unreachable', True
    if isinstance(error, ValueError):
        return 'response', True  # Not JSON or success:false while starting.
    return type(error).__name__, False


def panel_rows(store, panel_id, wait=0):
    """The inbounds a fresh login lists, without AntiRKN's temporary target
    probes (discovery hides them from the app too). Connection failures are
    retried for `wait` seconds; wrong access, a refused login or a list of
    another shape fail at once."""
    import panel_update
    import vless
    try:
        access = vless.access_for_panel(store, panel_id)
    except Exception:
        raise panel_failed('access') from None
    deadline = time.monotonic() + wait
    logins = 0
    while True:
        try:
            logins += 1
            rows = panel_update.client(access).call('/panel/api/inbounds/list')
            break
        except Exception as error:
            reason, again = retryable(error, logins)
        if not again or time.monotonic() + PANEL_RETRY > deadline:
            raise panel_failed(reason)
        time.sleep(PANEL_RETRY)
    if not isinstance(rows, list) or not all(isinstance(r, dict) and type(r.get('id')) is int for r in rows):
        raise panel_failed('shape')
    return [r for r in rows if not str(r.get('remark') or '').startswith(probes.TARGET_MARK)]


def inbound_summary(rows):
    """What the API check compares before and after: each inbound by id."""
    return [dict(id=r['id'], protocol=r.get('protocol'), port=r.get('port'), enable=bool(r.get('enable')))
            for r in sorted(rows, key=lambda r: r['id'])]


def panel_known(store):
    from panel_discovery import external_access
    return bool(external_access()) or store.db.execute(
        "SELECT 1 FROM jobs WHERE status='succeeded' AND request LIKE '%\"kind\":\"panel_install\"%'").fetchone() is not None


def wanted(store, component, value):
    """What the leases must cover: the enabled inbounds of the panel (all of
    them VLESS, as for Xray), or every enabled TrustTunnel/AmneziaWG resource
    the runner keeps. Not only the confirmed ones: a live lease changes the
    configuration that confirmation compares, and a broken resource fails the
    device's check before anything is replaced."""
    if component == 'panel':
        rows = panel_rows(store, value['panelId'])
        enabled = [r for r in rows if r.get('enable')]
        if any(r.get('protocol') != 'vless' for r in enabled):
            raise ComponentUpgradeError('upgrade_checks_coverage')
        return {r['id'] for r in enabled}
    if component == 'trusttunnel':
        from tt import owned
    else:
        from awg import owned
    return {rid for rid, saved in owned(store).items()
            if saved['spec'].get('enabled') and not saved['spec'].get('deleted')}


def panel_id(store):
    """The 3x-ui the app works with on this server: connected or installed."""
    from panel_discovery import external_access
    access = external_access()
    if access:
        return access['id']
    row = store.db.execute("SELECT id FROM jobs WHERE status='succeeded' AND request LIKE '%\"kind\":\"panel_install\"%' "
                           "ORDER BY created DESC LIMIT 1").fetchone()
    return row[0] if row else None


def targets(store, component):
    """What the device must check before an upgrade of `component` (the same
    set admit() requires), for component_upgrade_check; None when the
    component has no device checks."""
    if component not in CHECKED:
        return None
    try:
        if component != 'panel':
            return dict(resources=sorted(wanted(store, component, None)))
        panel = panel_id(store)
        if panel is None:
            return dict(inbounds=[])
        rows = panel_rows(store, panel)
        return dict(panelId=panel, inbounds=[dict(id=r['id'], enabled=bool(r.get('enable')), protocol=r.get('protocol'),
                                                  name=r.get('remark', ''), port=r.get('port')) for r in rows])
    except ComponentUpgradeError as error:
        return dict(error=error.code)
    except Exception:
        return dict(error='upgrade_checks_coverage')


def required(store, component, kind='component_upgrade_apply'):
    """Whether this upgrade may not run without device checks. An install of
    a component that is not there yet has nothing the device could check."""
    if component not in CHECKED:
        return False
    if component == 'panel':
        return panel_known(store)
    if kind == 'component_install':
        from components import installed
        try:
            if installed(component) is None:
                return False
        except Exception:
            return False  # Not ours to update: its plan is a conflict.
    return bool(wanted(store, component, None))


def leases(store, keys, exact=True):
    """The active leases; with exact also unchanged since the device's checks."""
    rows = []
    for key in keys:
        try:
            info = probes.load(store, key)
            if (not info or info['status'] != 'active' or info['expires'] <= time.time() or
                    exact and probes.fingerprint(store, info) != info['afterHash']):
                raise ComponentUpgradeError('upgrade_checks_changed')
        except ComponentUpgradeError:
            raise
        except Exception:
            # An unreadable lease or resource is a changed one; job steps
            # only settle ComponentUpgradeError cleanly.
            raise ComponentUpgradeError('upgrade_checks_changed') from None
        rows.append(info)
    return rows


def covered(component, value, rows):
    protocol = CHECKED[component]
    if any(r['protocol'] != protocol for r in rows):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    if protocol == 'vless':
        if any(r['saved'].get('panelId') != value['panelId'] for r in rows):
            raise ComponentUpgradeError('upgrade_checks_coverage')
        found = [r['rowId'] for r in rows]
    else:
        found = [r['saved']['spec']['id'] for r in rows]
    if len(set(found)) != len(found):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    return set(found)


def remaining(rows):
    return min(r['expires'] for r in rows) - time.time() if rows else None


def verify(store, payload, reserve):
    """The leases still cover every resource and live at least `reserve`."""
    component, value = payload['component'], device_check(payload)
    rows = leases(store, value['leases'])
    if covered(component, value, rows) != wanted(store, component, value):
        raise ComponentUpgradeError('upgrade_checks_coverage')
    if rows and remaining(rows) < reserve:
        raise ComponentUpgradeError('upgrade_checks_timeout')
    return rows


def admit(store, req):
    """At submission of a request of KINDS (under the operation lock)."""
    payload = subject(req)
    component = payload.get('component')
    if component not in CHECKED:
        if 'deviceCheck' in payload:
            raise ComponentUpgradeError('upgrade_checks_coverage')
        return
    value = device_check(payload)
    if value is None:
        if required(store, component, req.get('kind')):
            raise ComponentUpgradeError('upgrade_checks_required')
        return
    if any(held(store, key) for key in value['leases']):
        raise ComponentUpgradeError('upgrade_checks_changed')
    verify(store, payload, MIN_LEASE)


def claims(store, request):
    """A submission that brings exactly the live leases as its device checks
    may run while they are live; any other one waits (probe_busy)."""
    try:
        if request.get('action') != 'submit' or request.get('kind') not in KINDS:
            return False
        value = subject(request).get('deviceCheck') or {}
        live = set()
        for path in probes.directory(store).glob('*.json'):
            info = probes.load(store, path.stem) or {}
            # The same leases as probes.active(): open and not yet expired.
            if info.get('status') != 'closed' and info.get('expires', 0) >= time.time():
                live.add(path.stem)
        return bool(live) and set(value.get('leases') or []) == live
    except Exception:
        return False


def held(store, key):
    """Whether an unsettled checked upgrade still needs this lease."""
    for job_id, request, status in store.db.execute(
            "SELECT id, request, status FROM jobs WHERE status IN ('planned','running','succeeded') "
            "AND (request LIKE '%component_upgrade_apply%' OR request LIKE '%component_install%')"):
        try:
            request = json.loads(request)
            if request.get('kind') not in KINDS or \
                    key not in ((subject(request).get('deviceCheck') or {}).get('leases') or []):
                continue
        except (ValueError, KeyError, TypeError, ComponentUpgradeError):
            continue
        if status != 'succeeded' or window_open(store.directory, job_id):
            return True
    return False


def panel_inbounds(directory, job_id):
    return directory / ('upgrade-' + job_id) / 'checks.json'


def before_upgrade(store, request, payload):
    """Step 0 of a checked job: the leases and coverage are as submitted; the
    panel's inbounds are recorded once for the API check afterwards."""
    verify(store, payload, SWITCH_RESERVE)
    if payload['component'] == 'panel':
        path = panel_inbounds(store.directory, request['id'])
        if not path.exists():
            from panel import atomic_file
            rows = inbound_summary(panel_rows(store, payload['deviceCheck']['panelId']))
            atomic_file(path, json.dumps(rows).encode())


def before_switch(store, payload):
    """Nothing is changed yet: no switch the leases could not outlive."""
    rows = leases(store, payload['deviceCheck']['leases'])
    if remaining(rows) < SWITCH_RESERVE:
        raise ComponentUpgradeError('upgrade_checks_timeout')


def recorded_inbounds(path):
    """The step-0 record: inbound summaries, or bare ids (runner v76-v79)."""
    try:
        value = json.loads(path.read_text())
    except (OSError, ValueError):
        raise panel_failed('record') from None
    if isinstance(value, list) and all(type(v) is int for v in value):
        return {v: None for v in value}
    if (isinstance(value, list) and all(isinstance(v, dict) and set(v) == {'id', 'protocol', 'port', 'enable'}
                                        and type(v['id']) is int for v in value)):
        return {v['id']: v for v in value}
    raise panel_failed('record')


def panel_api(store, request, payload, wait=0):
    """A fresh login to the new 3x-ui still lists every inbound it had before,
    with the same protocol, port and state. Others may appear (the device's
    checks cover what it serves); none may be lost or changed."""
    if payload['component'] != 'panel':
        return
    expected = recorded_inbounds(panel_inbounds(store.directory, request['id']))
    current = {r['id']: r for r in inbound_summary(panel_rows(store, payload['deviceCheck']['panelId'], wait))}
    if any(key not in current for key in expected):
        raise panel_failed('inbound_missing')
    if any(row is not None and current[key] != row for key, row in expected.items()):
        raise panel_failed('inbound_changed')


def readiness_budget(store, payload):
    """Seconds step 5 may wait for traffic through the new version: what the
    leases leave after the device's minimal window and the margin (None
    without leases)."""
    left = remaining(leases(store, payload['deviceCheck']['leases'], exact=False))
    if left is None:
        return None
    if left - MARGIN - MIN_WINDOW <= 0:
        raise ComponentUpgradeError('upgrade_checks_timeout')
    return left - MARGIN - MIN_WINDOW


def window(store, request, payload):
    """Step 5 of a checked job: how long the window waits for the device. The
    shapes of the leases may differ after the upgrade (a newer 3x-ui lists
    more fields); the device's checks prove them. The API check may wait for
    the restarted panel only as long as the leases still leave a window."""
    rows = leases(store, payload['deviceCheck']['leases'], exact=False)
    panel_api(store, request, payload, max(0, min(PANEL_WAIT, remaining(rows) - MARGIN - MIN_WINDOW)))
    rows = leases(store, payload['deviceCheck']['leases'], exact=False)
    seconds = min(DEADMAN_SECONDS, remaining(rows) - MARGIN)
    if seconds < MIN_WINDOW:
        raise ComponentUpgradeError('upgrade_checks_timeout')
    return seconds


def job(store, job_id):
    row = store.db.execute('SELECT request FROM jobs WHERE id=?', (job_id,)).fetchone()
    if row is None:
        raise ComponentUpgradeError('upgrade_conflict')
    request = json.loads(row[0])
    if request.get('kind') not in KINDS:
        raise ComponentUpgradeError('upgrade_conflict')
    payload = subject(request)
    if not checked(payload):
        raise ComponentUpgradeError('upgrade_conflict')
    return request, payload


def key_matches(value, body):
    key = body.get('key') if isinstance(body, dict) else None
    return isinstance(key, str) and 32 <= len(key) <= 128 and hashlib.sha256(key.encode()).hexdigest() == value['keyHash']


def commit(store, req):
    """The device's checks after the upgrade: keep it, or roll back now."""
    request, payload = job(store, req['id'])
    value = payload['deviceCheck']
    body = json.loads(req['payload'])
    if not key_matches(value, body):
        raise ComponentUpgradeError('upgrade_conflict')

    def compare(info):
        if time.time() >= info.get('deadline', 0):
            raise ComponentUpgradeError('upgrade_checks_timeout')
        try:
            if body.get('network') != value['network']:
                raise ComponentUpgradeError('upgrade_checks_changed')
            before, after = results(value['baseline'], value['leases']), results(body.get('checks'), value['leases'])
            if any(after[k][0] < before[k][0] or after[k][1] < before[k][1] for k in before):
                raise ComponentUpgradeError('upgrade_checks_failed')
            leases(store, value['leases'], exact=False)
            panel_api(store, request, payload, COMMIT_WAIT)
        except ComponentUpgradeError:
            expire(store, info, req['id'])
            raise

    return confirm_upgrade(store, req['id'], verify=compare)


def expire(store, info, job_id):
    """Roll the window back now: its own timer, as at the end of the window;
    after a reboot recover_deadmen finds the window due. Under upgrade_lock."""
    from panel import atomic_file
    info['deadline'] = min(info.get('deadline', 0), time.time())
    atomic_file(_deadman_path(store.directory, job_id), json.dumps(info).encode())
    _start_deadman_timer(job_id, 1)


def after_rollback(store, payload, wait=PANEL_WAIT):
    """After a rollback restored the 3x-ui database of step 2: the diagnostic
    clients of leases that ended meanwhile came back with it, and no lease
    removes them any more. A live lease removes its own (probe_end or its
    expiry). Returns the number removed; raises when one stays."""
    import vless
    from urllib.parse import quote
    value = device_check(payload) if payload.get('component') == 'panel' else None
    if not value or not value['leases']:
        return 0
    ended = set()
    for key in value['leases']:
        try:
            info = probes.load(store, key)
        except probes.ProbeError:
            continue  # Unreadable: its watchdog still owns it.
        if info is None or info.get('status') == 'closed':
            ended.add(vless.PROBE_EMAIL + key)
    if not ended:
        return 0
    rows = panel_rows(store, value['panelId'], wait)
    api = vless.panel_for(store, value['panelId'])
    removed = 0
    for row in rows:
        for client in row_clients(row, ended):
            probes.client_api(api, '/panel/api/clients/del/' + quote(client['email'], safe=''), {},
                              '/panel/api/inbounds/%d/delClient/%s' % (row['id'], client.get('id', '')), {})
            removed += 1
    if removed and any(row_clients(row, ended) for row in panel_rows(store, value['panelId'], wait)):
        raise panel_failed('probe_client')
    return removed


def row_clients(row, emails):
    """The clients of a panel row with one of these emails."""
    import vless
    settings = vless.normal(row).get('settings')
    clients = settings.get('clients') if isinstance(settings, dict) else None
    return [c for c in clients or [] if isinstance(c, dict) and c.get('email') in emails]


def abort(store, req):
    """The device gave up (a check failed or was cancelled): roll back now."""
    request, payload = job(store, req['id'])
    if not key_matches(payload['deviceCheck'], json.loads(req['payload'])):
        raise ComponentUpgradeError('upgrade_conflict')
    path = _deadman_path(store.directory, req['id'])
    with upgrade_lock(store.directory):
        # Before its window the job is cancelled like any other job.
        if not path.exists():
            raise ComponentUpgradeError('upgrade_conflict')
        info = _read_window(path)
        if info.get('confirmed'):
            raise ComponentUpgradeError('upgrade_conflict')
        if not (info.get('rolledBack') or info.get('rollingBack') or info.get('rollbackFailed')):
            expire(store, info, req['id'])
