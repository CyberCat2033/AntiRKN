#!/usr/bin/env python3
"""Scenarios of the VM regression suite. Each gets its own overlay of golden."""
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import socket
import time

import vm_regression_lib as lib
from vm_regression_lib import remote, python, upload

OPTIONS = {}
# Positive traffic checks wait up to ~(retries+1)*timeout for convergence after a
# state change (restart, rollback, new probe credentials); each wait is logged as SLOW.
POSITIVE_RETRIES = 1
STATE_DIR = '/var/lib/tunhub-runner/'

WORKSPACE = 'b' * 32
PANEL_ID = '10000000000000000000000000000001'
USERS = [
    dict(id='c' * 32, login='alice', enabled=True),
    dict(id='d' * 32, login='bob', enabled=True),
]
VLESS_USERS = [dict(id=u['id'], enabled=u['enabled']) for u in USERS]
COMPILER_USERS = [dict(id=u['id'], enabled=u['enabled'], login=u['login'], name='Client ' + str(i))
                  for i, u in enumerate(USERS)]

VLESS_RAW_ID = '0' * 31 + '1'
VLESS_XHTTP_REALITY_ID = '0' * 31 + '2'
VLESS_XHTTP_TLS_ID = '0' * 31 + '3'
TT_CERT_ID = 'e' * 32
TT_RES_ID = 'f' * 32
AWG_RES_ID = 'a' * 32
XRAY_CORE_REV = '0455d0d28c4526937380505153e65a843d8612e8'


def active(unit='tunhub-runner'):
    return remote('systemctl is-active ' + unit, check=False).stdout.decode().strip() == 'active'


def enabled(unit='tunhub-runner'):
    return remote('systemctl is-enabled ' + unit, check=False).stdout.decode().strip() == 'enabled'


def diagnostic(rpc, count=3):
    request = dict(version=1, action='submit', id=secrets.token_hex(16), kind='diagnostic', count=count, interval=1)
    job = rpc.run_job(request, timeout=120)
    return request, job


def _vless_specs():
    xhttp_opts = lib.xhttp_defaults()
    return [
        dict(id=VLESS_RAW_ID, name='VLESS RAW REALITY', enabled=True, deleted=False,
             listen='0.0.0.0', port=2443, endpoint='127.0.0.1', externalPort=42443,
             transport='raw', security='reality', sni='vless.test', target='10.0.2.2:29443',
             path='/tunhub/', host='', mode='auto', certificate='', certificateKey='', region=''),
        dict(id=VLESS_XHTTP_REALITY_ID, name='VLESS XHTTP REALITY', enabled=True, deleted=False,
             listen='0.0.0.0', port=2444, endpoint='127.0.0.1', externalPort=42444,
             transport='xhttp', security='reality', sni='vless.test', target='10.0.2.2:29443',
             path='/tunhub/', host='', mode='auto', certificate='', certificateKey='', region='',
             xhttp=xhttp_opts),
        dict(id=VLESS_XHTTP_TLS_ID, name='VLESS XHTTP TLS', enabled=True, deleted=False,
             listen='0.0.0.0', port=2445, endpoint='127.0.0.1', externalPort=42445,
             transport='xhttp', security='tls', sni='vless.test', target='10.0.2.2:29443',
             path='/tunhub/', host='', mode='packet-up',
             certificate='/etc/tunhub-test-tls/server.crt',
             certificateKey='/etc/tunhub-test-tls/server.key',
             region='', xhttp=xhttp_opts),
    ]


def _tt_spec():
    return dict(id=TT_RES_ID, name='TrustTunnel Fixture', enabled=True, deleted=False,
                listen='0.0.0.0', port=28443, endpoint='127.0.0.1', externalPort=42449,
                domain='tt.fixture.test', certificateId=TT_CERT_ID, quic=False, ipv6=False,
                allowPrivate=True, outbound='direct', socksAddress='127.0.0.1:1080', rotation=0)


def _tt_probe(spec):
    """HTTP status codes a probe without credentials gets from the endpoint:
    a plain GET of the site, then a CONNECT (a web server, not a proxy, says
    404 and 405; TrustTunnel's default is 407 to both)."""
    requests = ['GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' % spec['domain'],
                'CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n']
    return python('\n'.join([
        'import socket,ssl',
        'c=ssl.create_default_context();c.check_hostname=False;c.verify_mode=ssl.CERT_NONE',
        'for line in %r:' % (requests,),
        '    s=c.wrap_socket(socket.create_connection(("127.0.0.1",%d),timeout=10),server_hostname=%r)'
        % (spec['port'], spec['domain']),
        '    s.sendall(line.encode());print(s.recv(64).split(b" ")[1].decode());s.close()',
    ])).stdout.decode().split()


def _compiler_workspace(vless_specs, vless_obs, tt_spec, tt_obs, awg_spec, awg_obs):
    return dict(
        version=3,
        id=WORKSPACE,
        users=COMPILER_USERS,
        inbounds=[dict(serverId='fixture', spec=s) for s in vless_specs],
        awgInterfaces=[dict(serverId='fixture', spec=awg_spec)],
        ttEndpoints=[dict(serverId='fixture', spec=tt_spec)],
        servers={
            'fixture': dict(observed=vless_obs),
            'tt/fixture': dict(observed=tt_obs),
            'awg/fixture': dict(observed=awg_obs),
        },
        profiles={},
    )


def _allow_echo_routing(version, panel_id):
    """Allow local echo ports 29880/29881 on 10.0.2.2 through the panel's freedom outbound."""
    python(f'''import sys, json, urllib.request, urllib.parse
from pathlib import Path
sys.path.insert(0, '/usr/local/lib/tunhub-runner/{version}')
from runner import Store
from vless import panel_for
store = Store(Path('/var/lib/tunhub-runner'))
api = panel_for(store, {panel_id!r})
value = api.call('/panel/api/xray/', {{}})
if isinstance(value, str): value = json.loads(value)
config = value['xraySetting']
if isinstance(config, str): config = json.loads(config)
outbound = next(o for o in config['outbounds'] if o['protocol'] == 'freedom')
tag = outbound['tag']
final = outbound.setdefault('settings', {{}}).setdefault('finalRules', [])
allow = dict(action='allow', ip=['10.0.2.2'], port='29880,29881')
changed = allow not in final
if changed: final.insert(0, allow)
rule = dict(type='field', ip=['10.0.2.2'], port='29880,29881', outboundTag=tag)
rules = config['routing']['rules']
if rule not in rules:
    rules.insert(0, rule)
    changed = True
if changed:
    req = urllib.request.Request(
        api.base + '/panel/api/xray/update',
        data=urllib.parse.urlencode(dict(xraySetting=json.dumps(config))).encode(),
        headers={{'Content-Type': 'application/x-www-form-urlencoded', 'Origin': api.origin, 'X-CSRF-Token': api.csrf}},
    )
    with api.client.open(req, timeout=20) as resp:
        result = json.load(resp)
    if result.get('success') is not True:
        raise RuntimeError('xray routing update failed')
store.close()
''')


def _check_traffic(ctx, workspace, resource_id, label, user_index=0, timeout=10.0, retries=POSITIVE_RETRIES):
    mihomo = lib.fixture('mihomo')
    ca_crt = lib.BASE / 'protocols-tls/ca.crt'
    work_dir = ctx.run_dir / ('mihomo-' + ctx.name) / (label + '-u' + str(user_index))
    return lib.check_proxy_traffic(workspace, USERS[user_index]['id'], resource_id, ca_crt, mihomo, work_dir,
                                   timeout=timeout, retries=retries)


def _fetch_live_workspace(ctx, meta):
    vless_obs = ctx.rpc(dict(version=1, action='vless_state', id=meta['panel_id']))['vlessState']
    tt_obs = ctx.rpc(dict(version=1, action='tt_state', id=meta['workspace_id']))['tt']['resources']
    awg_obs = ctx.rpc(dict(version=1, action='awg_state', id=meta['workspace_id']))['awgState']
    ws = _compiler_workspace(meta['vless_specs'], vless_obs, meta['tt_spec'], tt_obs, meta['awg_spec'], awg_obs)
    return ws, vless_obs, tt_obs, awg_obs


def _component_plan(version, component, choice=''):
    out = python(f"import sys, json; sys.path.insert(0, '/usr/local/lib/tunhub-runner/{version}'); "
                 f"from components import component_plan; print(json.dumps(component_plan({component!r}, {choice!r})))").stdout
    return json.loads(out)


def _stage_awg_build(job_id, source, prefix='component-'):
    """Everything an AmneziaWG install job would download, already in its
    work directory (the runner reuses an archive whose digest matches), plus
    the Go module cache, so the job builds offline. `component-prepare-`
    stages a component_prepare job instead."""
    directory = '/var/lib/tunhub-runner/' + prefix + job_id
    remote('mkdir -m 700 -p ' + directory + '/go-path/pkg')
    upload(source, directory + '/source.archive', mode='600')
    upload(lib.fixture('awg-tools'), directory + '/tools.archive', mode='600')
    upload(lib.fixture('awg-go'), directory + '/go.archive', mode='600')
    upload(lib.fixture('awg-gomod'), directory + '/awg-gomod.tar.gz', mode='600')
    remote('umask 077 && tar -xzf %s/awg-gomod.tar.gz -C %s/go-path/pkg && rm -f %s/awg-gomod.tar.gz'
           % (directory, directory, directory))


def _xray_version():
    out = remote('/usr/local/x-ui/bin/xray-linux-amd64 version').stdout.decode()
    m = re.search(r'Xray\s+v?([0-9]+\.[0-9]+\.[0-9]+)', out)
    return m.group(1) if m else ''


def _pinned_panel():
    import runpy
    return runpy.run_path(str(lib.ROOT / 'server/runner/panel_release.py'))['RELEASE']


def _start_from_bundled_core(ctx):
    """The pinned panel installs the Xray upgrade target already: put back
    the older Xray bundled in the 3x-ui archive and return its version."""
    import tarfile
    with tarfile.open(str(lib.fixture('panel'))) as archive:
        data = archive.extractfile('x-ui/bin/xray-linux-amd64').read()
    upload(data, '/root/bundled-xray', mode='755')
    # A rename, not a write into the running binary.
    remote('mv /root/bundled-xray /usr/local/x-ui/bin/xray-linux-amd64 && systemctl restart x-ui')
    version = ''
    for _ in range(60):
        version = _xray_version()
        if version and remote("pgrep -f '/bin/xray-linux'", check=False).returncode == 0:
            break
        time.sleep(1)
    ctx.check(bool(version) and version != _pinned_panel()['xrayVersion'], 'bundled_core_running')
    return version


def _load_meta():
    return json.loads((lib.BASE / 'protocols.meta.json').read_text())


def _protocols_disk_current(release):
    """True only for a protocols snapshot built by this exact runner release."""
    disk, meta_path = lib.BASE / 'protocols.qcow2', lib.BASE / 'protocols.meta.json'
    if not (disk.exists() and meta_path.exists()):
        return False
    try:
        return _load_meta().get('runner_release') == release
    except (OSError, ValueError):
        return False


def _drop_protocols_disk():
    for name in ('protocols.qcow2', 'protocols.meta.json'):
        (lib.BASE / name).unlink(missing_ok=True)


def _ensure_protocols_disk(ctx, vm):
    disk = lib.BASE / 'protocols.qcow2'
    if _protocols_disk_current(ctx.bundle['release']):
        return disk
    # Build protocols.qcow2 on demand if downstream scenarios are run with --only.
    protocols(ctx, vm, mutation=None)
    vm.stop()
    return disk


# ---------------------------------------------------------------- runner_upgrade

# Fault injected into the installer text in memory only: after the normal
# installation it erases the job history (database stays valid), as an
# installer that recreated or migrated the journal incorrectly would.
DROP_JOBS = ("\nimport sqlite3 as _sqlite3\n"
             "_db = _sqlite3.connect('/var/lib/tunhub-runner/jobs.sqlite', timeout=30)\n"
             "_db.execute('DELETE FROM events'); _db.execute('DELETE FROM jobs'); _db.commit(); _db.close()\n")


def runner_upgrade(ctx, vm, mutation=None):
    current = ctx.bundle
    # (a) fresh install of the current runner.
    vm.start(lib.new_overlay('runner-fresh', lib.BASE / 'golden.qcow2'))
    plan = lib.inspect_runner(current)
    ctx.check(plan['supported'] and plan['state'] == 'missing', 'fresh_vm_supported_and_runner_missing')
    result = lib.install_runner(current)
    ctx.check(result['active'], 'fresh_install_reports_active')
    ctx.check(active() and enabled(), 'fresh_daemon_active_and_enabled')
    ctx.check(ctx.rpc(dict(version=1, action='list')).get('code') == 'ok', 'fresh_rpc_works')
    _, job = diagnostic(ctx.rpc)
    ctx.check(job['status'] == 'succeeded', 'fresh_diagnostic_job_succeeds')
    vm.stop()
    # (b) upgrade from the previous release, with a job in the old journal.
    vm.start(lib.new_overlay('runner-upgrade', lib.BASE / 'golden.qcow2'))
    old = lib.previous_bundle(current, OPTIONS.get('previous_commit'))
    ctx.check(old['version'] != current['version'] and old['release'] != current['release'], 'previous_release_is_distinct')
    ctx.check(lib.install_runner(old)['active'], 'previous_release_installed')
    old_rpc = lib.Rpc(old['version'])
    request, before = diagnostic(old_rpc)
    ctx.check(before['status'] == 'succeeded' and len(lib.codes(before)) >= 3, 'old_release_job_ran')
    plan = lib.inspect_runner(current)
    ctx.check(plan['upgradable'], 'previous_release_recognised_as_upgradable')
    installer = current['runnerInstaller'] + (DROP_JOBS if mutation == 'installer_drops_jobs_db' else '')
    result = lib.install_runner(current, installer=installer)
    ctx.check(result['active'] and active(), 'upgraded_daemon_active')
    ctx.check(ctx.rpc(dict(version=1, action='list')).get('code') == 'ok', 'upgraded_rpc_works')
    response = ctx.rpc.status(request['id'])
    jobs = response.get('jobs') or []
    ctx.check(jobs and jobs[0]['status'] == 'succeeded', 'upgrade_preserves_old_job')
    ctx.check(lib.codes(jobs[0]) == lib.codes(before), 'upgrade_preserves_old_job_events')
    pid = lib.main_pid()
    ctx.check(pid not in ('', '0'), 'upgraded_daemon_has_pid')
    state = lib.inspect_runner(current)
    ctx.check(state['state'] == 'installed' and not state['upgradable'], 'repeat_plan_reports_installed')
    lib.install_runner(current)
    ctx.check(lib.main_pid() == pid, 'repeat_install_is_noop_same_mainpid')
    _, job = diagnostic(ctx.rpc, 1)
    ctx.check(job['status'] == 'succeeded', 'upgraded_runner_runs_new_jobs')


def runner_incidents(ctx, vm, mutation=None):
    vm.start(lib.new_overlay('runner-incidents', lib.BASE / 'golden.qcow2'))
    lib.install_runner(ctx.bundle)

    def read(check=True):
        result = python(ctx.bundle['incident_inspector'],
                        data=b'{"version":1,"action":"incident_report"}', timeout=12, check=check)
        return json.loads(result.stdout)['incidents'] if result.returncode == 0 else None

    def wait_for(condition):
        deadline = time.monotonic() + 35
        while time.monotonic() < deadline:
            snapshot = read(check=False)
            if snapshot and condition(snapshot):
                return snapshot
            time.sleep(1)
        return None

    original = read()
    ctx.check(original['state'] == 'active' and original['history'] == 'ready'
              and original['events'] == [], 'fresh_history_is_empty')
    remote('systemctl restart tunhub-runner.service')
    ctx.check(read()['events'] == [], 'planned_restart_not_recorded')
    remote("logger -t tunhub-incident-fixture 'fixture-canary-private-token'")
    remote('systemctl kill --kill-who=main --signal=KILL tunhub-runner.service')
    recovered = wait_for(lambda snapshot: snapshot['state'] == 'active' and len(snapshot['events']) == 1)
    ctx.check(recovered and recovered['events'][0]['signal'] == 'KILL', 'crash_retained_after_auto_restart')
    ctx.check('fixture-canary-private-token' not in json.dumps(recovered)
              and set(recovered['events'][0]) == {'at', 'result', 'version', 'exitStatus', 'signal'},
              'incident_contains_only_allowed_fields')

    remote('systemd-run --on-active=12s /usr/bin/systemctl start ssh.service')
    remote('systemctl stop ssh.socket ssh.service', check=False, timeout=10)
    ctx.check(read(check=False) is None, 'ssh_can_be_unavailable_independently')
    resumed = wait_for(lambda snapshot: snapshot['state'] == 'active')
    ctx.check(resumed and resumed['events'] == recovered['events'], 'history_unchanged_after_ssh_returns')

    remote('systemctl stop tunhub-runner.service')
    remote('mv /var/lib/tunhub-runner/jobs.sqlite /var/lib/tunhub-runner/jobs.saved')
    stopped = read()
    ctx.check(stopped['state'] == 'inactive' and stopped['events'] == recovered['events'],
              'history_readable_with_daemon_stopped_and_jobs_db_missing')
    ctx.check(ctx.rpc(dict(version=1, action='incident_report'))['incidents'] == stopped,
              'runner_rpc_can_also_read_without_jobs_db')
    remote('mkdir -p /run/systemd/system/tunhub-runner.service.d')
    upload(b'[Unit]\nStartLimitBurst=2\n[Service]\nExecStart=\nExecStart=/usr/bin/false\n',
           '/run/systemd/system/tunhub-runner.service.d/incident-test.conf')
    remote('systemctl daemon-reload && systemctl reset-failed tunhub-runner.service')
    remote('systemctl start tunhub-runner.service', check=False)
    # Some systemd releases retain the last process result when refusing the
    # next start. The failed state and two matching exits are both observable.
    failed = wait_for(lambda snapshot: snapshot['state'] == 'failed')
    ctx.check(failed and failed['result'] in ('start-limit-hit', 'exit-code')
              and len(failed['events']) == 3
              and [event['exitStatus'] for event in failed['events'][1:]] == [1, 1],
              'restart_loop_stops_after_two_failures_with_history')


# ---------------------------------------------------------------- protocols


def _traffic(ctx):
    response = ctx.rpc(dict(version=1, action='traffic_read', id=WORKSPACE))
    ctx.check(response.get('code') == 'ok', 'traffic_read_ok')
    return {(r['protocol'], r['id']): r for r in response.get('traffic', {}).get('resources', [])}


def _check_traffic_ledger(ctx, checked):
    """After real traffic every protocol counted both users this month, and a
    second read does not count it again. 3x-ui stores Xray counters every 10 s."""
    time.sleep(12)
    first = _traffic(ctx)
    for protocol, rid, label in checked:
        r = first.get((protocol, rid), {})
        users = {u['id']: u for u in r.get('users', [])}
        ok = r.get('state') == 'ok' and all(
            u['id'] in users and users[u['id']]['months']
            and users[u['id']]['months'][-1]['down'] > 0 and users[u['id']]['months'][-1]['up'] > 0
            for u in USERS[:2])
        ctx.check(ok, label + '_traffic_counted')
    # Nothing counted twice: the ledger of the idle AWG interface equals its
    # raw counters (all read since the interface came up), read after read.
    second = _traffic(ctx)
    if any(protocol == 'awg' for protocol, _, _ in checked):
        # Only on the VM that built the interface: a restored snapshot's
        # ledger also holds what was counted before its boot.
        def counters():
            clients = ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState'][0]['clients']
            return {c['id']: (c['tx'], c['rx']) for c in clients if c.get('rx') is not None}
        # An AmneziaWG passive keepalive leaves 5-15 s (randomized) after a
        # client's last packet and moves the counters between two reads
        # (2026-11-30: 2 of 13 runs failed so). Compare only a ledger read
        # while the counters stood still.
        for attempt in range(4):
            before = counters()
            second = _traffic(ctx)
            after = counters()
            if before == after:
                break
            time.sleep(5)
        ledger = {u['id']: u for u in second.get(('awg', AWG_RES_ID), {}).get('users', [])}
        ctx.check(before == after and all(uid in ledger and (ledger[uid]['down'], ledger[uid]['up']) == value
                                          for uid, value in after.items()), 'traffic_awg_ledger_matches_counters')
    ctx.check(all(u['down'] >= v['down'] and u['up'] >= v['up']
                  for k in first for u, v in zip(second.get(k, {}).get('users', []), first[k]['users'])),
              'traffic_totals_monotonic')


