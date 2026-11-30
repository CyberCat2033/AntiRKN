#!/usr/bin/env python3
"""Client egress following an edited inbound, on a disposable regression VM.

Usage: python3 tool/test_egress_follow_vm.py [--keep-vm]

Needs the cached Ubuntu image, golden disk and 3x-ui archive of
tool/vm_regression.py. Runs inside a private user+network namespace.

One VM plays both servers. Server B owns a managed VLESS REALITY inbound
turned into a relay (its traffic leaves directly); server A's client egress
goes through that inbound, reached at the host gateway (10.0.2.2) and a
QEMU port forward back into the VM, so the runner does not see its own
address. The script makes the RPC calls of the app's EgressFollower: issue
the service client on B, apply the link with its origin on A, edit B's
inbound (port, then SNI, then REALITY keys), read the current link and apply
it on A only when it differs.

Probes target 1.1.1.1:8080/tcp and 1.1.1.1:8053/udp, DNATed inside the VM to
a host echo; the egress probe's www.gstatic.com:80 and 1.1.1.1:53 are sent
to host HTTP/DNS responders. UUIDs, keys and links stay in memory; the
report holds check names only.
"""
import datetime
import json
from pathlib import Path
import sys
import time
import traceback

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_relay_inbound_vm as relay  # noqa: E402

if __name__ == '__main__':
    relay.enter_private_network()

from test_relay_inbound_vm import (  # noqa: E402
    lib, remote, check, exit_is, specs, setup, Fixture, LabelEcho, ExitNode, RESULTS, CheckFailed,
    PANEL_ID, WORKSPACE, USER, RELAY_ID, CLIENT_ID, DIRECT, VIA_EXIT, ECHO_TCP, ECHO_UDP, EXIT_TCP, EXIT_UDP)
import secrets  # noqa: E402

GATEWAY = '10.0.2.2'
# lib.TCP_FORWARDS: host 42443 -> guest 2443, host 42445 -> guest 2445.
BEFORE, AFTER = (2443, 42443), (2445, 42445)
SOURCE = 'server-A'
ORIGIN = dict(server='server-B', panelId=PANEL_ID, inboundId=None)
NAME = 'B · relay'
# Public: Xray 26 freedom refuses reserved ranges after resolving.
PROBE_HOST_IP = '1.0.0.1'


def vless_apply(fx, resources, users):
    payload = dict(version=1, workspaceId=WORKSPACE, panelId=PANEL_ID, resources=resources, users=users)
    plan = fx.rpc(dict(version=1, action='vless_plan', id=PANEL_ID, payload=json.dumps(payload)))
    if plan.get('code') != 'ok':
        return plan.get('code')
    job = fx.rpc.run_job(dict(version=1, action='submit', id=secrets.token_hex(16), kind='vless_apply',
                              count=len(resources) + 2, interval=1, payload=json.dumps(payload),
                              fingerprint=plan['vlessPlan']['fingerprint']), timeout=300)
    return job['status']


def without_name(uri):
    return uri.split('#', 1)[0]


def access_link(fx, inbound_id, external_port):
    """egress_access_link, as EgressFollower reads it on server B."""
    response = fx.rpc(dict(version=1, action='egress_access_link', payload=json.dumps(dict(
        panelId=PANEL_ID, inboundId=inbound_id, source=SOURCE, endpoint=GATEWAY, externalPort=external_port))))
    return response.get('code'), (response.get('egress') or {}).get('uri')


def egress_apply(fx, uri, origin):
    """egress_apply on server A with the link and where it came from."""
    state = fx.rpc(dict(version=1, action='egress_state'))['egress']
    payload = dict(panelId=PANEL_ID, enabled=True, uri=uri, socksPort=0, observedHash=state['observedHash'])
    if origin is not None:
        payload['origin'] = origin
    status, job = fx.job('egress_plan', 'egress_apply', payload, 'egress')
    if status != 'succeeded':
        print('    egress_apply: %s %s' % (status, lib.codes(job) if job else ''), flush=True)
    return status, job


def probe_targets(exit_node):
    """The egress probe's own targets reach the host responders directly."""
    remote("grep -q ' www.gstatic.com$' /etc/hosts || echo '%s www.gstatic.com' >> /etc/hosts" % PROBE_HOST_IP)
    remote('iptables -t nat -A OUTPUT -d %s -p tcp --dport 80 -j DNAT --to-destination %s:%d'
           % (PROBE_HOST_IP, GATEWAY, exit_node.http.server_address[1]))
    remote('iptables -t nat -A OUTPUT -d 1.1.1.1 -p udp --dport 53 -j DNAT --to-destination %s:%d'
           % (GATEWAY, exit_node.dns.getsockname()[1]))