def protocols(ctx, vm, mutation=None):
    current = ctx.bundle
    protocols_disk = lib.BASE / 'protocols.qcow2'
    meta_path = lib.BASE / 'protocols.meta.json'
    tls_dir = lib.ensure_tls_material(lib.BASE / 'protocols-tls')

    if mutation is None and OPTIONS.get('reuse_protocols') and _protocols_disk_current(current['release']):
        meta = _load_meta()
        vm.start(lib.new_overlay('protocols-verify', protocols_disk))
        ws, vless_obs, tt_obs, awg_obs = _fetch_live_workspace(ctx, meta)
        ctx.check(len(vless_obs) == 3 and all(r['confirmed'] for r in vless_obs), 'vless_state_confirmed')
        ctx.check(len(tt_obs) == 1 and tt_obs[0]['confirmed'], 'tt_state_confirmed')
        ctx.check(len(awg_obs) == 1 and awg_obs[0]['confirmed'], 'awg_state_confirmed')
        with lib.EchoFixtures(tls_dir):
            for label, rid in [('vless_raw_reality', VLESS_RAW_ID), ('vless_xhttp_reality', VLESS_XHTTP_REALITY_ID),
                               ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID), ('tt', TT_RES_ID), ('awg', AWG_RES_ID)]:
                tcp, udp = _check_traffic(ctx, ws, rid, label)
                ctx.check(tcp and udp, label + '_tcp_udp')
        return

    if mutation is None:
        # A failed build must not leave an older snapshot for the dependent scenarios.
        _drop_protocols_disk()
    overlay_name = 'protocols-mut' if mutation is not None else 'protocols-build'
    building = lib.new_overlay(overlay_name, lib.BASE / 'golden.qcow2')
    vm.start(building)

    # 1. Runner + panel from cache; the runner installs fail2ban in the
    # background from the local repository (it must not get in the way).
    lib.fail2ban_repo(_run)
    ctx.check(lib.install_runner(current)['active'] and active(), 'runner_installed')
    panel_plan = json.loads(python(current['panel_inspector'], json.dumps(dict(port=2053)).encode()).stdout)['panelPlan']
    ctx.check(panel_plan['state'] == 'missing' and panel_plan['supported'] and panel_plan['portAvailable'], 'panel_plan_missing')
    panel_dir = '/var/lib/tunhub-runner/panel-' + PANEL_ID
    remote('mkdir -m 700 -p ' + panel_dir)
    upload(lib.fixture('panel'), panel_dir + '/release.tar.gz', mode='600')
    upload(lib.fixture('panel-core'), panel_dir + '/core.zip', mode='600')
    panel_job = ctx.rpc.run_job(dict(version=1, action='submit', id=PANEL_ID, kind='panel_install',
                                     count=6, interval=1, port=2053, fingerprint=panel_plan['fingerprint']))
    ctx.check(panel_job['status'] == 'succeeded', 'panel_installed')
    access_resp = ctx.rpc(dict(version=1, action='panel_access', id=PANEL_ID))
    access = access_resp.get('panelAccess') or {}
    pinned = _pinned_panel()
    ctx.check(access_resp.get('code') == 'ok' and access.get('panelVersion') == pinned['panelVersion']
              and access.get('xrayVersion') == pinned['xrayVersion'], 'panel_access_verified')

    # Allow test echo targets on 10.0.2.2:29880,29881 via panel API, and upload TLS certs.
    _allow_echo_routing(current['version'], PANEL_ID)
    remote('mkdir -m 700 -p /etc/tunhub-test-tls /root/cert/tt.fixture.test')
    upload(tls_dir / 'server.crt', '/etc/tunhub-test-tls/server.crt', mode='600')
    upload(tls_dir / 'server.key', '/etc/tunhub-test-tls/server.key', mode='600')
    upload(tls_dir / 'server.crt', '/root/cert/tt.fixture.test/fullchain.pem', mode='600')
    upload(tls_dir / 'server.key', '/root/cert/tt.fixture.test/privkey.pem', mode='600')
    upload(tls_dir / 'ca.crt', '/usr/local/share/ca-certificates/tunhub-fixture.crt', mode='644')
    remote('update-ca-certificates >/dev/null')

    # 2. VLESS inbounds (RAW/REALITY, XHTTP/REALITY, XHTTP/TLS) with 2 users
    vless_specs = _vless_specs()
    vless_payload = dict(version=1, workspaceId=WORKSPACE, panelId=PANEL_ID, resources=vless_specs, users=VLESS_USERS)
    vless_plan = ctx.rpc(dict(version=1, action='vless_plan', id=PANEL_ID, payload=json.dumps(vless_payload)))
    ctx.check(vless_plan.get('code') == 'ok', 'vless_plan_ok')
    vless_job = ctx.rpc.run_job(dict(
        version=1, action='submit', id=secrets.token_hex(16), kind='vless_apply',
        count=len(vless_specs) + 2, interval=1, payload=json.dumps(vless_payload),
        fingerprint=vless_plan['vlessPlan']['fingerprint']))
    ctx.check(vless_job['status'] == 'succeeded', 'vless_applied')
    vless_obs = ctx.rpc(dict(version=1, action='vless_state', id=PANEL_ID))['vlessState']
    ctx.check(len(vless_obs) == 3 and all(r['confirmed'] and len(r['clients']) == 2 for r in vless_obs)
              and len({c['uuid'] for r in vless_obs for c in r['clients']}) == 6, 'vless_state_confirmed')

    # 3. TrustTunnel component + certificate + endpoint with 2 users
    tt_comp_plan = _component_plan(current['version'], 'trusttunnel')
    ctx.check(tt_comp_plan['state'] == 'missing' and tt_comp_plan['supported'], 'tt_component_plan_missing')
    tt_comp_id = secrets.token_hex(16)
    tt_comp_dir = '/var/lib/tunhub-runner/component-' + tt_comp_id
    remote('mkdir -m 700 -p ' + tt_comp_dir)
    upload(lib.fixture('tt-endpoint'), tt_comp_dir + '/endpoint.archive', mode='600')
    tt_comp_job = ctx.rpc.run_job(dict(version=1, action='submit', id=tt_comp_id, kind='component_install',
                                       component='trusttunnel', payload='', count=6, interval=1,
                                       fingerprint=tt_comp_plan['fingerprint']))
    ctx.check(tt_comp_job['status'] == 'succeeded', 'tt_component_installed')

    cert_spec = dict(id=TT_CERT_ID, mode='files', domain='tt.fixture.test', listen='0.0.0.0',
                     expectedIps=['127.0.0.1'], email='',
                     certificate='/root/cert/tt.fixture.test/fullchain.pem',
                     privateKey='/root/cert/tt.fixture.test/privkey.pem',
                     certificatePem='', privateKeyPem='')
    cert_plan = ctx.rpc(dict(version=1, action='tt_certificate_plan', payload=json.dumps(cert_spec)))
    ctx.check(cert_plan.get('code') == 'ok', 'tt_cert_plan_ok')
    cert_job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='tt_certificate',
                                    count=4, interval=1, payload=json.dumps(cert_spec),
                                    fingerprint=cert_plan['tt']['fingerprint']))
    ctx.check(cert_job['status'] == 'succeeded', 'tt_certificate_installed')

    tt_spec = _tt_spec()
    tt_payload = dict(version=1, protocol='tt', workspaceId=WORKSPACE, panelId=WORKSPACE,
                      resources=[tt_spec], users=[dict(id=u['id'], login=u['login'], enabled=u['enabled']) for u in USERS])
    tt_plan = ctx.rpc(dict(version=1, action='tt_plan', id=WORKSPACE, payload=json.dumps(tt_payload)))
    ctx.check(tt_plan.get('code') == 'ok', 'tt_plan_ok')
    tt_job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='tt_apply',
                                  count=3, interval=1, payload=json.dumps(tt_payload),
                                  fingerprint=tt_plan['tt']['fingerprint']))
    ctx.check(tt_job['status'] == 'succeeded', 'tt_applied')
    tt_obs = ctx.rpc(dict(version=1, action='tt_state', id=WORKSPACE))['tt']['resources']
    ctx.check(len(tt_obs) == 1 and tt_obs[0]['confirmed'] and len(tt_obs[0]['clients']) == 2, 'tt_state_confirmed')
    ctx.check(_tt_probe(tt_spec) == ['404', '405'], 'tt_unauthenticated_probe_sees_web_server')

    # 4. AmneziaWG component (built offline with pre-cached Go modules) + interface with 2 users
    awg_comp_plan = _component_plan(current['version'], 'amneziawg')
    ctx.check(awg_comp_plan['state'] == 'missing' and awg_comp_plan['supported'], 'awg_component_plan_missing')
    awg_comp_id = secrets.token_hex(16)
    _stage_awg_build(awg_comp_id, lib.fixture('awg-source'))
    awg_comp_job = ctx.rpc.run_job(dict(version=1, action='submit', id=awg_comp_id, kind='component_install',
                                        component='amneziawg', payload='', count=6, interval=1,
                                        fingerprint=awg_comp_plan['fingerprint']), timeout=600)
    ctx.check(awg_comp_job['status'] == 'succeeded', 'awg_component_installed')

    awg_def_resp = ctx.rpc(dict(version=1, action='awg_defaults'))
    ctx.check(awg_def_resp.get('code') == 'ok', 'awg_defaults_ok')
    awg_spec = dict(awg_def_resp['awgDefaults'])
    awg_spec.update(id=AWG_RES_ID, name='AmneziaWG Fixture', endpoint='127.0.0.1', port=51820, externalPort=42450)
    awg_payload = dict(version=1, protocol='awg', workspaceId=WORKSPACE, panelId=WORKSPACE,
                       resources=[awg_spec], users=VLESS_USERS)
    awg_plan = ctx.rpc(dict(version=1, action='awg_plan', id=WORKSPACE, payload=json.dumps(awg_payload)))
    ctx.check(awg_plan.get('code') == 'ok', 'awg_plan_ok')
    awg_job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='awg_apply',
                                   count=3, interval=1, payload=json.dumps(awg_payload),
                                   fingerprint=awg_plan['awgPlan']['fingerprint']))
    ctx.check(awg_job['status'] == 'succeeded', 'awg_applied')
    awg_obs = ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState']
    ctx.check(len(awg_obs) == 1 and awg_obs[0]['confirmed'] and len(awg_obs[0]['clients']) == 2
              and len({c['privateKey'] for c in awg_obs[0]['clients']}) == 2, 'awg_state_confirmed')

    # 5. Real TCP + UDP traffic through every inbound via pinned Mihomo + production compiler
    ws = _compiler_workspace(vless_specs, vless_obs, tt_spec, tt_obs, awg_spec, awg_obs)
    _guard_active(ctx, 'ssh_guard_active_with_protocols', timeout=120)
    _traffic(ctx)  # The first read of each resource is the accounting baseline.
    with lib.EchoFixtures(tls_dir):
        for label, rid in [('vless_raw_reality', VLESS_RAW_ID), ('vless_xhttp_reality', VLESS_XHTTP_REALITY_ID)]:
            tcp, udp = _check_traffic(ctx, ws, rid, label)
            ctx.check(tcp and udp, label + '_tcp_udp')
        if mutation == 'drop_vless_tls_before_traffic_check':
            remote('iptables -I INPUT 1 -p tcp --dport 2445 -j DROP')
        tcp, udp = _check_traffic(ctx, ws, VLESS_XHTTP_TLS_ID, 'vless_xhttp_tls',
                                  timeout=6.0 if mutation else 10.0, retries=0 if mutation else POSITIVE_RETRIES)
        ctx.check(tcp and udp, 'vless_xhttp_tls_tcp_udp')
        for label, rid in [('tt', TT_RES_ID), ('awg', AWG_RES_ID)]:
            tcp, udp = _check_traffic(ctx, ws, rid, label)
            ctx.check(tcp and udp, label + '_tcp_udp')
        # Also verify the second user (bob) across protocols.
        for label, rid in [('vless_raw_reality_u1', VLESS_RAW_ID), ('tt_u1', TT_RES_ID), ('awg_u1', AWG_RES_ID)]:
            tcp, udp = _check_traffic(ctx, ws, rid, label, user_index=1)
            ctx.check(tcp and udp, label + '_tcp_udp')
    # This TrustTunnel allows private networks (the echo fixtures), so its
    # clients could reach a loopback metrics listener: it must not count.
    _check_traffic_ledger(ctx, [('vless', VLESS_RAW_ID, 'vless_raw_reality'), ('awg', AWG_RES_ID, 'awg')])
    ctx.check(_traffic(ctx).get(('tt', TT_RES_ID), {}).get('state') == 'off', 'tt_private_endpoint_has_no_client_metrics')

    if mutation is None:
        vm.stop()
        meta = dict(
            panel_id=PANEL_ID,
            workspace_id=WORKSPACE,
            runner_version=current['version'],
            runner_release=current['release'],
            vless_specs=vless_specs,
            tt_spec=tt_spec,
            awg_spec=awg_spec,
        )
        meta_path.write_text(json.dumps(meta, indent=2) + '\n')
        os.replace(building, protocols_disk)


# ---------------------------------------------------------------- inbound_isolation

def inbound_isolation(ctx, vm, mutation=None):
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('inbound-isolation', disk))
    ws, _, _, _ = _fetch_live_workspace(ctx, meta)
    all_ids = [s['id'] for s in meta['vless_specs']] + [TT_RES_ID, AWG_RES_ID]
    tt_unit = 'tunhub-tt@%s.service' % TT_RES_ID

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all(all(_check_traffic(ctx, ws, rid, 'base-' + rid[-4:])) for rid in all_ids), 'baseline_all_inbounds_pass')

        # (a) Break TrustTunnel only -> TT unconfirmed & fails traffic; VLESS + AWG stay healthy.
        remote('systemctl stop ' + tt_unit)
        tt_state = ctx.rpc(dict(version=1, action='tt_state', id=WORKSPACE))['tt']['resources']
        ctx.check(len(tt_state) == 1 and not tt_state[0]['confirmed'], 'tt_state_unconfirmed_when_stopped')
        tt_tcp, tt_udp = _check_traffic(ctx, ws, TT_RES_ID, 'tt-down', timeout=5.0, retries=0)
        ctx.check(not tt_tcp and not tt_udp, 'tt_traffic_fails_when_stopped')

        if mutation == 'kill_extra_inbound_during_tt_outage':
            remote('iptables -I INPUT 1 -p tcp --dport 2443 -j DROP')

        for label, rid in [('vless_raw', VLESS_RAW_ID), ('vless_xhttp_reality', VLESS_XHTTP_REALITY_ID),
                           ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID), ('awg', AWG_RES_ID)]:
            tcp, udp = _check_traffic(ctx, ws, rid, 'during-tt-outage-' + label,
                                      timeout=6.0 if mutation else 10.0, retries=0 if mutation else POSITIVE_RETRIES)
            ctx.check(tcp and udp, label + '_passes_during_tt_outage')

        vless_state = ctx.rpc(dict(version=1, action='vless_state', id=PANEL_ID))['vlessState']
        awg_state = ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState']
        ctx.check(all(r['confirmed'] for r in vless_state), 'vless_state_confirmed_during_tt_outage')
        ctx.check(all(r['confirmed'] for r in awg_state), 'awg_state_confirmed_during_tt_outage')

        # Repair TT -> confirmed & passes again.
        remote('systemctl start ' + tt_unit)
        for _ in range(15):
            tt_state = ctx.rpc(dict(version=1, action='tt_state', id=WORKSPACE))['tt']['resources']
            if tt_state and tt_state[0]['confirmed']:
                break
            time.sleep(1)
        ctx.check(bool(tt_state) and tt_state[0]['confirmed'], 'tt_state_confirmed_after_repair')
        tt_tcp, tt_udp = _check_traffic(ctx, ws, TT_RES_ID, 'tt-repaired')
        ctx.check(tt_tcp and tt_udp, 'tt_traffic_passes_after_repair')

        # (b) Make ONE Xray inbound (2444 XHTTP/REALITY) unreachable -> only that inbound fails.
        remote('iptables -I INPUT 1 -p tcp --dport 2444 -j DROP')
        try:
            x_tcp, x_udp = _check_traffic(ctx, ws, VLESS_XHTTP_REALITY_ID, 'xhttp-dropped', timeout=5.0, retries=0)
            ctx.check(not x_tcp and not x_udp, 'vless_xhttp_reality_fails_when_dropped')
            for label, rid in [('vless_raw', VLESS_RAW_ID), ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID),
                               ('tt', TT_RES_ID), ('awg', AWG_RES_ID)]:
                tcp, udp = _check_traffic(ctx, ws, rid, 'during-xhttp-outage-' + label)
                ctx.check(tcp and udp, label + '_passes_during_xhttp_outage')
            ctx.check(ctx.rpc(dict(version=1, action='tt_state', id=WORKSPACE))['tt']['resources'][0]['confirmed'],
                      'tt_state_confirmed_during_xhttp_outage')
            ctx.check(ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState'][0]['confirmed'],
                      'awg_state_confirmed_during_xhttp_outage')
        finally:
            remote('iptables -D INPUT -p tcp --dport 2444 -j DROP', check=False)

        ctx.check(all(all(_check_traffic(ctx, ws, rid, 'repaired-' + rid[-4:])) for rid in all_ids),
                  'all_inbounds_pass_after_xhttp_repair')


# ---------------------------------------------------------------- upgrade_rollback

def _probe_workspace(spec, observation, probe_user):
    return dict(
        version=3,
        id=WORKSPACE,
        users=[dict(probe_user, login='probe', name='Diagnostic')],
        inbounds=[dict(serverId='fixture', spec=spec)],
        awgInterfaces=[],
        ttEndpoints=[],
        servers={'fixture': dict(observed=[observation])},
        profiles={},
    )


def upgrade_rollback(ctx, vm, mutation=None):
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('upgrade-rollback', disk))
    ws, _, _, _ = _fetch_live_workspace(ctx, meta)
    all_ids = [s['id'] for s in meta['vless_specs']] + [TT_RES_ID, AWG_RES_ID]
    ca_crt = lib.BASE / 'protocols-tls/ca.crt'
    mihomo = lib.fixture('mihomo')
    candidate_zip = lib.fixture('xray-candidate')
    previous = _start_from_bundled_core(ctx)

    def all_pass(tag):
        for rid in all_ids:
            tcp, udp = _check_traffic(ctx, ws, rid, tag + '-' + rid[-4:])
            if not (tcp and udp):
                return False
        return True

    def check_probe_ws(probe_ws, label, timeout=10.0, retries=POSITIVE_RETRIES):
        rid = probe_ws['inbounds'][0]['spec']['id']
        uid = probe_ws['users'][0]['id']
        work_dir = ctx.run_dir / ('mihomo-' + ctx.name) / label
        tcp, udp = lib.check_proxy_traffic(probe_ws, uid, rid, ca_crt, mihomo, work_dir,
                                           timeout=timeout, retries=retries)
        return tcp and udp

    def begin_tx(tag):
        plan_resp = ctx.rpc(dict(version=1, action='xray_check_plan', id=PANEL_ID))
        if plan_resp.get('code') != 'ok' or not plan_resp['xrayCheck']['available']:
            raise AssertionError('xray_check_plan unavailable: ' + str(plan_resp.get('code')))
        plan = plan_resp['xrayCheck']
        leases, probes = [], []
        for idx, spec in enumerate(meta['vless_specs']):
            lease = secrets.token_hex(16)
            resp = ctx.rpc(dict(version=1, action='probe_begin', id=lease,
                                payload=json.dumps(dict(protocol='vless', resource=spec['id'],
                                                        workspace=WORKSPACE, spec=spec))))
            if resp.get('code') != 'ok':
                raise AssertionError('probe_begin failed: ' + str(resp.get('code')))
            access = resp['connectionProbe']
            pws = _probe_workspace(spec, access['observation'], access['user'])
            if not check_probe_ws(pws, f'{tag}-base-{idx}'):
                raise AssertionError('probe baseline failed for ' + spec['id'])
            leases.append(lease)
            probes.append(pws)
        tx_key = secrets.token_hex(16)
        tx_dir = '/var/lib/tunhub-runner/xray-upgrades/' + tx_key
        remote('mkdir -m 700 -p ' + tx_dir)
        upload(candidate_zip, tx_dir + '/candidate.zip', mode='600')
        begin_payload = dict(
            panelId=PANEL_ID,
            fingerprint=plan['fingerprint'],
            leases=leases,
            network='vm-regression',
            core=XRAY_CORE_REV,
            baseline=[dict(lease=k, tcp=True, udp=True) for k in leases],
        )
        res = ctx.rpc(dict(version=1, action='xray_check_begin', id=tx_key, payload=json.dumps(begin_payload)))
        if res.get('code') != 'ok':
            raise AssertionError('xray_check_begin failed: ' + str(res.get('code')))
        commit_info = dict(nonce=res['xrayCheck']['nonce'], manifest=res['xrayCheck']['manifest'])
        status = None
        for _ in range(90):
            st = ctx.rpc(dict(version=1, action='xray_check_status', id=tx_key))
            status = st.get('xrayCheck') or {}
            if status.get('phase') in ('awaiting_checks', 'rolled_back', 'not_changed', 'recovery_required'):
                break
            time.sleep(1)
        if not status or status.get('phase') != 'awaiting_checks':
            raise AssertionError('unexpected begin phase: ' + str(status))
        return tx_key, commit_info, leases, probes

    def close_leases(leases):
        for k in leases:
            ended = ctx.rpc(dict(version=1, action='probe_end', id=k))
            if ended.get('connectionProbe') != dict(closed=True, stable=True):
                raise AssertionError('probe_end failed: ' + str(ended))

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        plan_resp = ctx.rpc(dict(version=1, action='xray_check_plan', id=PANEL_ID))
        ctx.check(plan_resp.get('code') == 'ok' and plan_resp['xrayCheck']['supported']
                  and plan_resp['xrayCheck']['available'] and plan_resp['xrayCheck']['current'] == previous
                  and plan_resp['xrayCheck']['candidate'] == '26.11.9', 'xray_upgrade_plan_ready')

        # (a) Injected canary regression during check window -> rollback
        tx_a, commit_a, leases_a, probes_a = begin_tx('a')
        ctx.check(_xray_version() == '26.11.9', 'canary_candidate_active_in_window')
        remote('iptables -I INPUT 1 -p tcp --dport 2444 -j DROP')
        try:
            ctx.check(not check_probe_ws(probes_a[1], 'a-dropped', timeout=5.0, retries=0)
                      and check_probe_ws(probes_a[0], 'a-raw-ok')
                      and check_probe_ws(probes_a[2], 'a-tls-ok'), 'canary_regression_detected')
            if mutation == 'corrupt_rollback_previous':
                remote('printf corrupted > /var/lib/tunhub-runner/xray-upgrades/%s/previous' % tx_a)
            abort_resp = ctx.rpc(dict(version=1, action='xray_check_abort', id=tx_a, payload=json.dumps(commit_a)))
            ctx.check(abort_resp.get('code') == 'ok' and (abort_resp.get('xrayCheck') or {}).get('phase') == 'rolled_back',
                      'canary_abort_rolls_back')
        finally:
            remote('iptables -D INPUT -p tcp --dport 2444 -j DROP', check=False)
        close_leases(leases_a)
        ctx.check(_xray_version() == previous, 'canary_restored_original_xray_version')
        ctx.check(all_pass('after-canary'), 'all_inbounds_pass_after_canary_rollback')

        # (b) Deadline/watchdog path: runner stopped, deadline expires, independent watchdog rolls back
        tx_b, commit_b, leases_b, _ = begin_tx('b')
        ctx.check(_xray_version() == '26.11.9', 'watchdog_candidate_active_in_window')
        remote('systemctl stop tunhub-runner')
        watchdog_unit = 'tunhub-xray-rollback-' + tx_b + '.service'
        ctx.check(active(watchdog_unit), 'watchdog_unit_active')
        if mutation == 'disable_watchdog_unit':
            remote('systemctl stop ' + watchdog_unit)
        python(f'''import sys, time
sys.path.insert(0, '/usr/local/lib/tunhub-runner/{meta["runner_version"]}')
from runner import Store, STATE
import xray_transaction as x
import connectivity_probe as p
s = Store(STATE)
with p.operation_lock(s):
    info = x.load(s, {tx_b!r})
    info['deadline'] = time.time() - 1
    x.save(s, info)
s.close()
''')
        phase = None
        wait_limit = 15 if mutation == 'disable_watchdog_unit' else 60
        for _ in range(wait_limit):
            st = ctx.rpc(dict(version=1, action='xray_check_status', id=tx_b))
            phase = (st.get('xrayCheck') or {}).get('phase')
            if phase == 'rolled_back':
                break
            time.sleep(1)
        try:
            ctx.check(phase == 'rolled_back', 'watchdog_rolls_back_when_runner_stopped')
            late = ctx.rpc(dict(version=1, action='xray_check_commit', id=tx_b, payload=json.dumps(commit_b)))
            ctx.check(late.get('code') == 'xray_check_late', 'late_commit_rejected')
        finally:
            remote('systemctl start tunhub-runner')
        close_leases(leases_b)
        ctx.check(_xray_version() == previous, 'watchdog_restored_original_xray_version')
        ctx.check(all_pass('after-watchdog'), 'all_inbounds_pass_after_watchdog_rollback')

        # (c) Successful upgrade commit
        tx_c, commit_c, leases_c, probes_c = begin_tx('c')
        ctx.check(all(check_probe_ws(pws, f'c-ok-{i}') for i, pws in enumerate(probes_c)), 'commit_window_checks_pass')
        commit_c.update(network='vm-regression', checks=[dict(lease=k, tcp=True, udp=True) for k in leases_c])
        commit_resp = ctx.rpc(dict(version=1, action='xray_check_commit', id=tx_c, payload=json.dumps(commit_c)))
        ctx.check(commit_resp.get('code') == 'ok' and (commit_resp.get('xrayCheck') or {}).get('phase') == 'committed',
                  'xray_upgrade_committed')
        close_leases(leases_c)
        ctx.check(_xray_version() == '26.11.9', 'xray_committed_version_active')
        ctx.check(all_pass('after-commit'), 'all_inbounds_pass_after_commit')


# ---------------------------------------------------------------- reboot

def reboot(ctx, vm, mutation=None):
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('reboot', disk))

    diag_req, diag_before = diagnostic(ctx.rpc, 1)
    ctx.check(diag_before['status'] == 'succeeded', 'pre_reboot_diagnostic_succeeded')
    previous_boot = lib.boot_id()

    if mutation == 'disable_tt_unit_before_reboot':
        remote('systemctl disable tunhub-tt@%s.service' % TT_RES_ID)

    reboot_req = dict(version=1, action='submit', id=secrets.token_hex(16), kind='server_reboot', count=2, interval=1)
    ctx.check(ctx.rpc(reboot_req).get('code') == 'ok', 'server_reboot_submitted')
    vm.wait_boot(previous_boot, timeout=240)
    ctx.check(lib.boot_id() != previous_boot, 'post_reboot_new_boot_id')

    for _ in range(30):
        if active('tunhub-runner'):
            break
        time.sleep(1)
    ctx.check(active('tunhub-runner'), 'post_reboot_runner_active')
    _guard_active(ctx, 'post_reboot_ssh_guard_active', timeout=120)

    reboot_job = ctx.rpc.wait_job(reboot_req['id'], timeout=60)
    ctx.check(reboot_job['status'] == 'succeeded', 'post_reboot_job_succeeded')

    # Earlier jobs from protocols setup and pre-reboot remain readable in jobs.sqlite.
    panel_jobs = (ctx.rpc.status(PANEL_ID).get('jobs') or [])
    diag_jobs = (ctx.rpc.status(diag_req['id']).get('jobs') or [])
    ctx.check(bool(panel_jobs) and panel_jobs[0]['status'] == 'succeeded'
              and bool(diag_jobs) and diag_jobs[0]['status'] == 'succeeded', 'post_reboot_jobs_db_intact')

    ws, vless_obs, tt_obs, awg_obs = _fetch_live_workspace(ctx, meta)
    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(len(vless_obs) == 3 and all(r['confirmed'] for r in vless_obs), 'post_reboot_vless_confirmed')
        for label, rid in [('vless_raw', VLESS_RAW_ID), ('vless_xhttp_reality', VLESS_XHTTP_REALITY_ID),
                           ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID)]:
            tcp, udp = _check_traffic(ctx, ws, rid, 'reboot-' + label)
            ctx.check(tcp and udp, 'post_reboot_' + label + '_passes')

        ctx.check(len(awg_obs) == 1 and awg_obs[0]['confirmed'], 'post_reboot_awg_confirmed')
        awg_tcp, awg_udp = _check_traffic(ctx, ws, AWG_RES_ID, 'reboot-awg')
        ctx.check(awg_tcp and awg_udp, 'post_reboot_awg_passes')

        ctx.check(len(tt_obs) == 1 and tt_obs[0]['confirmed'], 'post_reboot_tt_confirmed')
        tt_tcp, tt_udp = _check_traffic(ctx, ws, TT_RES_ID, 'reboot-tt')
        ctx.check(tt_tcp and tt_udp, 'post_reboot_tt_passes')


# ---------------------------------------------------------------- tt_metrics_upgrade

def tt_metrics_upgrade(ctx, vm, mutation=None):
    """A TrustTunnel endpoint written before runner v77 (no metrics section,
    private networks off) and v85 (407 to unauthenticated requests) gets
    per-client metrics and web server answers once the worker restarts, stays
    confirmed and counts its clients."""
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('tt-metrics', disk))
    ws, _, _, _ = _fetch_live_workspace(ctx, meta)
    vpn = '/etc/tunhub-components/trusttunnel/%s/vpn.toml' % TT_RES_ID
    unit = 'tunhub-tt@%s.service' % TT_RES_ID
    ctx.check('per_client_metrics' not in remote('cat ' + vpn).stdout.decode(), 'old_endpoint_has_no_metrics')
    # The stage endpoint allows private networks (the echo fixtures); its
    # record now says it does not, like an endpoint of an older runner.
    # Its file has no web server answers either, as before v85; the record
    # holds that file's hash, as that runner wrote it.
    python("import hashlib,json,re,sqlite3\n"
           "from pathlib import Path\n"
           "p=Path(%r);t=p.read_text()\n"
           "t=re.sub(r'(?m)^\"?(non_connect_)?auth_failure_status_code\"? = .*\\n','',t);p.write_text(t)\n"
           "db=sqlite3.connect('/var/lib/tunhub-runner/jobs.sqlite')\n"
           "d=json.loads(db.execute('SELECT data FROM tt_resources WHERE id=?',(%r,)).fetchone()[0])\n"
           "d['spec']['allowPrivate']=False\n"
           "d['hashes'][0]=hashlib.sha256(p.read_bytes()).hexdigest()\n"
           "db.execute('UPDATE tt_resources SET data=? WHERE id=?',(json.dumps(d,sort_keys=True),%r))\n"
           "db.commit()\n" % (vpn, TT_RES_ID, TT_RES_ID))
    ctx.check('auth_failure_status_code' not in remote('cat ' + vpn).stdout.decode(), 'old_endpoint_has_no_web_answers')
    pid = lib.main_pid()
    remote('systemctl restart tunhub-runner')
    deadline = time.monotonic() + 90
    migrated = False
    while time.monotonic() < deadline and not migrated:
        time.sleep(3)
        migrated = re.search(r'per_client_metrics"?\s*=\s*true', remote('cat ' + vpn).stdout.decode()) is not None
    if not migrated:
        print(remote('journalctl -u tunhub-runner -n 40 --no-pager | grep -v heartbeat; '
                     'cat /var/lib/tunhub-runner/tt-metrics.json; echo; sha256sum ' + vpn + '; '
                     "sqlite3 /var/lib/tunhub-runner/jobs.sqlite \"SELECT status FROM jobs WHERE status IN ('planned','running')\"",
                     check=False).stdout.decode(errors='replace')[-4000:])
    ctx.check(migrated and lib.main_pid() != pid, 'worker_enables_metrics_after_restart')
    ctx.check(remote('systemctl is-active ' + unit, check=False).returncode == 0, 'tt_active_with_metrics')
    after = remote('cat ' + vpn).stdout.decode()
    ctx.check(re.search(r'(?m)^"?auth_failure_status_code"? = 405$', after) is not None and
              re.search(r'(?m)^"?non_connect_auth_failure_status_code"? = 404$', after) is not None,
              'worker_writes_web_answers_after_restart')
    ctx.check(_tt_probe(_tt_spec()) == ['404', '405'], 'tt_migrated_probe_sees_web_server')
    tt_state = ctx.rpc(dict(version=1, action='tt_state', id=WORKSPACE))['tt']['resources']
    ctx.check(len(tt_state) == 1 and tt_state[0]['confirmed'], 'tt_confirmed_after_migration')
    _traffic(ctx)
    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        for index in (0, 1):
            tcp, udp = _check_traffic(ctx, ws, TT_RES_ID, 'tt-metrics-u%d' % index, user_index=index)
            ctx.check(tcp and udp, 'tt_traffic_after_migration_u%d' % index)
    _check_traffic_ledger(ctx, [('tt', TT_RES_ID, 'tt_migrated')])


# ---------------------------------------------------------------- reality_target

def _xray_pid():
    return remote("pgrep -o -f '/bin/xray-linux'").stdout.decode().strip()


def _panel_rows(version, remark_prefix):
    out = python(f'''import sys, json
from pathlib import Path
sys.path.insert(0, '/usr/local/lib/tunhub-runner/{version}')
from runner import Store
from vless import panel_for
store = Store(Path('/var/lib/tunhub-runner'))
rows = panel_for(store, {PANEL_ID!r}).call('/panel/api/inbounds/list')
print(json.dumps([dict(id=r['id'], remark=r['remark'], port=r['port']) for r in rows if r['remark'].startswith({remark_prefix!r})]))
store.close()
''').stdout
    return json.loads(out)


def tt_certificate_takeover(ctx, vm, mutation=None):
    """A certificate renewal unit written by an earlier runner (v24-v83 kept
    their own directory in ExecStart) is taken over by the next certificate
    job instead of failing it with tt_conflict; an edited unit still blocks."""
    disk = _ensure_protocols_disk(ctx, vm)
    vm.start(lib.new_overlay('tt-certificate-takeover', disk))
    version = ctx.bundle['version']  # 'v<N>'
    unit = '/etc/systemd/system/tunhub-tt-certificates.service'
    current = remote('cat ' + unit).stdout.decode()
    ctx.check('/tunhub-runner/%s/tt_certificates.py watch' % version in current, 'unit_written_by_current_runner')
    older = current.replace('/tunhub-runner/%s/' % version, '/tunhub-runner/v82/')
    if mutation == 'foreign_certificate_unit':
        older = older.replace('TimeoutStartSec=900', 'TimeoutStartSec=0')
    python("from pathlib import Path\nPath(%r).write_text(%r)\n" % (unit, older))
    remote('systemctl daemon-reload')
    pairs = 'ls -d /etc/tunhub-certificates/%s/pair-*' % TT_CERT_ID
    generations = remote(pairs).stdout.decode().split()
    ctx.check(len(generations) == 1, 'one_certificate_generation')
    cert_spec = dict(id=TT_CERT_ID, mode='files', domain='tt.fixture.test', listen='0.0.0.0',
                     expectedIps=['127.0.0.1'], email='',
                     certificate='/root/cert/tt.fixture.test/fullchain.pem',
                     privateKey='/root/cert/tt.fixture.test/privkey.pem',
                     certificatePem='', privateKeyPem='')
    plan = ctx.rpc(dict(version=1, action='tt_certificate_plan', payload=json.dumps(cert_spec)))
    ctx.check(plan.get('code') == 'ok', 'tt_cert_plan_ok')
    job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='tt_certificate',
                               count=4, interval=1, payload=json.dumps(cert_spec),
                               fingerprint=plan['tt']['fingerprint']))
    ctx.check(job['status'] == 'succeeded', 'certificate_job_takes_over_older_runner_unit')
    ctx.check(remote('cat ' + unit).stdout.decode() == current, 'unit_points_at_current_runner')
    ctx.check(remote('systemctl is-active tunhub-tt-certificates.timer', check=False).returncode == 0,
              'renewal_timer_active')
    after = remote(pairs).stdout.decode().split()
    ctx.check(after == generations and all(
        remote('test -s %s/fullchain.pem -a -s %s/privkey.pem' % (g, g), check=False).returncode == 0 for g in after),
        'same_complete_generation_kept')
    tt = ctx.rpc(dict(version=1, action='tt_state', id=WORKSPACE))
    ctx.check(tt.get('code') == 'ok', 'tt_state_after_takeover')


def reality_target(ctx, vm, mutation=None):
    """FR-SNI S5: a temporary REALITY inbound for one target and SNI.

    Real 3x-ui and Xray: the inbound is hot-added (Xray keeps its PID), real
    Mihomo traffic with a 100 KB transfer passes through it, managed inbounds
    keep working, discovery hides it, and the lease end removes it.
    """
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('reality-target', disk))
    version = ctx.bundle['version']
    ws, _, _, _ = _fetch_live_workspace(ctx, meta)
    # Target is the SNI with a port; the disposable VM resolves the host TLS fixture.
    remote("grep -q ' vless.test$' /etc/hosts || echo '10.0.2.2 vless.test' >> /etc/hosts")
    raw = next(s for s in meta['vless_specs'] if s['id'] == VLESS_RAW_ID)
    lease = secrets.token_hex(16)
    tunnel = None
    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all(_check_traffic(ctx, ws, VLESS_RAW_ID, 'managed-before')), 'managed_raw_before')
        pid = _xray_pid()
        try:
            # The form's port (v104+) is held by a managed inbound here: the
            # probe falls back to a high port, and begin returns only after a
            # REALITY handshake through it.
            response = ctx.rpc(dict(version=1, action='probe_begin', id=lease, payload=json.dumps(dict(
                protocol='reality_target', panel=PANEL_ID, target='vless.test:29443', sni='vless.test',
                port=raw['port']))))
            ctx.check(response.get('code') == 'ok', 'begin_ok')
            access = response['connectionProbe']
            observed = access['observation']
            port = observed['spec']['port']
            ctx.check(20000 <= port < 61000 and port != raw['port'], 'busy_form_port_falls_back_to_probe_range')
            ctx.check(_xray_pid() == pid, 'xray_not_restarted_by_begin')
            ctx.check([r['port'] for r in _panel_rows(version, 'TunHub:probe:')] == [port], 'one_temporary_inbound')
            listed = ctx.rpc(dict(version=1, action='panel_discover'))
            names = [i['name'] for p in listed.get('panelDiscovery', {}).get('panels', []) for i in p.get('inbounds', [])]
            ctx.check(listed.get('code') == 'ok' and bool(names) and not any(n.startswith('TunHub:probe:') for n in names),
                      'discovery_hides_temporary_inbound')
            local = lib._free_port()
            tunnel = subprocess.Popen(lib.ssh_command()[:-1] + ['-N', '-o', 'ExitOnForwardFailure=yes',
                                      '-L', '127.0.0.1:%d:127.0.0.1:%d' % (local, port), lib.ssh_command()[-1]],
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            for _ in range(50):
                try:
                    with socket.create_connection(('127.0.0.1', local), timeout=.2):
                        break
                except OSError:
                    time.sleep(.1)
            spec = dict(raw, id=observed['id'], name='REALITY target check', port=port, endpoint='127.0.0.1',
                        externalPort=local, target='vless.test:29443', sni='vless.test')
            observation = dict(observed, workspaceId=WORKSPACE, spec=spec)
            probe_ws = _probe_workspace(spec, observation, access['user'])
            work_dir = ctx.run_dir / ('mihomo-' + ctx.name) / 'temporary'
            tcp, udp = lib.check_proxy_traffic(probe_ws, access['user']['id'], spec['id'], lib.BASE / 'protocols-tls/ca.crt',
                                               lib.fixture('mihomo'), work_dir, retries=POSITIVE_RETRIES, download=100 * 1024)
            ctx.check(tcp, 'temporary_inbound_tcp_and_100kb')
            ctx.check(udp, 'temporary_inbound_udp')
            ctx.check(all(_check_traffic(ctx, ws, VLESS_RAW_ID, 'managed-during')), 'managed_raw_during')
        finally:
            if tunnel is not None:
                tunnel.terminate()
                tunnel.wait(timeout=10)
            end = ctx.rpc(dict(version=1, action='probe_end', id=lease))
        ctx.check(end.get('code') == 'ok' and end['connectionProbe'] == dict(closed=True, stable=True), 'end_closed_stable')
        ctx.check(_panel_rows(version, 'TunHub:probe:') == [], 'temporary_inbound_removed')
        ctx.check(remote('ss -ltn | grep -q ":%d "' % port, check=False).returncode != 0, 'port_closed')
        ctx.check(_xray_pid() == pid, 'xray_not_restarted_by_end')
        ctx.check(all(_check_traffic(ctx, ws, VLESS_RAW_ID, 'managed-after')), 'managed_raw_after')
        ctx.check(ctx.rpc(dict(version=1, action='probe_end', id=lease))['connectionProbe'] == dict(closed=True, stable=True),
                  'end_is_idempotent')


# ---------------------------------------------------------------- vless_hot_clients

def vless_hot_clients(ctx, vm, mutation=None):
    """A client-only VLESS change reaches the running Xray without a restart.

    One job revokes Bob and adds Carol on every managed VLESS inbound: Xray
    keeps its PID, Bob's old profile stops passing traffic at once, Carol's
    new one and Alice's keep or gain access.
    """
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('vless-hot-clients', disk))
    before, _, _, _ = _fetch_live_workspace(ctx, meta)
    alice, bob = VLESS_USERS
    carol = dict(id='9' * 32, login='carol', enabled=True)
    ca_crt, mihomo = lib.BASE / 'protocols-tls/ca.crt', lib.fixture('mihomo')

    def traffic(workspace, user_id, label, negative=False):
        work_dir = ctx.run_dir / ('mihomo-' + ctx.name) / label
        return lib.check_proxy_traffic(workspace, user_id, VLESS_RAW_ID, ca_crt, mihomo, work_dir,
                                       timeout=6.0 if negative else 10.0,
                                       retries=0 if negative else POSITIVE_RETRIES)

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all(traffic(before, bob['id'], 'bob-before')), 'bob_passes_before')
        pid = _xray_pid()
        payload = dict(version=1, workspaceId=WORKSPACE, panelId=PANEL_ID, resources=meta['vless_specs'],
                       users=[alice, dict(bob, enabled=False), dict(id=carol['id'], enabled=True)],
                       revokedUsers=[bob['id']])
        plan = ctx.rpc(dict(version=1, action='vless_plan', id=PANEL_ID, payload=json.dumps(payload)))
        ctx.check(plan.get('code') == 'ok', 'vless_plan_ok')
        job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='vless_apply',
                                   count=len(payload['resources']) + 2, interval=1, payload=json.dumps(payload),
                                   fingerprint=plan['vlessPlan']['fingerprint']))
        ctx.check(job['status'] == 'succeeded', 'revoke_and_add_applied')
        ctx.check(_xray_pid() == pid, 'xray_not_restarted')
        observed = ctx.rpc(dict(version=1, action='vless_state', id=PANEL_ID))['vlessState']
        ctx.check(len(observed) == 3 and all(r['confirmed'] for r in observed), 'vless_state_confirmed')
        after = dict(before, users=COMPILER_USERS + [dict(carol, name='Client 2')],
                     servers=dict(before['servers'], fixture=dict(observed=observed)))
        ctx.check(not any(traffic(before, bob['id'], 'bob-after', negative=True)), 'revoked_client_refused')
        ctx.check(all(traffic(after, alice['id'], 'alice-after')), 'kept_client_passes')
        ctx.check(all(traffic(after, carol['id'], 'carol-after')), 'added_client_passes')


def _tt_payload(users, revoked=()):
    payload = dict(version=1, protocol='tt', workspaceId=WORKSPACE, panelId=WORKSPACE, resources=[_tt_spec()],
                   users=[dict(id=u['id'], login=u['login'], enabled=u['enabled']) for u in users])
    if revoked:
        payload['revokedUsers'] = list(revoked)
    return payload


def _tt_apply(ctx, payload, label):
    plan = ctx.rpc(dict(version=1, action='tt_plan', id=WORKSPACE, payload=json.dumps(payload)))
    ctx.check(plan.get('code') == 'ok', label + '_plan_ok')
    if plan.get('code') != 'ok':
        return
    job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='tt_apply',
                               count=3, interval=1, payload=json.dumps(payload), fingerprint=plan['tt']['fingerprint']))
    ctx.check(job['status'] == 'succeeded', label + '_applied')


def _tt_endpoint_version():
    return remote('/usr/local/bin/trusttunnel_endpoint --version', check=False).stdout.decode()


def _install_previous_tt(version_dir):
    """Puts the previous pinned TrustTunnel (1.1.0) back as the active
    TunHub install, exactly as the runner that pinned it recorded it, and
    restarts the endpoint on it: a server the owner has not updated yet."""
    previous = json.loads((lib.ROOT / 'schemas/component-test-releases.json').read_text())['trusttunnelPrevious']
    work = '/var/lib/tunhub-runner/tt-previous'
    remote('rm -rf %s && mkdir -m 700 -p %s/x' % (work, work))
    upload(lib.fixture('tt-previous'), work + '/endpoint.tar.gz', mode='600')
    remote('tar -xzf %s/endpoint.tar.gz -C %s/x' % (work, work))
    python('\n'.join([
        'import json, os, shutil, sys',
        'from pathlib import Path',
        'sys.path.insert(0, %r)' % ('/usr/local/lib/tunhub-runner/' + version_dir),
        'from components import digest, encode, release_hash',
        'release = json.loads(%r)' % json.dumps(previous),
        'root = Path("/usr/local/lib/tunhub-components/trusttunnel")',
        'name = release_hash("trusttunnel", release)',
        'target = root / "versions" / name',
        'target.mkdir(mode=0o755, exist_ok=True)',
        'files = {}',
        'for filename, expected in release["archives"]["endpoint"]["files"].items():',
        '    [source] = list(Path(%r).glob("*/" + filename))' % (work + '/x'),
        '    assert digest(source) == expected, filename',
        '    shutil.copyfile(source, target / filename)',
        '    os.chmod(target / filename, 0o755 if filename in ("trusttunnel_endpoint", "setup_wizard") else 0o644)',
        '    files[filename] = expected',
        'record = dict(component="trusttunnel", version=release["version"], toolsVersion=None, release=name, files=files)',
        '(target / "manifest.json").write_bytes(encode(record))',
        'os.chmod(target / "manifest.json", 0o644)',
        'os.symlink("versions/" + name, root / ".current-previous")',
        'os.replace(root / ".current-previous", root / "current")',
    ]))
    remote('rm -rf %s && systemctl restart tunhub-tt@%s.service' % (work, TT_RES_ID))