PROBE_STEPS = r"""
import os,socket,subprocess,tempfile,time,secrets
from pathlib import Path
from egress_config import parse_link
from egress_probe import socks,BINARY
out=parse_link(json.load(sys.stdin))['outbound']
with socket.socket() as sock:
 sock.bind(('127.0.0.1',0));port=sock.getsockname()[1]
config=dict(log=dict(loglevel='none'),inbounds=[dict(listen='127.0.0.1',port=port,protocol='socks',settings=dict(auth='noauth',udp=True,ip='127.0.0.1'))],outbounds=[out])
r={}
with tempfile.TemporaryDirectory(dir='/var/lib/antirkn-runner') as t:
 path=Path(t)/'c.json';path.write_text(json.dumps(config))
 pr=subprocess.Popen([str(BINARY),'run','-config',str(path)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,env={**os.environ,'XRAY_LOCATION_ASSET':str(BINARY.parent)})
 try:
  for _ in range(80):
   try:
    with socket.create_connection(('127.0.0.1',port),timeout=.2):break
   except OSError:time.sleep(.1)
  try:
   c,_=socks(port,1,'www.gstatic.com',80)
   with c:
    c.settimeout(8);c.sendall(b'GET /generate_204 HTTP/1.1\r\nHost: www.gstatic.com\r\nConnection: close\r\n\r\n');r['tcp']=repr(c.recv(40))
  except Exception as e:r['tcp']=type(e).__name__+':'+str(e)[:80]
  try:
   c,bound=socks(port,3,'0.0.0.0',0)
   with c,socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as u:
    u.settimeout(8);q=b'\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x07example\x03com\x00\x00\x01\x00\x01'
    u.sendto(b'\x00\x00\x00\x01'+socket.inet_aton('1.1.1.1')+b'\x00\x35'+q,('127.0.0.1' if bound[0] in ('0.0.0.0','::') else bound[0],bound[1]))
    a,_=u.recvfrom(4096);r['udp']=repr(a[:12])
  except Exception as e:r['udp']=type(e).__name__+':'+str(e)[:80]
 finally:pr.terminate();pr.wait(timeout=5)
print(json.dumps(r))
"""


def diagnose(fx, link):
    """Which hop of the chain fails: printed codes only, no secrets."""
    def step(label, source):
        result = remote('python3 -c ' + __import__('shlex').quote(source), check=False, timeout=30)
        print('    diag %s: rc=%d %s' % (label, result.returncode, result.stdout.decode().strip()[-120:]
                                          or result.stderr.decode().strip()[-160:]), flush=True)
    step('hairpin_tcp', "import socket;socket.create_connection(('10.0.2.2',%d),timeout=5);print('ok')" % BEFORE[1])
    step('guest_tcp', "import socket;socket.create_connection(('127.0.0.1',%d),timeout=5);print('ok')" % BEFORE[0])
    step('hosts', "import socket;print(socket.gethostbyname('www.gstatic.com'))")
    step('http_direct', "import socket;s=socket.create_connection(('www.gstatic.com',80),timeout=5);"
         "s.sendall(b'GET /generate_204 HTTP/1.1\\r\\nHost: www.gstatic.com\\r\\n\\r\\n');print(s.recv(64)[:16])")
    step('dns_direct', "import socket;u=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);u.settimeout(5);"
         "u.sendto(b'\\x12\\x34\\x01\\x00\\x00\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x07example\\x03com\\x00\\x00\\x01\\x00\\x01',('1.1.1.1',53));"
         "print(len(u.recvfrom(512)[0]))")
    print('    diag link_echo: %s' % fx.exit_of(link), flush=True)
    print('    diag probe: %s' % fx.vm(PROBE_STEPS, link), flush=True)
    print('    diag xray_log: %s' % remote("tail -5 /usr/local/x-ui/access.log /usr/local/x-ui/error.log 2>/dev/null | tail -8",
                                          check=False).stdout.decode()[-600:], flush=True)


def xray_pid():
    return remote("pgrep -f 'xray-linux-amd64 -c' | head -1", check=False).stdout.decode().strip()