def tt_component_update(ctx, vm, mutation=None):
    """A server still on the previous TrustTunnel pin (1.1.0) after the app
    moved to 1.3.1: runner v97 keeps managing its clients there, the plan
    offers the update, and the update keeps the endpoint, its clients and a
    revocation made before it; Mihomo connects on both versions."""
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    version_dir = ctx.bundle['version']  # 'v<N>'
    vm.start(lib.new_overlay('tt-component-update', disk))
    _install_previous_tt(version_dir)
    ctx.check('1.1.0' in _tt_endpoint_version(), 'previous_endpoint_running')
    alice, bob = USERS
    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        before, _, tt_obs, _ = _fetch_live_workspace(ctx, meta)
        ctx.check(len(tt_obs) == 1 and tt_obs[0]['confirmed'], 'tt_confirmed_on_previous')
        for index in (0, 1):
            tcp, udp = _check_traffic(ctx, before, TT_RES_ID, 'tt-previous', user_index=index)
            ctx.check(tcp and udp, 'tt_traffic_on_previous_u%d' % index)
        # Managing clients does not wait for the update.
        _tt_apply(ctx, _tt_payload([alice, dict(bob, enabled=False)], revoked=[bob['id']]), 'revoke_on_previous')
        ctx.check(not any(_check_traffic(ctx, before, TT_RES_ID, 'tt-previous-revoked', user_index=1,
                                         timeout=6.0, retries=0)), 'revoked_refused_on_previous')
        plan = _component_plan(version_dir, 'trusttunnel')
        ctx.check(plan['state'] == 'update' and plan['installedVersion'] == '1.1.0'
                  and plan['version'] == '1.3.1', 'update_offered')
        unchecked = dict(version=1, action='submit', id=secrets.token_hex(16), kind='component_install',
                         component='trusttunnel', payload='', count=6, interval=1, fingerprint=plan['fingerprint'])
        ctx.check(ctx.rpc(unchecked).get('code') == 'upgrade_checks_required', 'update_needs_device_checks')

        def stage(job_id):
            directory = '/var/lib/tunhub-runner/component-' + job_id
            remote('mkdir -m 700 -p ' + directory)
            upload(lib.fixture('tt-endpoint'), directory + '/endpoint.archive', mode='600')

        update = _checked_install(ctx, meta, 'trusttunnel', '', stage, 'pin')
        ctx.check(update['job']['status'] == 'succeeded' and 'upgrade_awaiting_checks' in lib.codes(update['job']),
                  'updated_to_pin')
        ctx.check(_device_commit(ctx, update, 'pin').get('code') == 'ok', 'device_commit_accepted')
        ctx.check(_end_lease(ctx, update), 'device_lease_ended')
        ctx.check('1.3.1' in _tt_endpoint_version(), 'pinned_endpoint_running')
        ctx.check(_component_plan(version_dir, 'trusttunnel')['state'] == 'current', 'plan_current_after_update')
        after, _, tt_obs, _ = _fetch_live_workspace(ctx, meta)
        ctx.check(len(tt_obs) == 1 and tt_obs[0]['confirmed'], 'tt_confirmed_after_update')
        tcp, udp = _check_traffic(ctx, after, TT_RES_ID, 'tt-updated', user_index=0)
        ctx.check(tcp and udp, 'kept_client_passes_after_update')
        ctx.check(not any(_check_traffic(ctx, before, TT_RES_ID, 'tt-updated-revoked', user_index=1,
                                         timeout=6.0, retries=0)), 'revoked_stays_refused_after_update')
        ctx.check(_tt_probe(_tt_spec()) == ['404', '405'], 'updated_probe_sees_web_server')


# ------------------------------------------------- tt/awg_update_rollback

COMPONENTS = '/usr/local/lib/tunhub-components/'


def _installed_record(component):
    """The manifest of the version the component's `current` pointer names."""
    out = remote('cat %s%s/current/manifest.json' % (COMPONENTS, component), check=False).stdout
    try:
        return json.loads(out)
    except ValueError:
        return {}


def _choice(version, url, data, commit=None):
    """A newer upstream release as the app sends it after choosing a version."""
    import hashlib
    value = dict(version=version, archive=dict(url=url, bytes=len(data), sha256=hashlib.sha256(data).hexdigest()))
    if commit:
        value['commit'] = commit
    return json.dumps(value)


def _tar_gz(files):
    """{path: (bytes, mode)} as a .tar.gz built on the host."""
    import io
    import tarfile
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode='w:gz') as archive:
        for path, (data, mode) in files.items():
            info = tarfile.TarInfo(path)
            info.size, info.mode, info.mtime = len(data), mode, 0
            archive.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def _tt_release(version, body):
    """A TrustTunnel release archive whose endpoint reports `version` and
    otherwise runs the shell `body` (the versions folder of the pin stays)."""
    script = ('#!/bin/sh\nif [ "$1" = --version ]; then echo "trusttunnel_endpoint %s"; exit 0; fi\n%s\n'
              % (version, body)).encode()
    data = _tar_gz({'trusttunnel-v%s-linux-x86_64/trusttunnel_endpoint' % version: (script, 0o755)})
    url = ('https://github.com/TrustTunnel/TrustTunnel/releases/download/v%s/trusttunnel-v%s-linux-x86_64.tar.gz'
           % (version, version))
    return _choice(version, url, data), data


def _awg_release(version, commit, broken):
    """The pinned amneziawg-go source as another upstream commit; `broken`
    makes the daemon exit before it creates the interface (--version works)."""
    import io
    import tarfile
    pinned = json.loads((lib.ROOT / 'schemas/component-releases.json').read_text())['amneziawg']['commit']
    files = {}
    with tarfile.open(str(lib.fixture('awg-source'))) as archive:
        for member in archive.getmembers():
            if not member.isfile():
                continue
            data = archive.extractfile(member).read()
            path = member.name.replace('amneziawg-go-' + pinned, 'amneziawg-go-' + commit, 1)
            if broken and path.endswith('/main.go') and path.count('/') == 1:
                patched = data.replace(b'\n\twarning()\n', b'\n\tos.Exit(1)\n\twarning()\n', 1)
                assert patched != data, 'main.go layout changed'
                data = patched
            files[path] = (data, member.mode)
    data = _tar_gz(files)
    return _choice(version, 'https://codeload.github.com/amnezia-vpn/amneziawg-go/tar.gz/' + commit, data, commit), data


# The device's network as the app reports it with its checks (64 hex).
DEVICE_NETWORK = 'a1' * 32
PROTOCOL = {'trusttunnel': ('tt', TT_RES_ID, 'tt_spec'), 'amneziawg': ('awg', AWG_RES_ID, 'awg_spec')}


def _device_lease(ctx, meta, component):
    """A diagnostic lease on the component's resource, as the app opens it,
    and the workspace the device compiles for it: (lease, workspace)."""
    protocol, resource, spec_key = PROTOCOL[component]
    spec = meta[spec_key]
    lease = secrets.token_hex(16)
    response = ctx.rpc(dict(version=1, action='probe_begin', id=lease, payload=json.dumps(
        dict(protocol=protocol, resource=resource, workspace=WORKSPACE, spec=spec))))
    if response.get('code') != 'ok':
        raise AssertionError('probe_begin: ' + str(response.get('code')))
    access = response['connectionProbe']
    workspace = dict(version=3, id=WORKSPACE, users=[dict(access['user'], name='Diagnostic')], inbounds=[],
                     awgInterfaces=[dict(serverId='fixture', spec=spec)] if protocol == 'awg' else [],
                     ttEndpoints=[dict(serverId='fixture', spec=spec)] if protocol == 'tt' else [],
                     servers={protocol + '/fixture': dict(observed=[access['observation']])}, profiles={})
    return lease, workspace


def _device_traffic(ctx, update, label, timeout=10.0, retries=POSITIVE_RETRIES):
    """(tcp, udp) through the lease, as the device checks it."""
    work_dir = ctx.run_dir / ('mihomo-' + ctx.name) / label
    return lib.check_proxy_traffic(update['workspace'], update['lease'], update['resource'],
                                   lib.BASE / 'protocols-tls/ca.crt', lib.fixture('mihomo'), work_dir,
                                   timeout=timeout, retries=retries)


def _checked_install(ctx, meta, component, choice, stage, label, timeout=600, submit=True):
    """The app's checked update of a TrustTunnel/AmneziaWG install: a lease
    and its baseline, then the plan (the lease changes the configuration
    the plan pins), then the job with the device's checks. Returns the
    update (with `job`; without `submit` only the `request` to send)."""
    import hashlib
    lease, workspace = _device_lease(ctx, meta, component)
    update = dict(lease=lease, workspace=workspace, resource=PROTOCOL[component][1], key=secrets.token_hex(32),
                  id=secrets.token_hex(16))
    tcp, udp = _device_traffic(ctx, update, label + '-baseline')
    ctx.check(tcp and udp, label + '_device_baseline_passes')
    value = dict(json.loads(choice) if choice else {}, deviceCheck=dict(
        leases=[lease], baseline=[dict(lease=lease, tcp=tcp, udp=udp)], network=DEVICE_NETWORK,
        keyHash=hashlib.sha256(update['key'].encode()).hexdigest()))
    plan = _component_plan(ctx.bundle['version'], component, choice)
    stage(update['id'])
    update['request'] = dict(version=1, action='submit', id=update['id'], kind='component_install', component=component,
                             payload=json.dumps(value), count=6, interval=1, fingerprint=plan['fingerprint'])
    if submit:
        update['job'] = ctx.rpc.run_job(update['request'], timeout=timeout)
    return update


def _device_commit(ctx, update, label):
    """The device's checks after the switch, sent as the commit: the response."""
    tcp, udp = _device_traffic(ctx, update, label + '-after')
    if not (tcp or udp):
        return dict(code='device_check_failed')  # The app aborts instead: no result to send.
    body = dict(key=update['key'], network=DEVICE_NETWORK, checks=[dict(lease=update['lease'], tcp=tcp, udp=udp)])
    return ctx.rpc(dict(version=1, action='component_upgrade_commit', id=update['id'], payload=json.dumps(body)))


def _end_lease(ctx, update):
    """probe_end as the app sends it after the update: the access is gone again."""
    ended = ctx.rpc(dict(version=1, action='probe_end', id=update['lease']))
    return ended.get('connectionProbe') == dict(closed=True, stable=True)


def _confirmed_workspace(ctx, meta, protocol, wait=20):
    """The live workspace once the protocol's only resource is confirmed
    again (a restarted service binds a moment later); None if it never is."""
    for _ in range(wait):
        ws, _, tt_obs, awg_obs = _fetch_live_workspace(ctx, meta)
        observed = tt_obs if protocol == 'tt' else awg_obs
        if len(observed) == 1 and observed[0]['confirmed']:
            return ws
        time.sleep(1)
    return None


def _rolled_back(job):
    """Failed at the step-5 check and returned to the previous version."""
    events = lib.codes(job)
    return (job['status'] == 'failed' and 'upgrade_rolled_back' in events
            and ('component_check_failed' in events or 'upgrade_connectivity_failed' in events))


def tt_update_rollback(ctx, vm, mutation=None):
    """A chosen TrustTunnel release whose endpoint never serves: the
    installer's own check after the switch fails, the previous version is
    back and carries traffic, and the update stays offered. The same while
    the server reboots between the switch and that check."""
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('tt-update-rollback', disk))
    pinned = _installed_record('trusttunnel')
    ctx.check(pinned.get('version') == json.loads((lib.ROOT / 'schemas/component-releases.json').read_text())
              ['trusttunnel']['version'], 'pinned_version_installed')
    choice, data = _tt_release('1.3.2', 'exit 1')

    def stage(job_id):
        directory = '/var/lib/tunhub-runner/component-' + job_id
        remote('mkdir -m 700 -p ' + directory)
        upload(data, directory + '/endpoint.archive', mode='600')

    def tt_config():
        return remote('sha256sum /etc/tunhub-components/trusttunnel/*/* | sort', check=False).stdout

    def all_pass(tag):
        ws = _confirmed_workspace(ctx, meta, 'tt')
        return ws is not None and all(all(_check_traffic(ctx, ws, TT_RES_ID, tag, user_index=i)) for i in (0, 1))

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all_pass('tt-before'), 'tt_passes_before')
        plan = _component_plan(ctx.bundle['version'], 'trusttunnel', choice)
        ctx.check(plan['state'] == 'update' and plan['version'] == '1.3.2'
                  and plan['activeUnits'] == ['tunhub-tt@%s.service' % TT_RES_ID], 'broken_update_offered')
        config = tt_config()

        # (a) Broken release: rolled back by the job itself, before any window.
        update = _checked_install(ctx, meta, 'trusttunnel', choice, stage, 'broken')
        ctx.check(_rolled_back(update['job']) and 'upgrade_awaiting_checks' not in lib.codes(update['job']),
                  'broken_update_rolled_back')
        ctx.check(_end_lease(ctx, update), 'device_lease_ended')
        ctx.check(_installed_record('trusttunnel') == pinned and pinned['version'] in _tt_endpoint_version(),
                  'previous_version_restored')
        ctx.check(bool(config) and tt_config() == config,
                  'configuration_unchanged_by_rollback')
        ctx.check(active('tunhub-tt@' + TT_RES_ID), 'endpoint_active_after_rollback')
        ctx.check(all_pass('tt-after-rollback'), 'tt_passes_after_rollback')
        plan = _component_plan(ctx.bundle['version'], 'trusttunnel', choice)
        ctx.check(plan['state'] == 'update' and plan['installedVersion'] == pinned['version'],
                  'update_still_offered_after_rollback')
        ctx.check(_component_plan(ctx.bundle['version'], 'trusttunnel')['state'] == 'current', 'pin_current_after_rollback')

        # (b) Reboot after the switch, before the check: the job resumes and rolls back.
        update = _checked_install(ctx, meta, 'trusttunnel', choice, stage, 'reboot', submit=False)
        job_id = update['id']
        remote('systemctl stop tunhub-runner')
        reached = json.loads(python('\n'.join([
            'import json, sys',
            'sys.path.insert(0, %r)' % ('/usr/local/lib/tunhub-runner/' + ctx.bundle['version']),
            'from runner import Store, STATE',
            'store = Store(STATE)',
            'req = json.loads(%r)' % json.dumps(update['request']),
            'assert store.request(req)["code"] == "ok"',
            'for _ in range(40):',
            '    if store.db.execute("SELECT checkpoint FROM jobs WHERE id=?", (req["id"],)).fetchone()[0] >= 5: break',
            '    store.tick()',
            'row = store.db.execute("SELECT checkpoint, status FROM jobs WHERE id=?", (req["id"],)).fetchone()',
            'print(json.dumps(dict(checkpoint=row[0], status=row[1])))',
            'store.close()',
        ])).stdout)
        ctx.check(reached == dict(checkpoint=5, status='running')
                  and _installed_record('trusttunnel').get('version') == '1.3.2', 'switched_before_reboot')
        if mutation == 'break_previous_version':
            # After the plan checked its files: the version to return to does not start either.
            remote("printf '#!/bin/sh\\nexit 1\\n' > /root/endpoint && chmod 755 /root/endpoint && "
                   "mv /root/endpoint %strusttunnel/versions/%s/trusttunnel_endpoint" % (COMPONENTS, pinned['release']))
        previous_boot = lib.boot_id()
        try:
            remote('systemctl reboot', check=False, timeout=15)
        except subprocess.TimeoutExpired:
            pass
        vm.wait_boot(previous_boot, timeout=240)
        job = ctx.rpc.wait_job(job_id, timeout=240)
        ctx.check(_rolled_back(job) and 'recovered' in lib.codes(job), 'reboot_resumes_and_rolls_back')
        ctx.check(_end_lease(ctx, update), 'device_lease_ended_after_reboot')
        ctx.check(_installed_record('trusttunnel') == pinned, 'previous_version_restored_after_reboot')
        ctx.check(all_pass('tt-after-reboot'), 'tt_passes_after_reboot_rollback')


def awg_update_rollback(ctx, vm, mutation=None):
    """A chosen AmneziaWG release whose daemon never starts is rolled back
    by the installer's own check; a working one then updates with real
    traffic for both clients, the same keys and addresses, and both cases
    keep the configuration. Each release is built from source on the VM."""
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('awg-update-rollback', disk))
    pinned = _installed_record('amneziawg')
    ctx.check(pinned.get('version') == json.loads((lib.ROOT / 'schemas/component-releases.json').read_text())
              ['amneziawg']['version'], 'pinned_version_installed')
    units = [line.split()[0] for line in remote("systemctl list-units --state=active --no-legend "
                                                "'tunhub-awg@*.service'").stdout.decode().splitlines() if line.strip()]
    ctx.check(len(units) == 1, 'one_interface_active')
    unit = units[0]

    def stage_with(data):
        return lambda job_id: _stage_awg_build(job_id, data)

    def all_pass(tag, timeout=10.0, retries=POSITIVE_RETRIES):
        ws = _confirmed_workspace(ctx, meta, 'awg')
        return ws is not None and all(all(_check_traffic(ctx, ws, AWG_RES_ID, tag, user_index=i,
                                                         timeout=timeout, retries=retries)) for i in (0, 1))

    def awg_config():
        return remote('sha256sum /etc/tunhub-components/amneziawg/*.conf | sort', check=False).stdout

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all_pass('awg-before'), 'awg_passes_before')
        config = awg_config()
        keys_before = ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState']

        # (a) Broken release: rolled back by the job itself.
        choice, data = _awg_release('3.1.20260901', '1' * 40, broken=True)
        plan = _component_plan(ctx.bundle['version'], 'amneziawg', choice)
        ctx.check(plan['state'] == 'update' and plan['activeUnits'] == [unit], 'broken_update_offered')
        update = _checked_install(ctx, meta, 'amneziawg', choice, stage_with(data), 'broken', timeout=900)
        ctx.check(_rolled_back(update['job']) and 'upgrade_awaiting_checks' not in lib.codes(update['job']),
                  'broken_update_rolled_back')
        ctx.check(_end_lease(ctx, update), 'device_lease_ended')
        ctx.check(_installed_record('amneziawg') == pinned
                  and pinned['version'] in remote('/usr/local/bin/amneziawg-go --version', check=False).stdout.decode(),
                  'previous_version_restored')
        ctx.check(bool(config) and awg_config() == config, 'configuration_unchanged_by_rollback')
        ctx.check(active(unit), 'interface_active_after_rollback')
        ctx.check(all_pass('awg-after-rollback'), 'awg_passes_after_rollback')
        ctx.check(_component_plan(ctx.bundle['version'], 'amneziawg', choice)['state'] == 'update',
                  'update_still_offered_after_rollback')

        # (b) Working release: updated, same clients, real traffic. As the
        # app does it: component_prepare builds the release before the
        # leases open, and the checked install takes the prepared programs.
        choice, data = _awg_release('3.1.20260902', '2' * 40, broken=False)

        def prepare(stage):
            job_id = secrets.token_hex(16)
            stage(job_id)
            return ctx.rpc.run_job(dict(version=1, action='submit', id=job_id, kind='component_prepare',
                                        component='amneziawg', payload=choice, count=3, interval=1), timeout=1500)

        prepared = prepare(lambda job_id: _stage_awg_build(job_id, data, 'component-prepare-'))
        ctx.check(prepared['status'] == 'succeeded' and 'component_built' in lib.codes(prepared), 'release_prepared')
        cache = STATE_DIR + 'component-cache/amneziawg/'
        ctx.check(remote('ls %s' % cache, check=False).stdout.split() != [], 'prepared_release_cached')
        ctx.check(_installed_record('amneziawg') == pinned and active(unit), 'prepare_changes_nothing')
        again = prepare(lambda job_id: None)
        ctx.check(again['status'] == 'succeeded' and 'component_downloaded' not in lib.codes(again),
                  'prepared_release_reused')
        # Nothing staged: the VM has no route to the release hosts, so only
        # the prepared copy lets the install pass, and it builds nothing.
        update = _checked_install(ctx, meta, 'amneziawg', choice, lambda job_id: None, 'good', timeout=900)
        ctx.check(update['job']['status'] == 'succeeded' and 'upgrade_awaiting_checks' in lib.codes(update['job']),
                  'good_update_awaits_device_checks')
        ctx.check(remote('test ! -e %scomponent-%s/go-path' % (STATE_DIR, update['id']), check=False).returncode == 0,
                  'install_built_nothing')
        ctx.check(remote('ls %s' % cache, check=False).stdout.split() != [], 'prepared_release_kept_while_window_open')
        ctx.check(_device_commit(ctx, update, 'good').get('code') == 'ok', 'device_commit_accepted')
        ctx.check('upgrade_confirmed' in lib.codes(ctx.rpc.status(update['id'])['jobs'][0]), 'update_confirmed')
        ctx.check(_end_lease(ctx, update), 'device_lease_ended_after_update')
        record = _installed_record('amneziawg')
        ctx.check(record.get('version') == '3.1.20260902' and '3.1.20260902' in remote(
            '/usr/local/bin/amneziawg-go --version', check=False).stdout.decode(), 'updated_version_running')
        ctx.check(remote('test -d %samneziawg/versions/%s' % (COMPONENTS, pinned['release']), check=False).returncode == 0,
                  'previous_version_kept_for_rollback')
        ctx.check(awg_config() == config, 'configuration_unchanged_by_update')
        state = ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState']
        ctx.check([c['privateKey'] for c in state[0]['clients']] == [c['privateKey'] for c in keys_before[0]['clients']]
                  and state[0]['confirmed'], 'clients_kept_by_update')
        if mutation == 'drop_awg_port_after_update':
            remote('iptables -I INPUT 1 -p udp --dport %d -j DROP' % meta['awg_spec']['port'])
        ctx.check(all_pass('awg-after-update', timeout=6.0 if mutation else 10.0,
                           retries=0 if mutation else POSITIVE_RETRIES), 'awg_passes_after_update')
        ctx.check(_component_plan(ctx.bundle['version'], 'amneziawg', choice)['state'] == 'current',
                  'chosen_version_current_after_update')
        # The runner sweeps at start (then every 15 minutes): the installed
        # release, with no window left open, no longer needs its copy.
        remote('systemctl restart tunhub-runner')
        swept = False
        for _ in range(30):
            swept = remote('ls %s' % cache, check=False).stdout.split() == []
            if swept:
                break
            time.sleep(1)
        ctx.check(swept, 'prepared_release_swept_after_update')


# ------------------------------------------------- tt/awg_update_window


def _pointer(component):
    """What the component's `current` link names right now."""
    return remote('readlink %s%s/current' % (COMPONENTS, component), check=False).stdout.decode().strip()


def _window(job_id):
    """The confirmation window record of a checked update ({} without one)."""
    out = remote('cat %supgrade-%s/deadman.json' % (STATE_DIR, job_id), check=False).stdout
    try:
        return json.loads(out)
    except ValueError:
        return {}


def _window_timer(job_id):
    return 'tunhub-upgrade-deadman-%s.timer' % job_id


def _window_opened(update, component, version):
    """The job passed its own checks after the switch and now waits for the
    device: the new version is the current one and the window's timer runs."""
    info = _window(update['id'])
    return (update['job']['status'] == 'succeeded' and 'upgrade_awaiting_checks' in lib.codes(update['job'])
            and _installed_record(component).get('version') == version
            and info.get('checked') is True and not info.get('confirmed') and not info.get('rolledBack')
            and active(_window_timer(update['id'])))


def _device_abort(ctx, update):
    """The device gives up, as the app does when its check after the switch fails."""
    return ctx.rpc(dict(version=1, action='component_upgrade_abort', id=update['id'],
                        payload=json.dumps(dict(key=update['key']))))


def _await_window_end(job_id, timeout):
    """The window record once its rollback ended either way (read from disk:
    the runner may be stopped), or as it is after `timeout` seconds."""
    deadline = time.monotonic() + timeout
    while True:
        info = _window(job_id)
        if info.get('rolledBack') or info.get('rollbackFailed') or time.monotonic() >= deadline:
            return info
        time.sleep(2)


def _settled_job(ctx, job_id, wait=20):
    """The job once the window's rollback recorded its outcome."""
    job = {}
    for _ in range(wait):
        job = (ctx.rpc.status(job_id).get('jobs') or [{}])[0]
        if job.get('status') not in (None, 'succeeded'):
            break
        time.sleep(1)
    return job


def _window_rolled_back(job):
    """The window ended without a commit and returned to the previous version."""
    events = lib.codes(job)
    return (job.get('status') == 'failed' and 'upgrade_awaiting_checks' in events and 'upgrade_rolled_back' in events
            and 'upgrade_confirmed' not in events and 'upgrade_rollback_failed' not in events)


def _program_links(pinned):
    """Where the links of the release's programs in /usr/local/bin lead."""
    return remote('for f in %s; do test -L /usr/local/bin/$f && readlink -f /usr/local/bin/$f; done'
                  % ' '.join(sorted(pinned['files'])), check=False).stdout.decode().split()