def scenario(fx, exit_node):
    marker = lambda rid: 'AntiRKN:%s:%s' % (WORKSPACE, rid)
    R, C = fx.row(marker(RELAY_ID)), fx.row(marker(CLIENT_ID))
    origin = dict(ORIGIN, inboundId=R['id'])
    user_uuid = fx.vm("from vless import client_id;print(json.dumps(client_id(%r,%r,%r)))" % (WORKSPACE, CLIENT_ID, USER['id']))
    client_uri = fx.user_link(C['remark'], user_uuid, 2444)

    # A relay needs an exit to bypass: the host exit first, as in the app.
    status, _ = fx.egress(exit_node.link)
    check(status == 'succeeded', 'egress_via_host_exit')
    exit_is(fx, client_uri, VIA_EXIT, 'catalogue_via_host_exit')
    status, _ = fx.relay(R['id'], True)
    check(status == 'succeeded', 'b_inbound_is_relay')

    # B issues A's service client; the read-only link equals the issued one.
    payload = dict(panelId=PANEL_ID, source=SOURCE, inboundId=R['id'], endpoint=GATEWAY, externalPort=BEFORE[1])
    status, job = fx.job('egress_access_plan', 'egress_access', payload, 'egress')
    check(status == 'succeeded', 'b_issues_service_client')
    issued = fx.rpc(dict(version=1, action='egress_access_read', id=job['id']))['egress']['uri']
    code, first = access_link(fx, R['id'], BEFORE[1])
    check(code == 'ok' and first == without_name(issued) and '#' not in first, 'b_current_link_equals_issued')

    # A goes out through B's inbound, remembering where the link came from.
    status, _ = egress_apply(fx, first + '#' + NAME.replace(' ', '%20'), origin)
    if status != 'succeeded':
        diagnose(fx, first)
    check(status == 'succeeded', 'a_egress_through_b_inbound')
    state = fx.rpc(dict(version=1, action='egress_state'))['egress']
    check(state['origin'] == origin and without_name(state['uri']) == first, 'a_state_keeps_origin')
    exit_is(fx, client_uri, DIRECT, 'catalogue_through_b_relay')

    # A client-only edit of B: same link, nothing for A to do.
    pid = xray_pid()
    users = [USER, dict(id='d' * 32, enabled=True)]
    check(vless_apply(fx, specs(), users) == 'succeeded', 'b_client_only_edit')
    code, same = access_link(fx, R['id'], BEFORE[1])
    check(code == 'ok' and same == first, 'client_edit_keeps_link')
    pid = xray_pid()
    access_link(fx, R['id'], BEFORE[1])
    check(xray_pid() == pid, 'link_read_does_not_restart_xray')

    # The owner's case: B's inbound is reconfigured. Each edit changes the
    # link while the client keeps its UUID, A's old link stops working, and
    # the follower's update (same name and origin) brings traffic back.
    def relay_spec(**change):
        resources = specs(relay_port=AFTER[0])
        resources[0].update(change)
        return resources

    def edit_and_follow(name, resources, previous, expected):
        check(vless_apply(fx, resources, users) == 'succeeded', name + '_edited')
        code, current = access_link(fx, R['id'], AFTER[1])
        check(code == 'ok', name + '_service_client_survives')
        check(current != previous and current.split('@')[0] == previous.split('@')[0]
              and all(part in current for part in expected), name + '_link_changed_same_client')
        state = fx.rpc(dict(version=1, action='egress_state'))['egress']
        check(without_name(state['uri']) != current, name + '_a_is_behind')
        exit_is(fx, client_uri, None, name + '_stale_exit_breaks_traffic')
        status, _ = egress_apply(fx, current + '#' + NAME.replace(' ', '%20'), origin)
        check(status == 'succeeded', name + '_a_follows_new_link')
        state = fx.rpc(dict(version=1, action='egress_state'))['egress']
        check(without_name(state['uri']) == current and state['origin'] == origin
              and state['phase'] == 'applied', name + '_a_state_on_new_link')
        exit_is(fx, client_uri, DIRECT, name + '_traffic_restored')
        return current

    def query(uri, key):
        from urllib.parse import parse_qs, urlsplit
        return parse_qs(urlsplit(uri).query)[key][0]

    port_link = edit_and_follow('port', relay_spec(), first, [':%d?' % AFTER[1]])
    sni_link = edit_and_follow('sni', relay_spec(sni='second.test'), port_link, ['sni=second.test'])
    keys_link = edit_and_follow('reality_keys', relay_spec(sni='second.test', realitySeed='e' * 32), sni_link, [])
    check(query(keys_link, 'pbk') != query(sni_link, 'pbk') and query(keys_link, 'sid') != query(sni_link, 'sid')
          and query(keys_link, 'sni') == 'second.test', 'reality_keys_changed_in_link')
    check(fx.rpc(dict(version=1, action='egress_check', id=PANEL_ID)).get('code') == 'ok', 'a_egress_check_ok')

    # Another source never gets this client's link.
    response = fx.rpc(dict(version=1, action='egress_access_link', payload=json.dumps(dict(
        panelId=PANEL_ID, inboundId=R['id'], source='server-C', endpoint=GATEWAY, externalPort=AFTER[1]))))
    check(response.get('code') == 'missing', 'other_source_missing')


def isolated_base():
    """A private fixture directory: another run may hold the shared one."""
    import shutil
    import subprocess
    # A worktree shares the main checkout's fixtures (artifacts/ is ignored).
    common = subprocess.check_output(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                                     cwd=lib.ROOT, text=True).strip()
    shared = Path(common).parent / 'artifacts/regression-vm'
    if 'ANTIRKN_REGRESSION_DIRECTORY' in __import__('os').environ or not (shared / 'golden.qcow2').exists():
        return
    own = Path(__file__).resolve().parent.parent / 'artifacts/egress-follow-vm'
    own.mkdir(mode=0o700, parents=True, exist_ok=True)
    for name in ('client', 'client.pub', 'host', 'host.pub', 'credentials.json', 'known_hosts', 'fingerprint'):
        if not (own / name).exists():
            shutil.copy2(shared / name, own / name)
    for name in ('golden.qcow2', 'ubuntu.img', 'protocols-tls'):
        if not (own / name).exists():
            (own / name).symlink_to(shared / name)
    # The shared cache may hold another branch's panel under the plain name:
    # link the archive whose digest this branch pins.
    import runpy
    pinned = runpy.run_path(str(lib.ROOT / 'server/runner/panel_release.py'))['RELEASE']['sha256']
    cache = own / 'cache'
    cache.mkdir(mode=0o700, exist_ok=True)
    for item in (shared / 'cache').iterdir():
        if item.name != 'panel.tar.gz' and not (cache / item.name).exists():
            (cache / item.name).symlink_to(item)
    panel = cache / 'panel.tar.gz'
    if not panel.exists():
        match = next((item for item in sorted((shared / 'cache').glob('panel*.tar.gz'))
                      if lib.sha256_file(item) == pinned), None)
        if match is not None:
            panel.symlink_to(match)
    lib.BASE, lib.CACHE, lib.RUNS = own, cache, own / 'runs'


def main():
    isolated_base()
    bundle = lib.current_bundle()
    lib.ensure_image()
    lib.fixture('panel')
    run_dir = lib.RUNS / ('egress-follow-' + datetime.datetime.now().strftime('%Y%m%d-%H%M%S'))
    run_dir.mkdir(mode=0o700, parents=True)
    vm = lib.Vm()
    fx = Fixture(bundle)
    status, error = 'PASS', None
    started = time.monotonic()
    try:
        lib.ensure_golden(vm)
        vm.start(lib.new_overlay('egress-follow', lib.BASE / 'golden.qcow2'))
        with lib.EchoFixtures(lib.BASE / 'protocols-tls'), LabelEcho(DIRECT, ECHO_TCP, ECHO_UDP), \
                LabelEcho(VIA_EXIT, EXIT_TCP, EXIT_UDP), ExitNode(run_dir) as exit_node:
            setup(fx, bundle)
            probe_targets(exit_node)
            scenario(fx, exit_node)
    except CheckFailed as failure:
        status, error = 'FAIL', str(failure)
    except BaseException as failure:
        status, error = 'ERROR', type(failure).__name__ + ': ' + str(failure)[:300]
        traceback.print_exc(limit=4)
    finally:
        if status != 'PASS':
            try:
                lib.collect_diagnostics(lib.Ctx('egress-follow', run_dir, bundle), error)
            except Exception:
                pass
        if '--keep-vm' not in sys.argv:
            vm.stop()
    report = dict(git_head=lib.git_head(), runner_release=bundle['release'], runner_version=bundle['version'],
                  status=status, error=error, seconds=round(time.monotonic() - started, 1), checks=RESULTS)
    (run_dir / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
    print('%s (%d checks), report %s' % (status, len(RESULTS), run_dir / 'report.json'))
    return 0 if status == 'PASS' else 1


if __name__ == '__main__':
    sys.exit(main())