def _nothing_switched(component, pinned, job_id, programs):
    """Nothing of the update is public any more: the pointer, the installed
    record and every program link (`programs`: as they were before the
    update) name the previous version, no half-made pointer or staging
    directory is left, the job's target is gone and its window is closed
    with no timer."""
    root = COMPONENTS + component
    release = 'versions/' + pinned['release']
    links = _program_links(pinned)
    left = remote("find %s -maxdepth 2 -name '.*' | wc -l; test -e %scomponent-%s/target.json; echo $?"
                  % (root, STATE_DIR, job_id), check=False).stdout.decode().split()
    info = _window(job_id)
    return (_pointer(component) == release and _installed_record(component) == pinned
            and bool(links) and links == programs
            and all(link.startswith('%s/%s/' % (root, release)) for link in links)
            and left == ['0', '1'] and info.get('rolledBack') is True and not info.get('confirmed')
            and not info.get('rollingBack') and not active(_window_timer(job_id)))


def _break_previous(component, pinned, program):
    """After the plan checked its files: the version to return to no longer starts."""
    remote("printf '#!/bin/sh\\nexit 1\\n' > /root/broken && chmod 755 /root/broken && "
           "mv /root/broken %s%s/versions/%s/%s" % (COMPONENTS, component, pinned['release'], program))


def _expire_without_runner(ctx, update, component, mutation):
    """The runner stops inside the window and stays down: the window's own
    systemd timer, unchanged, ends it at its deadline. Returns the window
    record and the pointer as they are while the runner is still stopped."""
    left = _window(update['id']).get('deadline', 0) - float(remote('date +%s.%N').stdout.decode())
    ctx.check(60 < left <= 300, 'window_deadline_within_limit')
    remote('systemctl stop tunhub-runner')
    if mutation == 'stop_window_timer':
        remote('systemctl stop ' + _window_timer(update['id']))
    info = _await_window_end(update['id'], left + 60)
    return info, _pointer(component), active('tunhub-runner')


def _drop(rule, table='filter'):
    """An iptables DROP rule as (insert, delete) commands."""
    return ('iptables -t %s -I %s -j DROP' % (table, rule.replace(' ', ' 1 ', 1)),
            'iptables -t %s -D %s -j DROP' % (table, rule))


def tt_update_window(ctx, vm, mutation=None):
    """A chosen TrustTunnel release that starts and passes the installer's
    own checks, so only the device decides in the confirmation window: its
    failed check (abort), worse results (refused commit), a reboot inside
    the window and a silent device with the runner stopped (the window's
    timer) all return to the previous version; a late commit is refused."""
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('tt-update-window', disk))
    pinned = _installed_record('trusttunnel')
    ctx.check(pinned.get('version') == json.loads((lib.ROOT / 'schemas/component-releases.json').read_text())
              ['trusttunnel']['version'] and _pointer('trusttunnel') == 'versions/' + pinned['release'],
              'pinned_version_installed')
    programs = _program_links(pinned)
    ctx.check(bool(programs), 'program_links_read')
    unit = 'tunhub-tt@%s.service' % TT_RES_ID
    port = meta['tt_spec']['port']
    # Reports 1.3.2 and serves exactly like the pinned endpoint.
    choice, data = _tt_release('1.3.2', 'exec %strusttunnel/versions/%s/trusttunnel_endpoint "$@"'
                               % (COMPONENTS, pinned['release']))

    def stage(job_id, before_submit=''):
        directory = STATE_DIR + 'component-' + job_id
        remote('mkdir -m 700 -p ' + directory)
        upload(data, directory + '/endpoint.archive', mode='600')
        if before_submit:
            remote(before_submit)

    def tt_config():
        return remote('sha256sum /etc/tunhub-components/trusttunnel/*/* | sort', check=False).stdout

    def all_pass(tag):
        ws = _confirmed_workspace(ctx, meta, 'tt')
        return ws is not None and all(all(_check_traffic(ctx, ws, TT_RES_ID, tag, user_index=i)) for i in (0, 1))

    def restored(tag, update):
        """The state every ended window must leave, read from the server."""
        ctx.check(_nothing_switched('trusttunnel', pinned, update['id'], programs), tag + '_nothing_left_switched')
        ctx.check(pinned['version'] in _tt_endpoint_version() and active(unit), tag + '_previous_endpoint_running')
        ctx.check(_end_lease(ctx, update), tag + '_device_lease_ended')
        ctx.check(tt_config() == config, tag + '_configuration_unchanged')
        ctx.check(all_pass('tt-after-' + tag), tag + '_tt_passes_after_rollback')
        ctx.check(_component_plan(ctx.bundle['version'], 'trusttunnel', choice)['state'] == 'update',
                  tag + '_update_still_offered')

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all_pass('tt-before'), 'tt_passes_before')
        config = tt_config()
        ctx.check(bool(config), 'configuration_read')

        # (a) A fault only the device sees: the endpoint answers on the server
        # itself (the installer's TLS probe), not from outside.
        block, unblock = _drop('INPUT ! -i lo -p tcp --dport %d' % port)
        try:
            update = _checked_install(ctx, meta, 'trusttunnel', choice, lambda job_id: stage(job_id, block), 'abort')
            ctx.check(_window_opened(update, 'trusttunnel', '1.3.2') and '1.3.2' in _tt_endpoint_version(),
                      'server_checks_pass_with_device_fault')
            ctx.check(not any(_device_traffic(ctx, update, 'abort-after', timeout=5.0, retries=0)),
                      'fault_visible_to_device')
            if mutation == 'break_previous_before_abort':
                _break_previous('trusttunnel', pinned, 'trusttunnel_endpoint')
            ctx.check(_device_abort(ctx, update).get('code') == 'ok', 'device_abort_accepted')
            _await_window_end(update['id'], 90)
            ctx.check(_window_rolled_back(_settled_job(ctx, update['id'])), 'device_abort_rolls_back')
        finally:
            remote(unblock, check=False)
        restored('abort', update)

        # (b) The device still connects, but worse than before: UDP through
        # the endpoint is gone (the server's own probe is a TLS handshake).
        block, unblock = _drop('OUTPUT -p udp -d 10.0.2.2 --dport 29881')
        if mutation == 'keep_udp_for_worse_commit':
            block = ''
        try:
            update = _checked_install(ctx, meta, 'trusttunnel', choice, lambda job_id: stage(job_id, block), 'worse')
            ctx.check(_window_opened(update, 'trusttunnel', '1.3.2'), 'worse_window_opened')
            ctx.check(_device_commit(ctx, update, 'worse').get('code') == 'upgrade_checks_failed',
                      'worse_commit_refused')
            _await_window_end(update['id'], 90)
            ctx.check(_window_rolled_back(_settled_job(ctx, update['id'])), 'worse_commit_rolls_back')
        finally:
            remote(unblock, check=False)
        restored('worse', update)

        # (c) A reboot inside the window takes its timer with it: the runner
        # arms it again for the time that is left. The deadline is moved up
        # here (the record only), so the scenario does not wait five minutes.
        update = _checked_install(ctx, meta, 'trusttunnel', choice, stage, 'reboot')
        ctx.check(_window_opened(update, 'trusttunnel', '1.3.2'), 'reboot_window_opened')
        python('\n'.join([
            'import json, os, time',
            'path = %r' % (STATE_DIR + 'upgrade-' + update['id'] + '/deadman.json'),
            'info = json.load(open(path))',
            'info["deadline"] = time.time() + 150',
            'open(path + ".new", "w").write(json.dumps(info))',
            'os.chmod(path + ".new", 0o600)',
            'os.replace(path + ".new", path)',
        ]))
        if mutation == 'no_runner_after_reboot':
            remote('systemctl disable tunhub-runner')
        previous_boot = lib.boot_id()
        try:
            remote('systemctl reboot', check=False, timeout=15)
        except subprocess.TimeoutExpired:
            pass
        vm.wait_boot(previous_boot, timeout=240)
        for _ in range(30):
            if active('tunhub-runner') and active(_window_timer(update['id'])):
                break
            time.sleep(1)
        left = _window(update['id']).get('deadline', 0) - float(remote('date +%s.%N').stdout.decode())
        ctx.check(left > 0 and active(_window_timer(update['id'])) and not _window(update['id']).get('rolledBack')
                  and _installed_record('trusttunnel').get('version') == '1.3.2' and active(unit),
                  'window_survives_reboot')
        _await_window_end(update['id'], left + 60)
        ctx.check(_window_rolled_back(_settled_job(ctx, update['id'])), 'reboot_window_rolls_back')
        restored('reboot', update)
        # (d) No answer from the device and no runner: the window's timer.
        update = _checked_install(ctx, meta, 'trusttunnel', choice, stage, 'deadline')
        ctx.check(_window_opened(update, 'trusttunnel', '1.3.2'), 'deadline_window_opened')
        info, pointer, runner = _expire_without_runner(ctx, update, 'trusttunnel', mutation)
        try:
            ctx.check(info.get('rolledBack') is True and pointer == 'versions/' + pinned['release'] and not runner,
                      'timer_rolls_back_without_runner')
        finally:
            remote('systemctl start tunhub-runner')
        ctx.check(active('tunhub-runner'), 'runner_restarted')
        ctx.check(_device_commit(ctx, update, 'deadline-late').get('code') == 'upgrade_rolled_back',
                  'late_commit_refused')
        ctx.check(_window_rolled_back(_settled_job(ctx, update['id'])), 'deadline_job_rolled_back')
        restored('deadline', update)

        ctx.check(_component_plan(ctx.bundle['version'], 'trusttunnel')['state'] == 'current', 'pin_current_at_the_end')


def awg_update_window(ctx, vm, mutation=None):
    """A chosen AmneziaWG release that works on the server (built there
    from the pinned source under another commit) while the device decides:
    its failed check aborts the window, and with the runner stopped the
    window's timer ends it; both return to the previous version with the
    same keys and configuration, and a late commit is refused."""
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('awg-update-window', disk))
    pinned = _installed_record('amneziawg')
    ctx.check(pinned.get('version') == json.loads((lib.ROOT / 'schemas/component-releases.json').read_text())
              ['amneziawg']['version'] and _pointer('amneziawg') == 'versions/' + pinned['release'],
              'pinned_version_installed')
    programs = _program_links(pinned)
    ctx.check(len(programs) >= 3, 'program_links_read')
    units = [line.split()[0] for line in remote("systemctl list-units --state=active --no-legend "
                                                "'tunhub-awg@*.service'").stdout.decode().splitlines() if line.strip()]
    ctx.check(len(units) == 1, 'one_interface_active')
    unit = units[0]
    version = '3.1.20260903'
    choice, data = _awg_release(version, '3' * 40, broken=False)

    def stage(job_id, before_submit=''):
        _stage_awg_build(job_id, data)
        if before_submit:
            remote(before_submit)

    def awg_version():
        return remote('/usr/local/bin/amneziawg-go --version', check=False).stdout.decode()

    def awg_config():
        return remote('sha256sum /etc/tunhub-components/amneziawg/*.conf | sort', check=False).stdout

    def keys():
        state = ctx.rpc(dict(version=1, action='awg_state', id=WORKSPACE))['awgState']
        return [c['privateKey'] for c in state[0]['clients']]

    def all_pass(tag):
        ws = _confirmed_workspace(ctx, meta, 'awg')
        return ws is not None and all(all(_check_traffic(ctx, ws, AWG_RES_ID, tag, user_index=i)) for i in (0, 1))

    def restored(tag, update):
        ctx.check(_nothing_switched('amneziawg', pinned, update['id'], programs), tag + '_nothing_left_switched')
        ctx.check(pinned['version'] in awg_version() and active(unit), tag + '_previous_interface_running')
        ctx.check(_end_lease(ctx, update), tag + '_device_lease_ended')
        ctx.check(awg_config() == config, tag + '_configuration_unchanged')
        ctx.check(keys() == clients, tag + '_clients_kept')
        ctx.check(all_pass('awg-after-' + tag), tag + '_awg_passes_after_rollback')
        ctx.check(_component_plan(ctx.bundle['version'], 'amneziawg', choice)['state'] == 'update',
                  tag + '_update_still_offered')

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        ctx.check(all_pass('awg-before'), 'awg_passes_before')
        config, clients = awg_config(), keys()
        ctx.check(bool(config) and len(clients) == 2, 'configuration_read')

        # (a) A fault only the device sees: the interface listens (the
        # installer's probe), its UDP port is closed from outside. In the raw
        # table: the interface's own start puts its ACCEPT first in INPUT.
        block, unblock = _drop('PREROUTING ! -i lo -p udp --dport %d' % meta['awg_spec']['port'], table='raw')
        try:
            update = _checked_install(ctx, meta, 'amneziawg', choice, lambda job_id: stage(job_id, block), 'abort',
                                      timeout=900)
            ctx.check(_window_opened(update, 'amneziawg', version) and version in awg_version(),
                      'server_checks_pass_with_device_fault')
            ctx.check(not any(_device_traffic(ctx, update, 'abort-after', timeout=5.0, retries=0)),
                      'fault_visible_to_device')
            if mutation == 'break_previous_before_abort':
                _break_previous('amneziawg', pinned, 'amneziawg-go')
            ctx.check(_device_abort(ctx, update).get('code') == 'ok', 'device_abort_accepted')
            _await_window_end(update['id'], 120)
            ctx.check(_window_rolled_back(_settled_job(ctx, update['id'])), 'device_abort_rolls_back')
        finally:
            remote(unblock, check=False)
        restored('abort', update)

        # (b) The same release again (built again: a retry after a rollback),
        # then no answer from the device and no runner: the window's timer.
        update = _checked_install(ctx, meta, 'amneziawg', choice, stage, 'deadline', timeout=900)
        ctx.check(_window_opened(update, 'amneziawg', version) and version in awg_version(), 'deadline_window_opened')
        info, pointer, runner = _expire_without_runner(ctx, update, 'amneziawg', mutation)
        try:
            ctx.check(info.get('rolledBack') is True and pointer == 'versions/' + pinned['release'] and not runner,
                      'timer_rolls_back_without_runner')
        finally:
            remote('systemctl start tunhub-runner')
        ctx.check(active('tunhub-runner'), 'runner_restarted')
        ctx.check(_device_commit(ctx, update, 'deadline-late').get('code') == 'upgrade_rolled_back',
                  'late_commit_refused')
        ctx.check(_window_rolled_back(_settled_job(ctx, update['id'])), 'deadline_job_rolled_back')
        restored('deadline', update)


# ---------------------------------------------------------------- xray_cold_start

def _cold_attempt(mihomo, ca_crt, config_path, port, work_dir, timeout):
    """One check as the device makes it: a fresh Mihomo, one TCP request."""
    env = {**os.environ, 'SSL_CERT_FILE': str(ca_crt)}
    log_path = Path(work_dir) / 'mihomo.log'
    started = time.monotonic()
    with log_path.open('wb') as log_file:
        proc = subprocess.Popen([str(mihomo), '-d', str(work_dir), '-f', str(config_path)],
                                stdout=log_file, stderr=log_file, env=env)
        ok, error = False, ''
        try:
            for _ in range(50):
                try:
                    with socket.create_connection(('127.0.0.1', port), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.1)
            begun = time.monotonic()
            try:
                sock, _ = lib._socks5(port, 1, '10.0.2.2', 29880, timeout=timeout)
                with sock:
                    sock.settimeout(max(0.5, timeout - (time.monotonic() - begun)))
                    sock.sendall(b'GET / HTTP/1.0\r\nHost: 10.0.2.2\r\n\r\n')
                    data = b''
                    while b'tunhub-vless-tcp-fixture' not in data:
                        chunk = sock.recv(4096)
                        if not chunk:
                            break
                        data += chunk
                    ok = b'tunhub-vless-tcp-fixture' in data
                    error = '' if ok else 'no_body'
            except (OSError, RuntimeError) as failure:
                error = type(failure).__name__
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
    lines = [l for l in log_path.read_text(errors='replace').splitlines() if 'level=' in l and 'info' not in l]
    return ok, round(time.monotonic() - started, 2), error, (lines[-1][-160:] if lines and not ok else '')


def xray_cold_start(ctx, vm, mutation=None):
    """Measurement, not a gate: how long after a restart of x-ui each VLESS
    inbound carries traffic again for a device-like check (fresh Mihomo, one
    4 s TCP request), with a fast REALITY target and with a target that is
    unreachable for the first seconds. XHTTP/TLS is the control (no REALITY)."""
    import threading
    disk = _ensure_protocols_disk(ctx, vm)
    meta = _load_meta()
    vm.start(lib.new_overlay('xray-cold-start', disk))
    ws, _, _, _ = _fetch_live_workspace(ctx, meta)
    ca_crt = lib.BASE / 'protocols-tls/ca.crt'
    mihomo = lib.fixture('mihomo')
    inbounds = [('raw_reality', VLESS_RAW_ID), ('xhttp_reality', VLESS_XHTTP_REALITY_ID), ('xhttp_tls', VLESS_XHTTP_TLS_ID)]
    configs = {}
    for label, rid in inbounds:
        work_dir = ctx.run_dir / 'cold' / label
        port, path = lib.compile_mihomo_config(ws, USERS[0]['id'], rid, ca_crt, work_dir)
        path.write_text(path.read_text().replace('log-level: silent', 'log-level: debug'))
        configs[label] = (port, path, work_dir)
    timeout = float(os.environ.get('TUNHUB_COLD_TIMEOUT', '4'))
    results = {}

    def xray_pids():
        # [b] keeps pgrep from matching its own command line.
        out = remote('pgrep -f "[b]in/xray-linux" || true', check=False).stdout.decode().split()
        return sorted(out)

    def server_ready(seconds):
        """The runner's own readiness probe (upgrade_probe.probe_vless, the
        signal that opens the device window) until all targets pass, its
        HTTPS fetch replaced by the host echo: the VM has no internet."""
        out = python(f'''import json, socket, struct, sys, time
sys.path.insert(0, '/usr/local/lib/tunhub-runner/{meta["runner_version"]}')
import upgrade_probe as u
def fetch(port, timeout):
    with socket.create_connection(('127.0.0.1', port), timeout=timeout) as raw:
        raw.settimeout(timeout)
        raw.sendall(b'\\x05\\x01\\x00'); raw.recv(2)
        raw.sendall(b'\\x05\\x01\\x00\\x01' + socket.inet_aton('10.0.2.2') + struct.pack('>H', 29880)); raw.recv(10)
        raw.sendall(b'GET / HTTP/1.0\\r\\nHost: 10.0.2.2\\r\\n\\r\\n')
        return b'tunhub-vless-tcp-fixture' in raw.recv(4096)
u._socks_https = fetch
start = time.monotonic()
while time.monotonic() - start < {seconds}:
    r = u.probe_vless(deadline=time.monotonic() + 12)
    if r and all(r.values()):
        break
    time.sleep(1)
print(json.dumps(dict(ready=round(time.monotonic() - start, 1), probes=r)))
''', timeout=seconds + 60).stdout.decode()
        return json.loads(out.strip().splitlines()[-1])

    def measure(condition, seconds, before_restart=None, after_restart=None):
        for label in configs:
            port, path, work_dir = configs[label]
            ok = _cold_attempt(mihomo, ca_crt, path, port, work_dir, 10)[0]
            ctx.check(ok, '%s_%s_warm' % (condition, label))
        if before_restart:
            before_restart()
        remote('systemctl restart x-ui')
        zero = time.monotonic()
        if after_restart:
            threading.Thread(target=after_restart, daemon=True).start()
        attempts = {label: [] for label in configs}
        pids = []

        def run(label):
            port, path, work_dir = configs[label]
            while time.monotonic() - zero < seconds:
                at = round(time.monotonic() - zero, 2)
                ok, took, error, detail = _cold_attempt(mihomo, ca_crt, path, port, work_dir, timeout)
                attempts[label].append(dict(at=at, ok=ok, took=took, error=error, detail=detail))
                time.sleep(1)

        def server_probe():
            attempts['server_probe'] = server_ready(seconds)

        threads = [threading.Thread(target=run, args=(label,)) for label in configs]
        threads.append(threading.Thread(target=server_probe))
        for t in threads:
            t.start()
        while any(t.is_alive() for t in threads):
            pids.append((round(time.monotonic() - zero, 1), xray_pids()))
            time.sleep(1)
        for t in threads:
            t.join()
        changes = [p for i, p in enumerate(pids) if i == 0 or p[1] != pids[i - 1][1]]
        summary = {}
        for label, rows in attempts.items():
            if label == 'server_probe':
                summary[label] = rows
                continue
            first = next((r['at'] for r in rows if r['ok']), None)
            summary[label] = dict(first_ok=first, failed_before=sum(1 for r in rows if not r['ok'] and (first is None or r['at'] < first)),
                                  failed_after=sum(1 for r in rows if not r['ok'] and first is not None and r['at'] > first))
        results[condition] = dict(summary=summary, xray_pids=changes, attempts=attempts)
        print('  %s: %s; xray pid changes %s' % (condition, json.dumps(summary), [(t, len(p)) for t, p in changes]), flush=True)

    drop = 'iptables %s OUTPUT -d 10.0.2.2 -p tcp --dport 29443 -j DROP'
    late = int(os.environ.get('TUNHUB_COLD_LATE', '6'))

    def lift():
        time.sleep(late)
        remote(drop % '-D', check=False)

    with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
        # runner v81 probed a diagnostic client that config.json still named
        # after 3x-ui had removed it (it changes the running Xray only):
        # restart with a lease open, end it, probe without a restart.
        spec = meta['vless_specs'][0]
        lease = secrets.token_hex(16)
        begun = ctx.rpc(dict(version=1, action='probe_begin', id=lease, payload=json.dumps(
            dict(protocol='vless', resource=spec['id'], workspace=WORKSPACE, spec=spec))))
        ctx.check(begun.get('code') == 'ok', 'stale_probe_lease_begun')
        remote('systemctl restart x-ui')
        time.sleep(3)
        ctx.rpc(dict(version=1, action='probe_end', id=lease))
        ctx.check(remote('grep -q ar_probe_%s /usr/local/x-ui/bin/config.json' % lease, check=False).returncode == 0,
                  'stale_probe_client_left_in_config')
        stale = server_ready(30)
        print('  stale config: %s' % json.dumps(stale), flush=True)
        ctx.check(stale['probes'] and all(stale['probes'].values()), 'server_probe_skips_a_removed_client')
        try:
            for run_index in range(int(os.environ.get('TUNHUB_COLD_RUNS', '2'))):
                measure('restart-%d' % run_index, 40)
                measure('target_late_%ds-%d' % (late, run_index), 60,
                        before_restart=lambda: remote(drop % '-I'), after_restart=lift)
        finally:
            remote(drop % '-D', check=False)
    (ctx.run_dir / 'xray-cold-start.json').write_text(json.dumps(results, indent=2) + '\n')


# ---------------------------------------------------------------- ssh_guard (fail2ban)

# What the runner's jail must say (owner decision 2026-12-02 and the values
# chosen on 22.04/24.04/26.04): 5 failures in 10 min ban for 30 min, SSH only.
GUARD_JAIL = dict(enabled='true', port='22', maxretry='5', findtime='600', bantime='1800', backend='systemd',
                  journalmatch='_SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session',
                  banaction='nftables-multiport', ignoreip='127.0.0.1/8 ::1')
GUARD_MUTATION_JAIL = '/etc/fail2ban/jail.d/zz-regression-mutation.local'
GUARD_LOCK_UNIT = 'regression-dpkg-lock'
# apt hooks that hold every apt-get run of the guard for a while, so a
# scenario can act while its unit runs (the local repository takes ~3 s).
GUARD_SLOW_APT = b'APT::Update::Pre-Invoke {"sleep 20";};\nDPkg::Pre-Invoke {"sleep 20";};\n'
# The attacker: a network namespace inside the guest. From the host every
# connection arrives from 10.0.2.2, the harness's own address (QEMU user-net).
ATTACKER = r'''
import json, os, socket, subprocess, sys
NS = 'f2b-attacker'
SERVER = '198.18.0.1'
def sh(*argv):
    subprocess.run(argv, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
def setup():
    if os.path.exists('/run/netns/' + NS):
        return
    sh('ip', 'netns', 'add', NS)
    sh('ip', 'link', 'add', 'f2bhost0', 'type', 'veth', 'peer', 'name', 'f2bpeer0')
    sh('ip', 'link', 'set', 'f2bpeer0', 'netns', NS)
    sh('ip', 'address', 'add', SERVER + '/24', 'dev', 'f2bhost0')
    sh('ip', 'link', 'set', 'f2bhost0', 'up')
    for host in (2, 3, 4, 5):
        sh('ip', 'netns', 'exec', NS, 'ip', 'address', 'add', '198.18.0.%d/24' % host, 'dev', 'f2bpeer0')
    sh('ip', 'netns', 'exec', NS, 'ip', 'link', 'set', 'f2bpeer0', 'up')
    sh('ip', 'netns', 'exec', NS, 'ip', 'link', 'set', 'lo', 'up')
    with open('/root/f2b-askpass', 'w') as stream:
        stream.write('#!/bin/sh\necho not-the-password\n')
    os.chmod('/root/f2b-askpass', 0o700)
PROBE = """import socket, sys
s = socket.socket(); s.settimeout(4); s.bind((sys.argv[1], 0))
try:
    s.connect((sys.argv[2], int(sys.argv[3]))); print('open')
except ConnectionRefusedError:
    print('refused')
except OSError:
    print('timeout')
"""
def probe(source, port):
    setup()
    result = subprocess.run(['ip', 'netns', 'exec', NS, 'python3', '-c', PROBE, source, SERVER, str(port)],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
    return result.stdout.decode().strip()
def fail(source, port, count):
    """count connections with one wrong password each: one 'Failed password'."""
    setup()
    env = dict(os.environ, SSH_ASKPASS='/root/f2b-askpass', SSH_ASKPASS_REQUIRE='force', DISPLAY=':0')
    results = []
    for _ in range(count):
        result = subprocess.run(['ip', 'netns', 'exec', NS, 'setsid', '-w', 'ssh', '-b', source, '-p', str(port),
                                 '-o', 'StrictHostKeyChecking=no', '-o', 'UserKnownHostsFile=/dev/null',
                                 '-o', 'PreferredAuthentications=password', '-o', 'PubkeyAuthentication=no',
                                 '-o', 'NumberOfPasswordPrompts=1', '-o', 'ConnectTimeout=5',
                                 'tunhub@' + SERVER, 'true'],
                                env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.PIPE, timeout=30)
        error = result.stderr.decode(errors='replace')
        results.append('denied' if 'Permission denied' in error else 'refused' if 'refused' in error
                       else 'other:%d' % result.returncode)
    return results
'''
LISTENER = b'''import socket
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('0.0.0.0', 8443)); s.listen(16)
while True:
    c, _ = s.accept(); c.close()
'''
HOLD_LOCK = b'''import fcntl, time
stream = open('/var/lib/dpkg/lock-frontend', 'r+')
fcntl.lockf(stream, fcntl.LOCK_EX)
time.sleep(1800)
'''


def _run(command, data=b''):
    return remote(command, data=data, timeout=600)


def _guard_prefix(ctx):
    """The runner's name prefix on the server (<prefix>-runner), not a literal."""
    return Path(ctx.rpc.runner_dir).parent.name.rsplit('-', 1)[0]


def _guard_jail(ctx):
    return '/etc/fail2ban/jail.d/99-%s-sshd.local' % _guard_prefix(ctx)


def _guard(ctx):
    response = ctx.rpc(dict(version=1, action='ssh_guard_state'))
    return response.get('sshGuard') if response.get('code') == 'ok' else dict(state='rpc:%s' % response.get('code'))


def _stored_guard():
    result = remote('cat ' + STATE_DIR + 'ssh-guard.json', check=False)
    try:
        return json.loads(result.stdout)
    except ValueError:
        return {}


def _until(condition, timeout, interval=1.0):
    """condition()'s first truthy value, or its last value after timeout."""
    deadline = time.monotonic() + timeout
    while True:
        value = condition()
        if value or time.monotonic() > deadline:
            return value
        time.sleep(interval)


def _await_guard(ctx, states, timeout=300):
    """The reply once its state is one of states (or the last one seen)."""
    last = {}

    def reached():
        last.update(_guard(ctx))
        return last.get('state') in states
    _until(reached, timeout, 2)
    return dict(last)


def _package(name='fail2ban'):
    result = remote("dpkg-query --show --showformat='${Status}' " + name, check=False)
    return result.stdout.decode().split()[-1] if result.returncode == 0 and result.stdout.split() else 'absent'


def _jail_values(path):
    """key = value of the [sshd] section of one jail file."""
    values, section = {}, None
    for line in remote('cat ' + path, check=False).stdout.decode().splitlines():
        line = line.strip()
        if line.startswith('[') and line.endswith(']'):
            section = line[1:-1]
        elif section == 'sshd' and '=' in line and not line.startswith('#'):
            key, value = line.split('=', 1)
            values[key.strip()] = value.strip()
    return values


def _f2b_get(*args):
    result = remote('fail2ban-client get sshd ' + ' '.join(args), check=False)
    return result.stdout.decode().strip() if result.returncode == 0 else None


def _jail_port():
    return _f2b_get('action', 'nftables-multiport', 'port')


def _guard_units(ctx):
    """apt-get units the guard started, from the journal: (update, install)."""
    prefix = _guard_prefix(ctx) + '-ssh-guard-'
    out = remote("journalctl -o json --no-pager -u '%s*'" % prefix, check=False).stdout
    units = set()
    for line in out.splitlines():
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        for key in ('UNIT', '_SYSTEMD_UNIT'):
            value = entry.get(key)
            if isinstance(value, str) and value.startswith(prefix):
                units.add(value)
    return (sorted(u for u in units if u.startswith(prefix + 'update-')),
            sorted(u for u in units if u.startswith(prefix + 'install-')))


def _guard_unit_running(ctx):
    unit = _stored_guard().get('unit')
    return bool(unit) and remote('systemctl is-active --quiet ' + unit, check=False).returncode == 0


def _attacker(call):
    return json.loads(python(ATTACKER + '\nprint(json.dumps(' + call + '))', timeout=400).stdout)


def _probe(source, port):
    return _attacker('probe(%r, %d)' % (source, port))


def _attack(ctx, source='198.18.0.2', port=22):
    """Five wrong passwords from source: banned on the SSH port."""
    ctx.check(_probe(source, port) == 'open', 'attacker_reaches_ssh_before_attack')
    ctx.check(_attacker('fail(%r, %d, 5)' % (source, port)) == ['denied'] * 5, 'five_wrong_passwords_denied')
    ctx.check(_until(lambda: _probe(source, port) == 'refused', 30), 'attacker_banned')


def _start_listener():
    upload(LISTENER, '/root/regression-listener.py')
    remote('systemd-run --collect --unit=regression-listener /usr/bin/python3 /root/regression-listener.py')
    _until(lambda: remote('ss -Hltn sport = :8443', check=False).stdout.strip(), 15)


def _hold_dpkg_lock():
    upload(HOLD_LOCK, '/root/regression-hold-lock.py')
    remote('systemd-run --collect --unit=%s /usr/bin/python3 /root/regression-hold-lock.py' % GUARD_LOCK_UNIT)
    _until(lambda: remote('systemctl is-active --quiet ' + GUARD_LOCK_UNIT, check=False).returncode == 0, 15)
    time.sleep(1)


def _override_jail(text):
    """A later .local the runner does not own: overrides our values."""
    upload(('[sshd]\n' + text + '\n').encode(), GUARD_MUTATION_JAIL, mode='644')
    remote('fail2ban-client reload --restart sshd')


def _dpkg_consistent():
    return (remote('dpkg --audit', check=False).stdout.strip() == b''
            and remote('ls /var/lib/dpkg/updates', check=False).stdout.strip() == b'')


def _guard_vm(ctx, vm, name, slow=False, hold_lock=False, bundle=None):
    """Golden with the local fail2ban repository, then the runner."""
    vm.start(lib.new_overlay(name, lib.BASE / 'golden.qcow2'))
    lib.fail2ban_repo(_run)
    if slow:
        upload(GUARD_SLOW_APT, '/etc/apt/apt.conf.d/99regression-slow', mode='644')
    if hold_lock:
        _hold_dpkg_lock()
    result = lib.install_runner(bundle or ctx.bundle)
    ctx.check(result and result['active'] and active(), 'runner_installed')


def _guard_active(ctx, label='guard_active', timeout=300):
    guard = _await_guard(ctx, ('active', 'failed', 'foreign', 'unsupported'), timeout)
    ctx.check(guard.get('state') == 'active' and guard.get('code') is None, label)
    return guard


def _ssh_port(present):
    """Add or remove a second sshd port as an administrator would (drop-in,
    then the socket units on socket activation, else a reload)."""
    path = '/etc/ssh/sshd_config.d/60-regression-port.conf'
    if present:
        upload(b'Port 22\nPort 2222\n', path, mode='644')
    else:
        remote('rm -f ' + path)
    # Detached: restarting ssh.socket may end this very session.
    remote("systemd-run --collect --unit=regression-ssh-%d sh -c 'systemctl daemon-reload && "
           "if systemctl is-active --quiet ssh.socket; then systemctl restart ssh.socket; "
           "else systemctl reload ssh; fi'" % int(present))

    def listening():
        try:
            out = remote('ss -Hltn sport = :2222', check=False, timeout=20).stdout.strip()
        except subprocess.TimeoutExpired:
            return False
        return bool(out) == present
    return _until(listening, 40)


def ssh_guard_fresh(ctx, vm, mutation=None):
    """A new server: the runner installs fail2ban by itself, and five wrong
    passwords ban the address on the SSH port only."""
    _guard_vm(ctx, vm, 'ssh-guard-fresh')
    guard = _guard_active(ctx)
    ctx.check(guard['ports'] == [22] and (guard['maxRetry'], guard['findTime'], guard['banTime']) == (5, 600, 1800)
              and guard['banned'] == 0 and guard['attempts'] == 0, 'reply_values')
    ctx.check(_package() == 'installed', 'fail2ban_installed')
    ctx.check(active('fail2ban') and enabled('fail2ban'), 'fail2ban_enabled_and_active')
    ctx.check(_jail_values(_guard_jail(ctx)) == GUARD_JAIL, 'jail_file_values')
    ctx.check(remote('ls /etc/fail2ban/jail.local', check=False).returncode != 0, 'no_jail_local')
    ctx.check((_f2b_get('maxretry'), _f2b_get('findtime'), _f2b_get('bantime'), _jail_port())
              == ('5', '600', '1800', '22'), 'jail_live_values')
    ctx.check(ctx.rpc(dict(version=1, action='list')).get('jobs') == [], 'no_jobs_created')
    updates, installs = _guard_units(ctx)
    ctx.check(len(updates) == 1 and len(installs) == 1, 'each_apt_step_started_once')
    _start_listener()
    ctx.check(_probe('198.18.0.2', 8443) == 'open', 'other_port_reachable_before_attack')
    if mutation == 'wrong_journalmatch':
        _override_jail('journalmatch = _SYSTEMD_UNIT=regression-nothing.service')
    elif mutation == 'ban_all_ports':
        _override_jail('banaction = nftables-allports')
    _attack(ctx)
    ctx.check(_probe('198.18.0.2', 8443) == 'open', 'other_port_open')
    ctx.check(_probe('198.18.0.3', 22) == 'open', 'other_address_reaches_ssh')
    ctx.check(remote('true', check=False).returncode == 0, 'harness_ssh_works')
    ctx.check(_guard(ctx).get('banned') == 1, 'reply_counts_banned')


def ssh_guard_switch(ctx, vm, mutation=None):
    """Unblock one address from the app; turn the guard off (bans lifted, no
    new ones, kept across a runner restart) and on again."""
    _guard_vm(ctx, vm, 'ssh-guard-switch')
    _guard_active(ctx)
    _attack(ctx)
    bans = _guard(ctx).get('bans') or []
    ctx.check([ban.get('address') for ban in bans] == ['198.18.0.2']
              and 1700 <= (bans[0].get('left') or 0) <= 1800, 'reply_lists_ban_with_time_left')
    reply = ctx.rpc(dict(version=1, action='ssh_guard_unban', address='198.18.0.2'))
    ctx.check(reply.get('code') == 'ok' and reply['sshGuard']['bans'] == [], 'unban_accepted')
    if mutation == 'ban_again':
        remote('fail2ban-client set sshd banip 198.18.0.2')
    ctx.check(_until(lambda: _probe('198.18.0.2', 22) == 'open', 15), 'unbanned_address_reaches_ssh')
    ctx.check(ctx.rpc(dict(version=1, action='ssh_guard_unban', address='1.2.3'))['code'] == 'invalid',
              'unban_refuses_non_address')

    _attack(ctx, '198.18.0.3')
    reply = ctx.rpc(dict(version=1, action='ssh_guard_disable'))
    ctx.check(reply.get('code') == 'ok' and reply['sshGuard']['enabled'] is False, 'disable_accepted')
    guard = _await_guard(ctx, ('disabled',), 60)
    ctx.check(guard.get('state') == 'disabled' and guard.get('bans') is None, 'guard_disabled')
    ctx.check(_jail_values(_guard_jail(ctx)).get('enabled') == 'false', 'jail_file_disabled')
    ctx.check(remote('fail2ban-client status sshd', check=False).returncode != 0, 'jail_not_running')
    ctx.check(_package() == 'installed' and active('fail2ban'), 'package_and_service_kept')
    ctx.check(_until(lambda: _probe('198.18.0.3', 22) == 'open', 15), 'bans_lifted_when_off')
    if mutation == 'jail_left_enabled':
        upload(b'[sshd]\nenabled = true\n', GUARD_MUTATION_JAIL, mode='644')
        remote('fail2ban-client reload')
    ctx.check(_attacker("fail('198.18.0.4', 22, 6)") == ['denied'] * 6, 'wrong_passwords_while_off')
    time.sleep(10)
    ctx.check(_probe('198.18.0.4', 22) == 'open', 'not_banned_while_off')
    remote('rm -f ' + GUARD_MUTATION_JAIL)

    remote('systemctl restart tunhub-runner.service')
    time.sleep(20)
    ctx.check(_guard(ctx).get('state') == 'disabled'
              and _jail_values(_guard_jail(ctx)).get('enabled') == 'false', 'stays_off_after_runner_restart')
    ctx.check(ctx.rpc(dict(version=1, action='ssh_guard_retry'))['code'] == 'conflict', 'retry_refused_while_off')

    reply = ctx.rpc(dict(version=1, action='ssh_guard_enable'))
    ctx.check(reply.get('code') == 'ok' and reply['sshGuard']['enabled'] is True, 'enable_accepted')
    _guard_active(ctx, 'active_again', timeout=120)
    ctx.check(_jail_values(_guard_jail(ctx)) == GUARD_JAIL, 'jail_file_enabled_again')
    _attack(ctx, '198.18.0.5')
    ctx.check(remote('true', check=False).returncode == 0, 'harness_ssh_works')


def ssh_guard_upgrade(ctx, vm, mutation=None):
    """A server of the previous runner gets fail2ban after the update, its
    job history intact and no job of the guard in it."""
    vm.start(lib.new_overlay('ssh-guard-upgrade', lib.BASE / 'golden.qcow2'))
    lib.fail2ban_repo(_run)
    old = lib.previous_bundle(ctx.bundle, OPTIONS.get('previous_commit'))
    ctx.check(lib.install_runner(old)['active'], 'previous_release_installed')
    request, before = diagnostic(lib.Rpc(old['version']))
    ctx.check(before['status'] == 'succeeded', 'old_release_job_ran')
    time.sleep(10)
    ctx.check(_package() == 'absent', 'previous_release_leaves_fail2ban_alone')
    installer = ctx.bundle['runnerInstaller'] + (DROP_JOBS if mutation == 'installer_drops_jobs_db' else '')
    result = lib.install_runner(ctx.bundle, installer=installer)
    ctx.check(result and result['active'] and active(), 'upgraded_daemon_active')
    _guard_active(ctx, 'guard_active_after_upgrade')
    ctx.check(_jail_port() == '22' and _jail_values(_guard_jail(ctx)) == GUARD_JAIL, 'jail_after_upgrade')
    jobs = ctx.rpc.status(request['id']).get('jobs') or []
    ctx.check(jobs and jobs[0]['status'] == 'succeeded' and lib.codes(jobs[0]) == lib.codes(before),
              'job_history_intact')
    listed = ctx.rpc(dict(version=1, action='list')).get('jobs') or []
    ctx.check([job['id'] for job in listed] == [request['id']], 'no_jobs_created')


def _fail2ban_snapshot():
    source = ("import hashlib, json, os, subprocess\n"
              "files = {}\n"
              "for root, _, names in os.walk('/etc/fail2ban'):\n"
              "    for name in names:\n"
              "        path = os.path.join(root, name)\n"
              "        files[path] = hashlib.sha256(open(path, 'rb').read()).hexdigest()\n"
              "pid = subprocess.run(['systemctl', 'show', '-p', 'MainPID', '--value', 'fail2ban'],\n"
              "                     stdout=subprocess.PIPE).stdout.decode().strip()\n"
              "print(json.dumps(dict(files=files, pid=pid)))\n")
    return json.loads(python(source).stdout)


def ssh_guard_foreign(ctx, vm, mutation=None):
    """fail2ban set up before the runner is not ours: neither its files nor
    its service are touched, and a retry is refused."""
    vm.start(lib.new_overlay('ssh-guard-foreign', lib.BASE / 'golden.qcow2'))
    lib.fail2ban_repo(_run)
    remote('apt-get -o APT::Update::Error-Mode=any update -q && '
           'DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends fail2ban', timeout=600)
    upload(b'[sshd]\nenabled = true\nmaxretry = 3\nbantime = 600\n', '/etc/fail2ban/jail.local', mode='644')
    remote('systemctl restart fail2ban')
    ctx.check(_until(lambda: remote('fail2ban-client status sshd', check=False).returncode == 0, 30),
              'foreign_fail2ban_running')
    before = _fail2ban_snapshot()
    ctx.check(lib.install_runner(ctx.bundle)['active'], 'runner_installed')
    guard = _await_guard(ctx, ('foreign',), 60)
    ctx.check(guard.get('state') == 'foreign' and guard.get('code') is None, 'guard_reports_foreign')
    time.sleep(20)  # Several looks of the daemon.
    if mutation == 'restart_foreign_service':
        remote('systemctl restart fail2ban')
    after = _fail2ban_snapshot()
    ctx.check(after['files'] == before['files'], 'foreign_files_unchanged')
    ctx.check(after['pid'] == before['pid'] and after['pid'] not in ('', '0'), 'foreign_service_not_restarted')
    ctx.check(_f2b_get('maxretry') == '3', 'foreign_jail_values_kept')
    ctx.check(_guard_units(ctx) == ([], []), 'no_apt_run')
    ctx.check(ctx.rpc(dict(version=1, action='ssh_guard_retry')).get('code') == 'ssh_guard_foreign',
              'retry_refused_for_foreign')
    ctx.check(_stored_guard().get('state') == 'foreign', 'still_foreign')


def ssh_guard_removed(ctx, vm, mutation=None):
    """fail2ban the user purged stays removed, a runner restart included,
    until an explicit retry installs it again."""
    _guard_vm(ctx, vm, 'ssh-guard-removed')
    _guard_active(ctx)
    units = _guard_units(ctx)
    remote('DEBIAN_FRONTEND=noninteractive apt-get purge -y -q fail2ban', timeout=600)
    ctx.check(_guard(ctx).get('state') == 'removed', 'reply_says_removed')
    ctx.check(_until(lambda: _stored_guard().get('state') == 'removed', 120), 'daemon_records_removed')
    remote('systemctl restart tunhub-runner.service')
    if mutation == 'reinstall_without_retry':
        # As if the runner retried on its own.
        remote('echo 1 > %sssh-guard.retry' % STATE_DIR)
        _await_guard(ctx, ('active',), 120)
    time.sleep(20)
    ctx.check(_package() == 'absent' and _guard(ctx).get('state') == 'removed' and _guard_units(ctx) == units,
              'not_reinstalled_after_restart')
    response = ctx.rpc(dict(version=1, action='ssh_guard_retry'))
    ctx.check(response.get('code') == 'ok' and response['sshGuard']['retryRequested'], 'retry_accepted')
    _guard_active(ctx, 'retry_reinstalls')
    ctx.check(_package() == 'installed' and _jail_port() == '22', 'reinstalled_jail_bans_ssh')


def ssh_guard_ports(ctx, vm, mutation=None):
    """The jail follows the SSH ports: a second port is banned too, a removed
    one is dropped, bans survive the change."""
    _guard_vm(ctx, vm, 'ssh-guard-ports')
    _guard_active(ctx)
    ctx.check(_jail_port() == '22', 'jail_on_port_22')
    if mutation == 'runner_stopped':
        remote('systemctl stop tunhub-runner.service')
    ctx.check(_ssh_port(True), 'second_port_listens')
    ctx.check(_until(lambda: _jail_port() == '22,2222', 120, 3), 'jail_follows_second_port')
    ctx.check(_guard(ctx).get('ports') == [22, 2222] and _guard(ctx).get('state') == 'active', 'reply_lists_both_ports')
    ctx.check(_probe('198.18.0.2', 2222) == 'open', 'attacker_reaches_second_port_before_attack')
    _attack(ctx)
    ctx.check(_until(lambda: _probe('198.18.0.2', 2222) == 'refused', 10), 'attacker_banned_on_second_port')
    ctx.check(_probe('198.18.0.3', 2222) == 'open', 'other_address_reaches_second_port')
    ctx.check(_ssh_port(False), 'second_port_closed')
    ctx.check(_until(lambda: _jail_port() == '22', 120, 3), 'jail_drops_removed_port')
    ctx.check(_guard(ctx).get('ports') == [22], 'reply_lists_one_port')
    ctx.check(_probe('198.18.0.2', 22) == 'refused', 'ban_kept_after_port_change')
    ctx.check(remote('true', check=False).returncode == 0, 'harness_ssh_works')


def ssh_guard_interrupt(ctx, vm, mutation=None):
    """A held dpkg lock postpones the install; an apt job waits for the
    guard's apt-get and then runs; a killed worker and a reboot during the
    install do not stop it or break dpkg."""
    _guard_vm(ctx, vm, 'ssh-guard-interrupt', slow=True, hold_lock=True)
    time.sleep(15)
    ctx.check(_guard(ctx).get('state') == 'pending' and _guard_units(ctx) == ([], []), 'held_lock_keeps_pending')
    if mutation != 'keep_lock_held':
        remote('systemctl stop ' + GUARD_LOCK_UNIT)

    def launched(step):
        stored = _stored_guard()
        return stored.get('state') == 'installing' and stored.get('step') == step and stored.get('launched')
    ctx.check(_until(lambda: launched('update'), 60), 'installs_after_lock_released')
    request = dict(version=1, action='submit', id=secrets.token_hex(16), kind='apt_update', count=2, interval=1)
    ctx.check(ctx.rpc(request).get('code') == 'ok', 'apt_update_submitted')
    time.sleep(5)
    job = (ctx.rpc.status(request['id']).get('jobs') or [{}])[0]
    ctx.check(job.get('status') == 'planned' and _guard_unit_running(ctx), 'apt_job_waits_for_guard')
    pid = lib.main_pid()
    remote('systemctl kill --kill-who=main --signal=KILL tunhub-runner.service')
    ctx.check(_until(lambda: active() and lib.main_pid() not in ('', '0', pid), 30), 'worker_restarted_after_kill')
    _guard_active(ctx, 'install_survives_worker_kill', timeout=400)
    job = ctx.rpc.wait_job(request['id'], timeout=300)
    ctx.check(job['status'] == 'succeeded', 'apt_job_succeeds_after_guard')
    updates, installs = _guard_units(ctx)
    ctx.check(len(updates) == 1 and len(installs) == 1, 'each_apt_step_started_once')
    ctx.check(_dpkg_consistent(), 'dpkg_consistent_after_kill')

    remote('DEBIAN_FRONTEND=noninteractive apt-get purge -y -q fail2ban', timeout=600)
    ctx.check(_until(lambda: _stored_guard().get('state') == 'removed', 120), 'daemon_records_removed')
    ctx.check(ctx.rpc(dict(version=1, action='ssh_guard_retry')).get('code') == 'ok', 'retry_accepted')
    ctx.check(_until(lambda: launched('install'), 240), 'install_step_running')
    previous = lib.boot_id()
    try:
        remote('systemctl reboot', check=False, timeout=20)
    except subprocess.TimeoutExpired:
        pass
    vm.wait_boot(previous)
    _guard_active(ctx, 'reboot_during_install_completes', timeout=400)
    ctx.check(_package() == 'installed' and _dpkg_consistent(), 'dpkg_consistent_after_reboot')
    ctx.check(_jail_port() == '22', 'jail_after_reboot')


def ssh_guard_queue(ctx, vm, mutation=None):
    """The install waits for the queue to empty; a job submitted during the
    guard's apt-get does not wait for it."""
    _guard_vm(ctx, vm, 'ssh-guard-queue', slow=True, hold_lock=True)
    long_job = dict(version=1, action='submit', id=secrets.token_hex(16), kind='diagnostic', count=30, interval=1)
    if mutation != 'no_queued_job':
        ctx.check(ctx.rpc(long_job).get('code') == 'ok', 'long_job_submitted')
    remote('systemctl stop ' + GUARD_LOCK_UNIT)
    time.sleep(12)
    ctx.check(_stored_guard().get('state') == 'pending' and _guard_units(ctx) == ([], []), 'install_waits_for_queue')
    if mutation != 'no_queued_job':
        ctx.check(ctx.rpc.wait_job(long_job['id'], timeout=120)['status'] == 'succeeded', 'long_job_succeeds')
    ctx.check(_until(lambda: _stored_guard().get('state') == 'installing' and _guard_unit_running(ctx), 60),
              'install_starts_after_queue')
    started = time.monotonic()
    _, job = diagnostic(ctx.rpc, 3)
    ctx.check(job['status'] == 'succeeded' and time.monotonic() - started < 15
              and _stored_guard().get('state') == 'installing', 'job_runs_during_guard_apt')
    _guard_active(ctx)



# ---------------------------------------------------------------- rebrand (rebrand-legacy)

REBRAND_OLD = 'antirkn'  # rebrand-legacy


def _rebrand_leftovers():
    out = remote("systemctl list-units --all --plain --no-legend; iptables-save; ip6tables-save; "
                 "find /etc /var/lib /usr/local -xdev -path /var/lib/docker -prune -o -print 2>/dev/null",
                 check=False).stdout.decode(errors='replace')
    # cloud-init keeps the instance id of the VM seed: not the runner's.
    # The TLS fixture of that snapshot is the user's own certificate: it keeps its path.
    return [line for line in out.splitlines() if REBRAND_OLD in line.lower()
            and not line.startswith(('/var/lib/cloud/', '/etc/%s-test-tls' % REBRAND_OLD))]


def rebrand(ctx, vm, mutation=None):
    """Stage B of docs/rebrand-tunhub.md: a server set up by the last runner
    under the old name (VLESS, TrustTunnel, AmneziaWG and the traces of SSH
    hardening and the client egress) moves to the new names when the first
    TunHub runner is installed, keeps every protocol working and survives a
    reboot. Measurement only: the base disk is a protocols snapshot of v107."""
    base = lib.BASE / 'rebrand-base.qcow2'
    meta = json.loads((lib.BASE / 'rebrand-base.meta.json').read_text())
    ctx.check(base.exists() and meta['runner_version'] == 'v107', 'old_protocols_snapshot_present')
    vm.start(lib.new_overlay('rebrand', base))
    o, O = REBRAND_OLD, REBRAND_OLD.upper()
    # The harness CA of that snapshot still has the old file name.
    remote("set -e; cd /usr/local/share/ca-certificates; mv %s-fixture.crt tunhub-fixture.crt; "
           "update-ca-certificates --fresh >/dev/null 2>&1" % o)
    remote("set -e; useradd -m -c 'AntiRKN SSH j1' thadmin; "  # rebrand-legacy
           "printf 'thadmin ALL=(ALL:ALL) PASSWD: ALL\\n' > /etc/sudoers.d/99-%s-thadmin; chmod 440 /etc/sudoers.d/99-%s-thadmin; "
           "mkdir -p /etc/systemd/system/ssh.socket.d; printf '[Socket]\\n' > /etc/systemd/system/ssh.socket.d/99-%s-harden.conf; "
           "ufw allow 2222/tcp comment %s-ssh-j1 >/dev/null; "
           "sed -i '1i # AntiRKN SSH access policy' /etc/ssh/sshd_config; "  # rebrand-legacy
           "iptables -t mangle -N %s_EGRESS; iptables -t mangle -A %s_EGRESS -j RETURN; "
           "iptables -t mangle -A PREROUTING -m comment --comment %s-egress -j %s_EGRESS" % (o, o, o, o, O, O, o, O))
    ctx.check(len(_rebrand_leftovers()) > 10, 'old_names_present_before')
    plan = lib.inspect_runner(ctx.bundle)
    ctx.check(plan['state'] == 'installed' and plan['upgradable'], 'old_runner_upgradable')
    started = time.monotonic()
    result = lib.install_runner(ctx.bundle)
    print('rebrand install took %.0f s' % (time.monotonic() - started))
    ctx.check(result['active'] and active(), 'new_runner_active')
    state = lib.inspect_runner(ctx.bundle)
    ctx.check(state['state'] == 'installed' and not state['upgradable'], 'new_runner_installed')
    report = json.loads(remote('cat /var/lib/tunhub-runner/rebrand.json').stdout)
    print('rebrand report:', report)
    ctx.check(report['failedUnits'] == [] and [p for p in report['leftovers']
                                               if not p.startswith(('/var/lib/cloud/', '/etc/%s-test-tls' % REBRAND_OLD))] == [],
              'migration_reports_nothing_left')
    left = _rebrand_leftovers()
    print('leftovers:', left[:20])
    ctx.check(left == [], 'no_old_name_on_server')
    ctx.check('tunhub-ssh-j1' in remote('ufw show added').stdout.decode(), 'ufw_rule_keeps_port_new_comment')
    ctx.check(remote('getent passwd thadmin').stdout.decode().split(':')[4] == 'TunHub SSH j1', 'ssh_user_marker_renamed')
    ctx.check(remote('test -f /etc/sudoers.d/99-tunhub-thadmin && visudo -c', check=False).returncode == 0, 'sudoers_renamed_valid')
    ws, vless_obs, tt_obs, awg_obs = _fetch_live_workspace(ctx, meta)
    ctx.check(len(vless_obs) == 3 and all(r['confirmed'] for r in vless_obs), 'vless_confirmed_after_move')
    ctx.check(len(tt_obs) == 1 and tt_obs[0]['confirmed'], 'tt_confirmed_after_move')
    ctx.check(len(awg_obs) == 1 and awg_obs[0]['confirmed'], 'awg_confirmed_after_move')
    specs = {s['id']: s for s in meta['vless_specs'] + [meta['tt_spec'], meta['awg_spec']]}
    changed = {o['id']: sorted(k for k in set(o['spec']) | set(specs[o['id']]) if o['spec'].get(k) != specs[o['id']].get(k))
               for o in vless_obs + tt_obs + awg_obs}
    print('spec keys changed by the move:', changed)
    ctx.check(not any(changed.values()), 'specs_unchanged_by_move')

    def traffic(stage):
        with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
            for label, rid in [('vless_raw', VLESS_RAW_ID), ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID),
                               ('tt', TT_RES_ID), ('awg', AWG_RES_ID)]:
                tcp, udp = _check_traffic(ctx, ws, rid, stage + '-' + label)
                ctx.check(tcp and udp, stage + '_' + label + '_passes')
    traffic('moved')
    _, job = diagnostic(ctx.rpc, 1)
    ctx.check(job['status'] == 'succeeded', 'moved_runner_runs_jobs')
    previous_boot = lib.boot_id()
    reboot_req = dict(version=1, action='submit', id=secrets.token_hex(16), kind='server_reboot', count=2, interval=1)
    ctx.check(ctx.rpc(reboot_req).get('code') == 'ok', 'reboot_submitted')
    vm.wait_boot(previous_boot, timeout=240)
    for _ in range(30):
        if active('tunhub-runner'):
            break
        time.sleep(1)
    ctx.check(active('tunhub-runner'), 'runner_active_after_reboot')
    ws, vless_obs, tt_obs, awg_obs = _fetch_live_workspace(ctx, meta)
    ctx.check(all(r['confirmed'] for r in vless_obs + tt_obs + awg_obs), 'all_confirmed_after_reboot')
    traffic('rebooted')
    ctx.check(_rebrand_leftovers() == [], 'no_old_name_after_reboot')


# ---------------------------------------------------------------- rebrand_v94 (rebrand-legacy)

REBRAND_V94 = lib.BASE / 'rebrand-v94'  # rebrand-legacy


def _password_ssh(user, password, command, data=b''):
    """One SSH command as ``user`` with password authentication only."""
    secret = REBRAND_V94 / 'askpass-secret'
    secret.write_text(password + '\n')
    secret.chmod(0o600)
    askpass = REBRAND_V94 / 'askpass'
    askpass.write_text('#!/usr/bin/python3\nprint(open(%r).read(),end="")\n' % str(secret))
    askpass.chmod(0o700)
    env = dict(os.environ, SSH_ASKPASS=str(askpass), SSH_ASKPASS_REQUIRE='force', DISPLAY=':fixture')
    argv = ['ssh', '-F', '/dev/null', '-T', '-o', 'UserKnownHostsFile=%s' % (lib.BASE / 'known_hosts'),
            '-o', 'ConnectTimeout=5', '-o', 'NumberOfPasswordPrompts=1', '-o', 'PubkeyAuthentication=no',
            '-o', 'PreferredAuthentications=password', '-p', (lib.BASE / 'port').read_text().strip(),
            '%s@127.0.0.1' % user, command]
    return subprocess.run(argv, input=data, capture_output=True, timeout=60, env=env)


def rebrand_v94(ctx, vm, mutation=None):
    """Stage B from the owner's runner v94 with the real features the v107
    snapshot only imitates: SSH hardening (user, sudoers, port 2222, ufw),
    the client egress through a separate REALITY exit on the host, and
    TrustTunnel on a certbot certificate from a local ACME CA (Pebble).
    The base disk comes from a one-off build with the v94 harness
    (artifacts/regression-vm/rebrand-v94). Measurement only."""
    import sys
    meta = json.loads((REBRAND_V94 / 'rebrand-v94.meta.json').read_text())
    ssh_user = json.loads((REBRAND_V94 / 'ssh.json').read_text())
    ctx.check(meta['runner_version'] == 'v94', 'v94_snapshot_present')
    vm.start(lib.new_overlay('rebrand-v94', REBRAND_V94 / 'rebrand-v94.qcow2'))
    exit_proc = subprocess.Popen([sys.executable, str(REBRAND_V94 / 'exit_fixture.py'), str(REBRAND_V94),
                                  str(REBRAND_V94 / 'xray')])
    o = REBRAND_OLD
    ca = ctx.run_dir / 'ca.crt'
    awg_results = {}

    def write_ca():
        roots = remote('curl -fsS --max-time 10 https://tt.fixture.test:15000/roots/0', check=False).stdout
        ca.write_bytes(b'\n'.join([(lib.BASE / 'protocols-tls/ca.crt').read_bytes(),
                                   (REBRAND_V94 / 'pebble-root.pem').read_bytes()]
                                  + ([roots] if roots else []) + ([ca.read_bytes()] if ca.exists() else [])))

    def traffic(stage):
        ws, vless_obs, tt_obs, awg_obs = _fetch_live_workspace(ctx, meta)
        ctx.check(all(r['confirmed'] for r in vless_obs + tt_obs + awg_obs) and len(vless_obs) == 3
                  and len(tt_obs) == 1 and len(awg_obs) == 1, stage + '_all_confirmed')
        with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
            for label, rid in [('vless_raw', VLESS_RAW_ID), ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID),
                               ('tt', TT_RES_ID), ('awg', AWG_RES_ID)]:
                tcp, udp = lib.check_proxy_traffic(ws, USERS[0]['id'], rid, ca, lib.fixture('mihomo'),
                                                   ctx.run_dir / ('%s-%s' % (stage, label)), timeout=10,
                                                   retries=POSITIVE_RETRIES)
                print(stage, label, tcp, udp, flush=True)
                if label == 'awg':
                    # With the egress on, AWG traffic to a private target is
                    # dropped by design (mangle FORWARD -i ar* DROP): the
                    # echo target is 10.0.2.2. It must just stay as on v94.
                    awg_results.setdefault('v94', (tcp, udp))
                    ctx.check((tcp, udp) == awg_results['v94'], stage + '_awg_as_before')
                    continue
                ctx.check(tcp and udp, stage + '_' + label + '_passes')
        return vless_obs, tt_obs, awg_obs

    def exit_used(action):
        before = json.loads((REBRAND_V94 / 'counts.json').read_text())
        result = action()
        after = json.loads((REBRAND_V94 / 'counts.json').read_text())
        return result, after['tcp'] > before['tcp'] and after['udp'] > before['udp']

    def egress(stage):
        state = ctx.rpc(dict(version=1, action='egress_state')).get('egress', {})
        ctx.check(state.get('enabled'), stage + '_egress_enabled')
        if stage != 'v94':
            # The exit as the move left it, before anything re-applies it.
            probe = """import sys,json
sys.path.insert(0,%r)
import client_egress as c
print(json.dumps(c.probe.check(c.load()['socksPort'])))""" % ctx.rpc.runner_dir
            result, used = exit_used(lambda: python(probe, check=False))
            print(stage, 'egress probe:', result.stdout.decode()[-300:], used, flush=True)
            ctx.check(result.returncode == 0 and used, stage + '_egress_probe_through_exit')
        check, used = exit_used(lambda: ctx.rpc(dict(version=1, action='egress_check', id=meta['panel_id'])))
        print(stage, 'egress check:', check.get('code'), used, flush=True)
        if stage == 'v94':
            ctx.check(check.get('code') == 'ok' and used, stage + '_egress_check_through_exit')
        else:
            # v95+ wants the egress rule ahead of the harness's direct echo
            # rule, which v94 left in front of it; the final re-apply settles it.
            ctx.check(check.get('code') in ('ok', 'egress_conflict'), stage + '_egress_check_answers')

    def reapply_egress():
        state = ctx.rpc(dict(version=1, action='egress_state')).get('egress', {})
        payload = dict(panelId=meta['panel_id'], enabled=True, uri=(REBRAND_V94 / 'link').read_text(),
                       socksPort=state['socksPort'], observedHash=state['observedHash'])
        plan = ctx.rpc(dict(version=1, action='egress_plan', payload=json.dumps(payload)))
        ctx.check(plan.get('code') == 'ok', 'moved_egress_replan_ok')
        job = ctx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='egress_apply',
                                   count=3, interval=1, payload=json.dumps(payload),
                                   fingerprint=plan['egress']['fingerprint']))
        ctx.check(job['status'] == 'succeeded', 'moved_egress_reapplied')
        check, used = exit_used(lambda: ctx.rpc(dict(version=1, action='egress_check', id=meta['panel_id'])))
        print('egress check after re-apply:', check.get('code'), used, flush=True)
        ctx.check(check.get('code') == 'ok' and used, 'reapplied_egress_check_through_exit')

    def ssh(stage):
        listening = remote("ss -Hltn 'sport = :22 or sport = :2222'").stdout.decode()
        ctx.check(':2222 ' in listening and ':22 ' not in listening, stage + '_sshd_only_on_new_port')
        login = _password_ssh(ssh_user['user'], ssh_user['password'], 'sudo -k -S -p "" -- id -u',
                              (ssh_user['password'] + '\n').encode())
        ctx.check(login.returncode == 0 and login.stdout.strip() == b'0', stage + '_hardened_user_password_and_sudo')

    try:
        # The harness CA of the snapshot still has the old file name; the
        # runner of v108 installs fail2ban from the offline repository.
        remote("set -e; cd /usr/local/share/ca-certificates; mv %s-fixture.crt tunhub-fixture.crt; "
               "update-ca-certificates --fresh >/dev/null 2>&1" % o)
        lib.fail2ban_repo(remote)
        write_ca()
        ctx.check(len(_rebrand_leftovers()) > 10, 'old_names_present_before')
        ctx.check(remote('getent passwd %s' % ssh_user['user']).stdout.decode().split(':')[4].startswith('AntiRKN'),  # rebrand-legacy
                  'real_hardening_user_before')
        # ufw is inactive on the VM: v94 adds no rule then, and there is none to move.
        ufw_rule = o + '-ssh-' in remote('ufw show added').stdout.decode()
        print('ufw rule before:', ufw_rule, flush=True)
        # As on the owner's NL server: socket-activated sshd with the runner's drop-in.
        ctx.check(remote('test -f /etc/systemd/system/ssh.socket.d/99-%s-harden.conf' % o, check=False).returncode == 0,
                  'real_hardening_socket_dropin_before')
        cert_before = json.loads(python("import json,ssl,socket\n"
                                        "c=ssl.create_default_context();c.check_hostname=False;c.verify_mode=ssl.CERT_NONE\n"
                                        "s=c.wrap_socket(socket.create_connection(('127.0.0.1',28443),timeout=10),server_hostname='tt.fixture.test')\n"
                                        "import hashlib;print(json.dumps(hashlib.sha256(s.getpeercert(True)).hexdigest()))").stdout)
        new_rpc, ctx.rpc = ctx.rpc, lib.Rpc(meta['runner_version'])
        ctx.rpc.runner_dir = '/usr/local/lib/%s-runner/%s' % (o, meta['runner_version'])
        ctx.rpc.command = '/usr/bin/python3 -I ' + ctx.rpc.runner_dir + '/runner.py rpc'
        try:
            traffic('v94')
            egress('v94')
            ssh('v94')
        finally:
            ctx.rpc = new_rpc

        plan = lib.inspect_runner(ctx.bundle)
        ctx.check(plan['state'] == 'installed' and plan['upgradable'], 'old_runner_upgradable')
        started = time.monotonic()
        result = lib.install_runner(ctx.bundle)
        print('rebrand v94 install took %.0f s' % (time.monotonic() - started), flush=True)
        ctx.check(result['active'] and active(), 'new_runner_active')
        state = lib.inspect_runner(ctx.bundle)
        ctx.check(state['state'] == 'installed' and not state['upgradable'], 'new_runner_installed')
        report = json.loads(remote('cat /var/lib/tunhub-runner/rebrand.json').stdout)
        print('rebrand report:', report, flush=True)
        ctx.check(report['failedUnits'] == [] and [p for p in report['leftovers'] if not p.startswith(
            ('/var/lib/cloud/', '/etc/%s-test-tls' % o))] == [], 'migration_reports_nothing_left')
        left = _rebrand_leftovers()
        print('leftovers:', left[:20], flush=True)
        ctx.check(left == [], 'no_old_name_on_server')

        # SSH hardening keeps working under the new names.
        ctx.check(remote('getent passwd %s' % ssh_user['user']).stdout.decode().split(':')[4].startswith('TunHub'),
                  'hardening_user_marker_renamed')
        ctx.check(remote('ls /etc/sudoers.d | grep -c tunhub && visudo -c', check=False).returncode == 0,
                  'hardening_sudoers_renamed_valid')
        ufw = remote('ufw show added').stdout.decode()
        if ufw_rule:
            ctx.check('tunhub-ssh-' in ufw and '2222/tcp' in ufw, 'hardening_ufw_rule_renamed_port_kept')
        ctx.check(remote('sshd -t', check=False).returncode == 0, 'sshd_config_valid')
        ctx.check(remote('test -f /etc/systemd/system/ssh.socket.d/99-tunhub-harden.conf', check=False).returncode == 0,
                  'hardening_socket_dropin_renamed')
        ssh('moved')

        # The egress keeps its exit; TT on the ACME certificate renews.
        egress('moved')
        units = remote('systemctl is-enabled tunhub-tt-certificates.timer; systemctl is-active tunhub-tt-certificates.timer',
                       check=False).stdout.decode().split()
        ctx.check(units == ['enabled', 'active'], 'acme_timer_under_new_name')
        renewal = remote('cat /etc/tunhub-certificates/%s/acme/renewal/endpoint.conf' % meta['tt_spec']['certificateId'],
                         check=False).stdout.decode()
        ctx.check('tunhub-certificates' in renewal and o not in renewal.lower(), 'acme_renewal_config_moved')
        vless_obs, tt_obs, awg_obs = traffic('moved')
        specs = {s['id']: s for s in meta['vless_specs'] + [meta['tt_spec'], meta['awg_spec']]}
        changed = {r['id']: sorted(k for k in set(r['spec']) | set(specs[r['id']]) if r['spec'].get(k) != specs[r['id']].get(k))
                   for r in vless_obs + tt_obs + awg_obs}
        print('spec keys changed by the move:', changed, flush=True)
        ctx.check(not any(changed.values()), 'specs_unchanged_by_move')
        unit = remote("systemctl list-units --plain --no-legend 'tunhub-tt@*'").stdout.decode().split()[0]
        pid_before = remote('systemctl show %s --property=MainPID --value' % unit).stdout
        renew = """import sys,json
sys.path.insert(0,'/usr/local/lib/tunhub-runner/%s')
import tt_certificates as cert
from unittest.mock import patch
r=cert.record(%r);original=cert.run
def force_due(argv,*args,**kwargs):
 if argv[0]=='/usr/bin/certbot' and 'renew' in argv:argv=argv+['--force-renewal','--no-random-sleep-on-renew']
 return original(argv,*args,**kwargs)
with cert.lock(),patch.object(cert,'run',force_due):
 cert.issue(r['spec'],renew=True);new=cert.activate(r['spec'],r)
print(json.dumps(dict(changed=r['fingerprint']!=new['fingerprint'],error=new['error'])))
""" % (ctx.bundle['version'], meta['tt_spec']['certificateId'])
        # Pebble keeps ACME accounts in memory only and restarted with the
        # restored VM: re-register the same account key so the CA knows it
        # again, as Let's Encrypt would. Paths and files stay as moved.
        python('''import glob,json
from acme import client,messages
import josepy
for d in glob.glob('/etc/tunhub-certificates/%s/acme/accounts/*/*/*'):
    key=josepy.JWKRSA.json_loads(open(d+'/private_key.json').read())
    net=client.ClientNetwork(key,user_agent='vm-fixture')
    acme=client.ClientV2(client.ClientV2.get_directory('https://tt.fixture.test:14000/dir',net),net)
    regr=acme.new_account(messages.NewRegistration.from_data(terms_of_service_agreed=True))
    json.dump(dict(body={},uri=regr.uri),open(d+'/regr.json','w'))
''' % meta['tt_spec']['certificateId'])
        remote('systemctl stop tunhub-tt-certificates.timer')
        try:
            # The restarted Pebble issues under a new root: trust it too.
            python('''import urllib.request,subprocess
from pathlib import Path
p=Path('/usr/local/share/ca-certificates/tt-pebble-fixture-2.crt')
p.write_bytes(urllib.request.urlopen('https://tt.fixture.test:15000/roots/0').read())
subprocess.run(['update-ca-certificates'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
''')
            out = python(renew, timeout=700, check=False)
            if out.returncode:
                print(out.stderr.decode()[-1500:], flush=True)
                print(remote('cd /etc/tunhub-certificates/%s; ls -la acme/live/endpoint/; grep -h -i -E "error|detail|account|urn:" logs/letsencrypt.log | tail -15'
                             % meta['tt_spec']['certificateId'], check=False).stdout.decode()[-3000:], flush=True)
            renewed = json.loads(out.stdout or b'{"changed": false, "error": "failed"}')
        finally:
            remote('systemctl start tunhub-tt-certificates.timer')
        print('acme renewal:', renewed, flush=True)
        ctx.check(renewed['changed'] and not renewed['error'], 'acme_renewal_after_move')
        ctx.check(remote('systemctl show %s --property=MainPID --value' % unit).stdout != pid_before, 'acme_renewal_restarts_tt')
        write_ca()
        tt_now = ctx.rpc(dict(version=1, action='tt_state', id=meta['workspace_id']))['tt']['resources'][0]
        ctx.check(tt_now['confirmed'], 'tt_confirmed_on_renewed_certificate')
        print('tt certificate before move:', cert_before[:12], flush=True)
        _, job = diagnostic(ctx.rpc, 1)
        ctx.check(job['status'] == 'succeeded', 'moved_runner_runs_jobs')

        previous_boot = lib.boot_id()
        reboot_req = dict(version=1, action='submit', id=secrets.token_hex(16), kind='server_reboot', count=2, interval=1)
        ctx.check(ctx.rpc(reboot_req).get('code') == 'ok', 'reboot_submitted')
        vm.wait_boot(previous_boot, timeout=240)
        for _ in range(30):
            if active('tunhub-runner'):
                break
            time.sleep(1)
        ctx.check(active('tunhub-runner'), 'runner_active_after_reboot')
        traffic('rebooted')
        egress('rebooted')
        ssh('rebooted')
        ctx.check(_rebrand_leftovers() == [], 'no_old_name_after_reboot')
        reapply_egress()
    finally:
        exit_proc.terminate()


def rebrand_v94_external(ctx, vm, mutation=None):
    """Stage B from v94 with an ordinary 3x-ui the owner installed and
    connected with their own login: the move renames the runner's inbound
    labels through the panel API and keeps the owner's login."""
    meta = json.loads((REBRAND_V94 / 'rebrand-v94-external.meta.json').read_text())
    owner = json.loads((REBRAND_V94 / 'external.json').read_text())
    o = REBRAND_OLD
    vm.start(lib.new_overlay('rebrand-v94-external', REBRAND_V94 / 'rebrand-v94-external.qcow2'))
    remote("set -e; cd /usr/local/share/ca-certificates; mv %s-fixture.crt tunhub-fixture.crt; "
           "update-ca-certificates --fresh >/dev/null 2>&1" % o)
    lib.fail2ban_repo(remote)
    panel_db = """import json,sqlite3
c=sqlite3.connect('file:/etc/x-ui/x-ui.db?mode=ro',uri=True)
print(json.dumps(dict(remarks=[r[0] for r in c.execute('SELECT remark FROM inbounds')],
 users=[r[0] for r in c.execute('SELECT username FROM users')],
 old=sorted(set(m for t in ('inbounds','settings') for r in c.execute('SELECT * FROM '+t)
   for m in __import__('re').findall(r'.{0,24}%s.{0,24}', json.dumps(r), __import__('re').I))))))""" % o
    before = json.loads(python(panel_db).stdout)
    print('panel before:', before, flush=True)
    ctx.check(before['users'] == [owner['username']] and before['old']
              and sum(r.lower().startswith(o + ':') for r in before['remarks']) == 3, 'external_panel_with_old_labels')
    ctx.check(remote('test -f /etc/%s-runner/external-panel.json && test ! -e /etc/x-ui/.%s-owner' % (o, o),
                     check=False).returncode == 0, 'external_not_managed_before')
    plan = lib.inspect_runner(ctx.bundle)
    ctx.check(plan['state'] == 'installed' and plan['upgradable'], 'old_runner_upgradable')
    result = lib.install_runner(ctx.bundle)
    ctx.check(result['active'] and active(), 'new_runner_active')
    report = json.loads(remote('cat /var/lib/tunhub-runner/rebrand.json').stdout)
    print('rebrand report:', report, flush=True)
    ctx.check(report['failedUnits'] == [] and [p for p in report['leftovers'] if not p.startswith(
        ('/var/lib/cloud/', '/etc/%s-test-tls' % o))] == [], 'migration_reports_nothing_left')
    ctx.check(_rebrand_leftovers() == [], 'no_old_name_on_server')
    after = json.loads(python(panel_db).stdout)
    print('panel after:', after, flush=True)
    ctx.check(after['users'] == [owner['username']], 'owner_login_kept')
    # Only the user's own values keep the word: the fixture's XHTTP path and
    # the paths of its own TLS certificate.
    ctx.check(all('/%s/' % o in m.lower() or '/etc/%s-test-tls/' % o in m.lower() for m in after['old'])
              and sum(r.startswith('TunHub:') for r in after['remarks']) == 3, 'inbound_labels_renamed')
    ctx.check(remote('test -f /etc/tunhub-runner/external-panel.json', check=False).returncode == 0, 'external_access_moved')
    access = ctx.rpc(dict(version=1, action='panel_discover')).get('panelAccess') or {}
    ctx.check(access.get('id') == meta['panel_id'], 'external_panel_still_discovered')

    def check_all(stage):
        ws, vless_obs, _, _ = _fetch_live_workspace(ctx, meta)
        ctx.check(len(vless_obs) == 3 and all(r['confirmed'] for r in vless_obs), stage + '_vless_confirmed')
        specs = {x['id']: x for x in meta['vless_specs']}
        ctx.check(all(r['spec'] == specs[r['id']] for r in vless_obs), stage + '_vless_specs_unchanged')
        with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
            for label, rid in [('vless_raw', VLESS_RAW_ID), ('vless_xhttp_tls', VLESS_XHTTP_TLS_ID), ('tt', TT_RES_ID)]:
                tcp, udp = _check_traffic(ctx, ws, rid, stage + '-' + label)
                ctx.check(tcp and udp, stage + '_' + label + '_passes')
    check_all('moved')
    previous_boot = lib.boot_id()
    reboot_req = dict(version=1, action='submit', id=secrets.token_hex(16), kind='server_reboot', count=2, interval=1)
    ctx.check(ctx.rpc(reboot_req).get('code') == 'ok', 'reboot_submitted')
    vm.wait_boot(previous_boot, timeout=240)
    for _ in range(30):
        if active('tunhub-runner'):
            break
        time.sleep(1)
    ctx.check(active('tunhub-runner'), 'runner_active_after_reboot')
    check_all('rebooted')
    ctx.check(_rebrand_leftovers() == [], 'no_old_name_after_reboot')


HARNESS_USER = 'vmharness'  # rebrand-legacy


def rebrand_v94_sudo(ctx, vm, mutation=None):
    """Stage B from v94 the way the app reaches the owner's servers: root
    may not log in, the hardened user logs in by password, the app inspects
    without privileges and installs v108 through `sudo -S` (the real Dart SSH
    transport, apps/manager/test_vm/rebrand_sudo_vm_test.dart). The harness
    itself becomes root through a key-only user whose login shell runs every
    command under `sudo -n`."""
    import sys
    meta = json.loads((REBRAND_V94 / 'rebrand-v94.meta.json').read_text())
    ssh_user = json.loads((REBRAND_V94 / 'ssh.json').read_text())
    o = REBRAND_OLD
    vm.start(lib.new_overlay('rebrand-v94-sudo', REBRAND_V94 / 'rebrand-v94.qcow2'))
    exit_proc = subprocess.Popen([sys.executable, str(REBRAND_V94 / 'exit_fixture.py'), str(REBRAND_V94),
                                  str(REBRAND_V94 / 'xray')])
    root_ssh = lib.ssh_command
    shell = '/usr/local/sbin/vm-harness-shell'
    try:
        remote("set -e; cd /usr/local/share/ca-certificates; mv %s-fixture.crt tunhub-fixture.crt; "
               "update-ca-certificates --fresh >/dev/null 2>&1" % o)
        lib.fail2ban_repo(remote)
        upload(b'#!/bin/sh\n[ "$1" = -c ] && exec sudo -n -- /bin/bash -c "$2"\nexec sudo -n -- /bin/bash -l\n',
               shell, mode='755')
        remote("set -e; useradd -m -s %s %s; install -d -m 700 -o %s -g %s /home/%s/.ssh; "
               "install -m 600 -o %s -g %s /root/.ssh/authorized_keys /home/%s/.ssh/authorized_keys; "
               "echo '%s ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/90-vm-harness; "
               "chmod 440 /etc/sudoers.d/90-vm-harness; visudo -c >/dev/null"
               % ((shell,) + (HARNESS_USER,) * 8))
        lib.ssh_command = lambda user='root': root_ssh(HARNESS_USER)
        ctx.check(remote('id -u').stdout.strip() == b'0', 'harness_root_through_sudo')
        print('sshd before:', remote("sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|port|allowusers"
                                     "|allowgroups|allowtcpforwarding) '", check=False).stdout.decode().split('\n'),
              flush=True)
        remote("set -e; sed -i '1i PermitRootLogin no' /etc/ssh/sshd_config; sshd -t; "
               "systemctl try-reload-or-restart ssh.service")
        ctx.check(remote("sshd -T | grep -i '^permitrootlogin '").stdout.split()[-1] == b'no', 'root_login_off_before')
        # A root key login from inside the guest: fail2ban, which v108 brings,
        # ignores loopback, while refusals from the host would ban the harness.
        upload(lib.BASE / 'client', '/root/.vm-harness-key')

        def root_refused():
            return remote('ssh -F /dev/null -i /root/.vm-harness-key -o IdentitiesOnly=yes -o BatchMode=yes '
                          '-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p 2222 root@127.0.0.1 true',
                          check=False).returncode == 255
        ctx.check(root_refused(), 'root_refused_before')
        ctx.check(len(_rebrand_leftovers()) > 10, 'old_names_present_before')
        ctx.check(lib.inspect_runner(ctx.bundle)['state'] == 'installed', 'v94_installed_before')

        # The app: inspect as the user, install and RPC through sudo -S.
        report_file = ctx.run_dir / 'sudo-report.json'
        env = dict(os.environ, TUNHUB_VM_DIRECTORY=str(lib.BASE), TUNHUB_VM_USER=ssh_user['user'],
                   TUNHUB_VM_PASSWORD=ssh_user['password'], TUNHUB_VM_REPORT=str(report_file))
        started = time.monotonic()
        app = subprocess.run(['flutter', 'test', '--no-pub', '-r', 'failures-only',
                              'test_vm/rebrand_sudo_vm_test.dart'], cwd=str(lib.ROOT / 'apps/manager'),
                             env=env, capture_output=True, timeout=900)
        print('app install through sudo took %.0f s, exit %d' % (time.monotonic() - started, app.returncode),
              flush=True)
        print(app.stdout.decode(errors='replace')[-3000:], app.stderr.decode(errors='replace')[-1500:], flush=True)
        report = json.loads(report_file.read_text()) if report_file.exists() else {}
        print('app report:', report, flush=True)
        ctx.check(app.returncode == 0, 'app_upgrade_through_sudo')
        ctx.check(report.get('privilegesBefore') == 'sudoWithPassword'
                  and report.get('planBefore', {}).get('upgradable'), 'app_saw_v94_as_user')
        ctx.check(report.get('panelVerified') is True, 'app_panel_verified_through_user_forward')
        ctx.check(report.get('planAfter', {}).get('current') and report.get('listReconnected') == 'ok'
                  and report.get('privilegesAfter') == 'sudoWithPassword', 'app_reconnects_after_move')

        state = lib.inspect_runner(ctx.bundle)
        ctx.check(state['state'] == 'installed' and not state['upgradable'] and active(), 'new_runner_active')
        moved = json.loads(remote('cat /var/lib/tunhub-runner/rebrand.json').stdout)
        print('rebrand report:', moved, flush=True)
        ctx.check(moved['failedUnits'] == [] and [p for p in moved['leftovers'] if not p.startswith(
            ('/var/lib/cloud/', '/etc/%s-test-tls' % o))] == [], 'migration_reports_nothing_left')
        left = _rebrand_leftovers()
        print('leftovers:', left[:20], flush=True)
        ctx.check(left == [], 'no_old_name_on_server')

        # SSH stays as the owner left it: root off, the user by password and sudo.
        ctx.check(remote('sshd -t', check=False).returncode == 0, 'sshd_config_valid')
        ctx.check(remote("sshd -T | grep -i '^permitrootlogin '").stdout.split()[-1] == b'no', 'root_login_still_off')
        ctx.check(root_refused(), 'root_still_refused')
        listening = remote("ss -Hltn 'sport = :22 or sport = :2222'").stdout.decode()
        ctx.check(':2222 ' in listening and ':22 ' not in listening, 'sshd_only_on_new_port')
        login = _password_ssh(ssh_user['user'], ssh_user['password'], 'sudo -k -S -p "" -- id -u',
                              (ssh_user['password'] + '\n').encode())
        ctx.check(login.returncode == 0 and login.stdout.strip() == b'0', 'hardened_user_password_and_sudo')
        ctx.check(remote('getent passwd %s' % ssh_user['user']).stdout.decode().split(':')[4].startswith('TunHub'),
                  'hardening_user_marker_renamed')

        # fail2ban arrives with v108 and guards the hardened port only.
        guard = _await_guard(ctx, ('active', 'failed', 'foreign', 'unsupported'))
        print('guard:', {k: guard.get(k) for k in ('state', 'code', 'ports', 'banned', 'attempts')}, flush=True)
        ctx.check(guard.get('state') == 'active' and guard.get('code') is None, 'guard_active')
        ctx.check(guard.get('ports') == [2222] and guard.get('banned') == 0, 'guard_on_hardened_port')

        # Protocols still carry traffic after a move made through sudo.
        ca = ctx.run_dir / 'ca.crt'
        roots = remote('curl -fsS --max-time 10 https://tt.fixture.test:15000/roots/0', check=False).stdout
        ca.write_bytes(b'\n'.join([(lib.BASE / 'protocols-tls/ca.crt').read_bytes(),
                                   (REBRAND_V94 / 'pebble-root.pem').read_bytes()] + ([roots] if roots else [])))
        ws, vless_obs, tt_obs, _ = _fetch_live_workspace(ctx, meta)
        ctx.check(all(r['confirmed'] for r in vless_obs + tt_obs), 'moved_confirmed')
        with lib.EchoFixtures(lib.BASE / 'protocols-tls'):
            for label, rid in [('vless_raw', VLESS_RAW_ID), ('tt', TT_RES_ID)]:
                tcp, udp = lib.check_proxy_traffic(ws, USERS[0]['id'], rid, ca, lib.fixture('mihomo'),
                                                   ctx.run_dir / ('moved-' + label), timeout=10,
                                                   retries=POSITIVE_RETRIES)
                print('moved', label, tcp, udp, flush=True)
                ctx.check(tcp and udp, 'moved_' + label + '_passes')
    finally:
        # Root back for the harness's poweroff and diagnostics.
        try:
            remote("rm -f /root/.vm-harness-key; sed -i '1{/^PermitRootLogin no$/d}' /etc/ssh/sshd_config; "
                   "systemctl try-reload-or-restart ssh.service", check=False, timeout=30)
        except Exception:
            pass
        lib.ssh_command = root_ssh
        exit_proc.terminate()
        exit_proc.wait(10)

SCENARIOS = {
    'runner_upgrade': dict(run=runner_upgrade, timeout=900,
                           mutations={'installer_drops_jobs_db': 'upgrade_preserves_old_job'}),
    'runner_incidents': dict(run=runner_incidents, timeout=360, mutations={}),
    'protocols': dict(run=protocols, timeout=1500,
                      mutations={'drop_vless_tls_before_traffic_check': 'vless_xhttp_tls_tcp_udp'}),
    'inbound_isolation': dict(run=inbound_isolation, timeout=600,
                              mutations={'kill_extra_inbound_during_tt_outage': 'vless_raw_passes_during_tt_outage'}),
    'upgrade_rollback': dict(run=upgrade_rollback, timeout=900,
                             mutations={
                                 'corrupt_rollback_previous': 'canary_abort_rolls_back',
                                 'disable_watchdog_unit': 'watchdog_rolls_back_when_runner_stopped',
                             }),
    'reboot': dict(run=reboot, timeout=600,
                   mutations={'disable_tt_unit_before_reboot': 'post_reboot_tt_confirmed'}),
    'tt_metrics_upgrade': dict(run=tt_metrics_upgrade, timeout=600, mutations={}),
    'reality_target': dict(run=reality_target, timeout=600, mutations={}),
    'vless_hot_clients': dict(run=vless_hot_clients, timeout=600, mutations={}),
    'tt_component_update': dict(run=tt_component_update, timeout=900, mutations={}),
    'tt_update_rollback': dict(run=tt_update_rollback, timeout=900,
                               mutations={'break_previous_version': 'reboot_resumes_and_rolls_back'}),
    'awg_update_rollback': dict(run=awg_update_rollback, timeout=1800,
                                mutations={'drop_awg_port_after_update': 'awg_passes_after_update'}),
    'tt_update_window': dict(run=tt_update_window, timeout=1500,
                             mutations={'break_previous_before_abort': 'device_abort_rolls_back',
                                        'keep_udp_for_worse_commit': 'worse_commit_refused',
                                        'no_runner_after_reboot': 'window_survives_reboot',
                                        'stop_window_timer': 'timer_rolls_back_without_runner'}),
    'awg_update_window': dict(run=awg_update_window, timeout=1800,
                              mutations={'break_previous_before_abort': 'device_abort_rolls_back',
                                         'stop_window_timer': 'timer_rolls_back_without_runner'}),
    'tt_certificate_takeover': dict(run=tt_certificate_takeover, timeout=600,
                                    mutations={'foreign_certificate_unit': 'certificate_job_takes_over_older_runner_unit'}),
    'ssh_guard_fresh': dict(run=ssh_guard_fresh, timeout=600,
                            mutations={'wrong_journalmatch': 'attacker_banned', 'ban_all_ports': 'other_port_open'}),
    'ssh_guard_switch': dict(run=ssh_guard_switch, timeout=900,
                             mutations={'ban_again': 'unbanned_address_reaches_ssh',
                                        'jail_left_enabled': 'not_banned_while_off'}),
    'ssh_guard_upgrade': dict(run=ssh_guard_upgrade, timeout=600,
                              mutations={'installer_drops_jobs_db': 'job_history_intact'}),
    'ssh_guard_foreign': dict(run=ssh_guard_foreign, timeout=600,
                              mutations={'restart_foreign_service': 'foreign_service_not_restarted'}),
    'ssh_guard_removed': dict(run=ssh_guard_removed, timeout=900,
                              mutations={'reinstall_without_retry': 'not_reinstalled_after_restart'}),
    'ssh_guard_ports': dict(run=ssh_guard_ports, timeout=900,
                            mutations={'runner_stopped': 'jail_follows_second_port'}),
    'ssh_guard_interrupt': dict(run=ssh_guard_interrupt, timeout=1500,
                                mutations={'keep_lock_held': 'installs_after_lock_released'}),
    'ssh_guard_queue': dict(run=ssh_guard_queue, timeout=900,
                            mutations={'no_queued_job': 'install_waits_for_queue'}),
    # Measurement only (--only xray_cold_start), not part of the default order.
    'rebrand': dict(run=rebrand, timeout=1500, mutations={}),  # rebrand-legacy, stage D removes it
    'rebrand_v94': dict(run=rebrand_v94, timeout=2400, mutations={}),  # rebrand-legacy, stage D removes it
    'rebrand_v94_external': dict(run=rebrand_v94_external, timeout=1500, mutations={}),  # rebrand-legacy, stage D removes it
    'rebrand_v94_sudo': dict(run=rebrand_v94_sudo, timeout=1800, mutations={}),  # rebrand-legacy, stage D removes it
    'xray_cold_start': dict(run=xray_cold_start, timeout=1500, mutations={}),
}
ORDER = ['runner_upgrade', 'runner_incidents', 'ssh_guard_fresh', 'ssh_guard_switch', 'ssh_guard_upgrade', 'ssh_guard_foreign',
         'ssh_guard_removed', 'ssh_guard_ports', 'ssh_guard_interrupt', 'ssh_guard_queue', 'protocols', 'inbound_isolation', 'tt_metrics_upgrade', 'tt_certificate_takeover', 'reality_target',
         'vless_hot_clients', 'tt_component_update', 'tt_update_rollback', 'awg_update_rollback',
         'tt_update_window', 'awg_update_window',
         'upgrade_rollback', 'reboot']
