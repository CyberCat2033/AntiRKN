#!/usr/bin/env python3
"""Private SSH RPC and durable diagnostic worker. No user-supplied commands."""
import fcntl
import json
import shutil
import os
import re
from pathlib import Path
import signal
import sqlite3
import sys
import time
import threading
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parent))
from contract import SCHEMA, validate_request


class _Lazy:
    """A module attribute imported on first use.

    Every RPC is a fresh process; importing all protocol modules (ssl, urllib,
    tarfile, ...) cost more than a status poll itself. Tests can still patch
    ``runner.<name>``.
    """
    __slots__ = ('module', 'name')

    def __init__(self, module, name):
        self.module, self.name = module, name

    def resolve(self):
        import importlib
        return getattr(importlib.import_module(self.module), self.name)

    def __call__(self, *args, **kwargs):
        return self.resolve()(*args, **kwargs)

    def __getattr__(self, attr):
        return getattr(self.resolve(), attr)

    # Class attributes patched through the proxy land on the real class.
    def __setattr__(self, attr, value):
        if attr in _Lazy.__slots__:
            object.__setattr__(self, attr, value)
        else:
            setattr(self.resolve(), attr, value)

    def __delattr__(self, attr):
        delattr(self.resolve(), attr)


discover_panel = _Lazy('panel_discovery', 'discover')
connect_existing = _Lazy('panel_discovery', 'connect_existing')
external_access = _Lazy('panel_discovery', 'external_access')
ComponentInstaller = _Lazy('components', 'ComponentInstaller')
ComponentPreparer = _Lazy('components', 'ComponentPreparer')
ProtocolRemoval = _Lazy('protocol_remove', 'ProtocolRemoval')
protocol_removal_plan = _Lazy('protocol_remove', 'plan')
SshHardenJob = _Lazy('ssh_harden', 'SshHardenJob')
ssh_harden_plan = _Lazy('ssh_harden', 'plan')
InboundRemove = _Lazy('inbound_remove', 'InboundRemove')
inbound_removal_plan = _Lazy('inbound_remove', 'plan')
ObservedInboundEdit = _Lazy('observed_inbounds', 'ObservedInboundEdit')
inbound_snapshot = _Lazy('observed_inbounds', 'snapshot')
inbound_plan = _Lazy('observed_inbounds', 'plan')
stage_payload = _Lazy('observed_inbounds', 'stage_payload')
AptJob = _Lazy('apt', 'AptJob')
apt_plan = _Lazy('apt', 'plan')
PanelInstaller = _Lazy('panel', 'PanelInstaller')
access_for = _Lazy('panel', 'access_for')
install_cli = _Lazy('panel', 'install_cli')
PanelUpdate = _Lazy('panel_update', 'PanelUpdate')
panel_update_plan = _Lazy('panel_update', 'plan')
ExternalAwgEdit = _Lazy('awg_external', 'ExternalAwgEdit')
awg_discovery = _Lazy('awg_external', 'discovery')
awg_snapshot = _Lazy('awg_external', 'public_snapshot')
awg_external_plan = _Lazy('awg_external', 'plan')
TtApply = _Lazy('tt', 'TtApply')
tt_plan = _Lazy('tt', 'plan')
tt_state = _Lazy('tt', 'state')
tt_defaults = _Lazy('tt', 'defaults')
ExternalTtEdit = _Lazy('tt_external', 'ExternalTtEdit')
tt_discovery = _Lazy('tt_external', 'discovery')
tt_snapshot = _Lazy('tt_external', 'public_snapshot')
tt_external_plan = _Lazy('tt_external', 'plan')
CertificateJob = _Lazy('tt_certificates', 'CertificateJob')
tt_certificates = _Lazy('tt_certificates', 'inventory')
tt_certificate_plan = _Lazy('tt_certificates', 'plan')
AwgApply = _Lazy('awg', 'AwgApply')
awg_plan = _Lazy('awg', 'plan')
awg_state = _Lazy('awg', 'state')
awg_defaults = _Lazy('awg', 'defaults')
VlessApply = _Lazy('vless', 'VlessApply')
parse_payload = _Lazy('vless', 'parse_payload')
vless_plan = _Lazy('vless', 'plan')
vless_state = _Lazy('vless', 'state')
panel_for = _Lazy('vless', 'panel_for')
panel_call = _Lazy('vless', 'panel_call')
ComponentUpgradeJob = _Lazy('component_upgrade', 'ComponentUpgradeJob')
component_upgrade_plan = _Lazy('component_upgrade', 'plan')


def _load_errors():
    """Bind the protocol exception classes for handlers that catch them."""
    global VlessError, PanelError, AptError, ComponentError, ComponentUpgradeError
    global RemovalError, SshHardenError, TtError, AwgError
    from vless import VlessError
    from panel import PanelError
    from apt import AptError
    from components import ComponentError
    from component_upgrade import ComponentUpgradeError
    from protocol_remove import RemovalError
    from ssh_harden import SshHardenError
    from tt_common import TtError
    from awg import AwgError

STATE = Path('/var/lib/antirkn-runner')
HEARTBEAT_INTERVAL = 3
ALIVE_WITHIN = 15  # The app's "runner alive" indicator.
STALE_AFTER = 30  # A worker silent this long has stopped, if it holds no lock.
BOOT_GRACE = 120  # After boot the unit may start after the first SSH call.
MAX_STEP_CRASHES = 3  # Then the job is parked, not retried until StartLimit.
RETAIN_SECONDS = 30 * 86400
# Rows that later code reads back by id as ownership or result records.
RETAINED_KINDS = ('panel_install', 'component_install', 'panel_update', 'ssh_harden',
                  'component_upgrade_apply', 'egress_access', 'egress_apply', 'relay_apply')
# Per-job work directories of installs and updates (prefix order matters:
# 'panel-' would also match 'panel-update-', 'component-' 'component-prepare-').
WORK_PREFIXES = (('panel-update-', 'panel_update'), ('component-prepare-', 'component_prepare'),
                 ('component-', 'component_install'), ('panel-', 'panel_install'))
WORK_KINDS = tuple(kind for _, kind in WORK_PREFIXES)
WORK_EXPIRED = 'expired'
RESUME_SECONDS = 7 * 86400  # A failed install keeps its downloads for a resume this long.
SWEEP_INTERVAL = 900
# Jobs that run apt-get themselves (tt_certificate installs certbot).
GUARD_APT_KINDS = ('apt_update', 'apt_upgrade', 'tt_certificate')
TABLES = (
    'CREATE TABLE IF NOT EXISTS jobs (id TEXT PRIMARY KEY, request TEXT NOT NULL, status TEXT NOT NULL, checkpoint INTEGER NOT NULL, sequence INTEGER NOT NULL, cancel INTEGER NOT NULL, created REAL NOT NULL)',
    'CREATE TABLE IF NOT EXISTS events (id TEXT NOT NULL, sequence INTEGER NOT NULL, event TEXT NOT NULL, PRIMARY KEY(id,sequence))',
    'CREATE TABLE IF NOT EXISTS health (id INTEGER PRIMARY KEY, heartbeat REAL NOT NULL)',
    'CREATE TABLE IF NOT EXISTS vless_resources (id TEXT PRIMARY KEY, data TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS tt_resources (id TEXT PRIMARY KEY, data TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS awg_resources (id TEXT PRIMARY KEY, data TEXT NOT NULL)',
    'CREATE TABLE IF NOT EXISTS revoked_clients (workspace TEXT NOT NULL, user TEXT NOT NULL, PRIMARY KEY(workspace,user))',
    'CREATE TABLE IF NOT EXISTS step_crashes (id TEXT PRIMARY KEY, checkpoint INTEGER NOT NULL, attempts INTEGER NOT NULL)',
)
TABLE_NAMES = frozenset(statement.split()[5] for statement in TABLES)
INPUT_PROMPT = '__ANTIRKN_RUNNER_INPUT__'


def strict_json(raw):
    def pairs(entries):
        result = {}
        for key, value in entries:
            if key in result:
                raise ValueError('invalid')
            result[key] = value
        return result
    return json.loads(raw, object_pairs_hook=pairs)


class ClearIncomplete(Exception):
    """Some resources could not be cleaned; the others were."""


# Kinds whose failed resource step is undone on the server by task.recover().
RECOVERABLE_KINDS = ('awg_apply', 'awg_external_edit', 'tt_apply', 'tt_external_edit', 'vless_apply')


def clear_managed_clients(store):
    """Drop clients and peers that AntiRKN does not own from managed resources.

    Each resource is handled on its own: a failure no longer hides behind
    ``ok`` nor stops the remaining resources, and a record's hash follows the
    file as soon as it is written, so a failed reload cannot leave the
    resource in a permanent adoption conflict."""
    import vless
    cleared, failed = 0, False

    def records(table):
        nonlocal failed
        try:
            return {r['id']: json.loads(r['data']) for r in store.db.execute('SELECT * FROM ' + table)}
        except (sqlite3.Error, ValueError):
            failed = True
            return {}

    def save(table, res_id, record):
        with store.db:
            store.db.execute('UPDATE ' + table + ' SET data=? WHERE id=?', (vless.canonical(record), res_id))

    # 1. VLESS resources
    from egress_access import clients_for
    panels = {}
    for res_id, r in records('vless_resources').items():
        panels.setdefault(r.get('panelId'), []).append((res_id, r))
    for panel_id, items in panels.items():
        try:
            api = panel_for(store, panel_id)
            inbounds = api.call('/panel/api/inbounds/list')
        except Exception:
            failed = True
            continue
        restart = False
        for res_id, r in items:
            try:
                if r.get('adopted'):
                    source_id = int(r['spec']['adoption']['sourceId'])
                    row = next((x for x in inbounds if x['id'] == source_id), None)
                else:
                    row = vless.locate(inbounds, r['workspaceId'], res_id)
                if row is None:
                    continue
                settings = vless.object_field(row.get('settings') or '{}')
                clients_list = settings.get('clients') or []
                ours = {c['uuid'] for c in r.get('clients', []) if c.get('uuid')} | {c['id'] for c in r.get('clients', []) if c.get('id')}
                ours.update(c['id'] for c in clients_for(row))
                kept = [c for c in clients_list if (c.get('id') in ours or c.get('uuid') in ours)]
                if len(kept) == len(clients_list):
                    continue
                settings['clients'] = kept
                wanted = dict(row)
                wanted['settings'] = vless.canonical(settings)
                # Only the dropped clients are touched (removed from this
                # inbound alone when another one shares them).
                from panel_clients import converge
                detail = converge(api, row['id'], wanted, before=row)
                restart = True
                cleared += len(clients_list) - len(kept)
                # Hash the panel's own readback, as VlessApply does.
                r['observedHash'] = vless.digest(vless.normal(detail))
                save('vless_resources', res_id, r)
            except Exception:
                failed = True
        if restart:
            try:
                api.call('/panel/api/server/restartXrayService', {})
                deadline = time.monotonic() + 20
                while True:
                    st = api.call('/panel/api/server/status')
                    if isinstance(st, dict) and isinstance(st.get('xray'), dict) and st['xray'].get('state') == 'running':
                        break
                    if time.monotonic() >= deadline:
                        raise ValueError('xray')
                    time.sleep(0.25)
            except Exception:
                failed = True

    # 2. AmneziaWG and 3. TrustTunnel: the protocol modules own their files
    # and adopted sources (awg.drop_foreign, tt.drop_foreign). Each saves the
    # record's hash right after its write, before the live reload.
    import awg
    import tt
    for table, module in (('awg_resources', awg), ('tt_resources', tt)):
        for res_id, r in records(table).items():
            try:
                cleared += module.drop_foreign(store, res_id, r, lambda record, t=table, i=res_id: save(t, i, record))
            except Exception:
                failed = True

    if failed:
        raise ClearIncomplete(cleared)
    return dict(cleared=cleared)


def cleanup_job_transients(directory, job_id):
    """Per-job files that are useless once the job succeeded (or was cancelled
    before any step). Failed and partially applied jobs keep theirs: resume
    reads them. Adoption intents are pruned by prune_adoption_intents."""
    if not job_id or not isinstance(job_id, str):
        return
    directory = Path(directory)
    for pattern in (f'vless-backup-{job_id}.json', f'awg-backup-{job_id}.json',
                    f'tt-backup-{job_id}.json', f'inbound-backup-{job_id}.json',
                    # Staged payloads may hold transport secrets.
                    f'inbound-request-{job_id}.json', f'inbound-removal-{job_id}.json',
                    f'apt-{job_id}.started', f'reboot-{job_id}.json',
                    f'reboot-{job_id}.lock', f'awg-intent-{job_id}-*.json',
                    f'tt-intent-{job_id}-*.json', f'upgrade-{job_id}*',
                    # Edit backups hold whole configs (server keys, PSKs,
                    # credentials); the egress intent holds the exit link.
                    f'awg-external-{job_id}.json', f'tt-external-{job_id}.json',
                    f'client-egress-{job_id}.json', f'tt-certificate-{job_id}.json',
                    # The relay intent holds the inbound rows (client UUIDs).
                    f'relay-{job_id}.json',
                    f'recover-{job_id}.json'):
        for p in directory.glob(pattern):
            try:
                if p.is_dir():
                    shutil.rmtree(str(p), ignore_errors=True)
                else:
                    p.unlink(missing_ok=True)
            except Exception:
                pass
    try:
        (directory / f'apt-{job_id}.started').unlink(missing_ok=True)
    except Exception:
        pass


def prune_adoption_intents(store):
    """Remove ``adopt-<job>-<resource>.*`` files no record still references.

    A record's own job intent stays: VLESS readback recovery and the AWG/TT
    "positively gone" check of older records read it. Intents of failed,
    partially applied or unsettled jobs stay for resume."""
    referenced = set()
    for table in ('vless_resources', 'awg_resources', 'tt_resources'):
        for (data,) in store.db.execute('SELECT data FROM ' + table):
            try:
                referenced.add(json.loads(data).get('jobId'))
            except (ValueError, AttributeError):
                continue
    for path in Path(store.directory).glob('adopt-*'):
        parts = path.name.split('-')
        if len(parts) < 3 or len(parts[1]) != 32 or parts[1] in referenced:
            continue
        row = store.db.execute('SELECT status FROM jobs WHERE id=?', (parts[1],)).fetchone()
        if row is None or row['status'] in ('succeeded', 'cancelled'):
            try:
                path.unlink()
            except OSError:
                pass


def checks_allow_resume(store, request, required=None):
    """A TrustTunnel/AmneziaWG update is checked from the device around the
    switch; a resume runs without anyone checking: never for a checked one,
    nor for an unchecked one that now needs checks (or armed a window).
    [required] caches upgrade_checks.required per component for one reply."""
    if request.get('kind') != 'component_install':
        return True
    import upgrade_checks
    from component_upgrade import window_record
    try:
        value = upgrade_checks.subject(request)
        if 'deviceCheck' in value or window_record(store.directory, request['id']):
            return False
        component = request['component']
        required = {} if required is None else required
        if component not in required:
            required[component] = upgrade_checks.required(store, component, 'component_install')
        return not required[component]
    except Exception:
        return False


RESUMABLE_KINDS = ('panel_install', 'panel_update', 'vless_apply', 'awg_apply', 'awg_external_edit',
                   'tt_apply', 'tt_external_edit', 'tt_certificate', 'component_install', 'component_prepare',
                   'protocol_remove',
                   'inbound_update', 'inbound_remove', 'egress_access', 'relay_apply')


def resumable(store, row, request, required=None):
    """Whether resume continues this job: the one rule of the resume action
    and of the job's "resumable", so the app offers Retry only when it can
    work. Another job running (busy) does not count: that passes."""
    kind = request['kind']
    if kind not in RESUMABLE_KINDS or row['status'] not in ('failed', 'partially_applied'):
        return False
    if row['checkpoint'] >= request['count']:
        return False  # Every step ran (a window rolled it back): a new attempt checks anew.
    if kind in WORK_KINDS and work_expired(store.directory, row['id'], kind):
        return False  # Its downloads and backups are gone: a new plan installs afresh.
    if kind == 'egress_access' and row['checkpoint'] > 0 and \
            not (store.directory / ('egress-access-' + row['id'] + '.json')).is_file():
        return False  # Its intent expired: a new plan issues new access.
    return checks_allow_resume(store, request, required)


def slim_finished_job(directory, job_id):
    """A finished install keeps its small records (ownership, plan) and drops
    archives, extracted trees, the Go toolchain and build cache (hundreds of
    MB per AmneziaWG build, kept forever before)."""
    if not job_id or not isinstance(job_id, str):
        return
    for prefix in ('component-prepare-', 'component-', 'panel-'):
        work = Path(directory) / (prefix + job_id)
        if not work.is_dir() or work.is_symlink():
            continue
        for child in work.iterdir():
            if child.is_file() and child.suffix == '.json':
                continue
            if child.is_dir() and not child.is_symlink():
                shutil.rmtree(str(child), ignore_errors=True)
            else:
                child.unlink(missing_ok=True)


def work_kind(name):
    """(job id, kind) of a per-job work directory name, or None."""
    for prefix, kind in WORK_PREFIXES:
        if name.startswith(prefix):
            job_id = name[len(prefix):]
            return (job_id, kind) if len(job_id) == 32 else None
    return None


def work_expired(directory, job_id, kind):
    prefix = next(p for p, k in WORK_PREFIXES if k == kind)
    return (Path(directory) / (prefix + job_id) / WORK_EXPIRED).exists()


def _left_no_effect(work, kind):
    """A failed job whose files serve only a resume: nothing of it is in effect."""
    if kind == 'component_install':
        return not (work / 'target.json').exists()
    if kind == 'component_prepare':
        return True  # It only fills its own directory and the release cache.
    if kind == 'panel_install':
        return not (work / 'ownership.json').exists()
    return not (work / 'switch-started').exists() and not (work / 'rollback-started').exists()


def expire_work(work, kind):
    """Drop what only a resume could use (downloads, builds, backups) and mark
    the job as no longer resumable. Small JSON records of installs stay."""
    for child in work.iterdir():
        if child.name == WORK_EXPIRED or kind != 'panel_update' and child.is_file() and child.suffix == '.json':
            continue
        if child.is_dir() and not child.is_symlink():
            shutil.rmtree(str(child), ignore_errors=True)
        else:
            child.unlink(missing_ok=True)
    from panel import atomic_file
    atomic_file(work / WORK_EXPIRED, b'1')


def last_change(db, job_id, created):
    """Time of a job's latest event (its creation when none is readable)."""
    last = db.execute('SELECT event FROM events WHERE id=? ORDER BY sequence DESC LIMIT 1', (job_id,)).fetchone()
    try:
        return float(json.loads(last[0])['timestamp']) if last else created
    except (ValueError, KeyError, TypeError):
        return created


def _scope(kind, raw):
    """What a newer job of the same kind replaces: the same component or panel."""
    try:
        request = json.loads(raw)
    except ValueError:
        request = {}
    return kind, request.get('component') or request.get('panelId') if isinstance(request, dict) else None


def slim_finished_jobs(store, now=None):
    """Free the work directories of installs and panel updates.

    Succeeded and cancelled jobs keep only small records. A failed job left
    nothing in effect but kept its downloads, builds and backups for a resume
    (hundreds of MB per AmneziaWG build or panel update): they go once a newer
    job of the same kind and target replaced it, or after RESUME_SECONDS."""
    now = time.time() if now is None else now
    newest = {}
    clause = ' OR '.join('request LIKE ?' for _ in WORK_PREFIXES)
    for row in store.db.execute('SELECT request, created FROM jobs WHERE ' + clause,
                                tuple('%"kind":"' + kind + '"%' for kind in WORK_KINDS)).fetchall():
        try:
            kind = json.loads(row['request']).get('kind')
        except (ValueError, AttributeError):
            continue
        if kind in WORK_KINDS:
            scope = _scope(kind, row['request'])
            newest[scope] = max(newest.get(scope, row['created']), row['created'])
    for work in Path(store.directory).iterdir():
        parsed = work_kind(work.name)
        if parsed is None or work.is_symlink() or not work.is_dir():
            continue
        job_id, kind = parsed
        row = store.db.execute('SELECT request, status, created FROM jobs WHERE id=?', (job_id,)).fetchone()
        if row is None:
            continue
        if row['status'] in ('succeeded', 'cancelled'):
            if kind == 'panel_update':
                # Its DB copy, Xray config and settings snapshot hold keys.
                shutil.rmtree(str(work), ignore_errors=True)
            else:
                slim_finished_job(store.directory, job_id)
        elif row['status'] == 'failed' and not (work / WORK_EXPIRED).exists() and _left_no_effect(work, kind) \
                and (newest.get(_scope(kind, row['request']), 0) > row['created']
                     or last_change(store.db, job_id, row['created']) < now - RESUME_SECONDS):
            expire_work(work, kind)


def worker_running(directory):
    """Whether some process holds the worker flock, read from /proc/locks.

    Probing with flock() itself could make a daemon that starts at that very
    moment fail its non-blocking lock and exit."""
    try:
        inode = os.stat(str(Path(directory) / 'worker.lock')).st_ino
    except FileNotFoundError:
        return False
    try:
        with open('/proc/locks') as stream:
            for line in stream:
                fields = line.split()
                if 'FLOCK' not in fields or '->' in fields:
                    continue
                for field in fields:
                    parts = field.split(':')
                    if len(parts) == 3 and parts[2].isdigit() and int(parts[2]) == inode:
                        return True
    except OSError:
        return True  # Unknown: never settle jobs a live worker may own.
    return False


# Synchronous RPCs of the SSH guard (ssh_guard.py), never jobs.
SSH_GUARD_ACTIONS = ('ssh_guard_state', 'ssh_guard_retry', 'ssh_guard_unban', 'ssh_guard_enable',
                     'ssh_guard_disable')
# A runner-side REALITY target search (tls_search.py): only its own files.
TLS_SEARCH_ACTIONS = ('tls_search_start', 'tls_search_read', 'tls_search_cancel')

class Store:
    def __init__(self, directory):
        self.directory = Path(directory)
        self.db = sqlite3.connect(str(self.directory / 'jobs.sqlite'), timeout=5)
        self.db.row_factory = sqlite3.Row
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('PRAGMA synchronous=FULL')
        self.db.execute('PRAGMA journal_size_limit=1048576')
        self.db.execute('PRAGMA wal_autocheckpoint=100')
        version = self.db.execute('PRAGMA user_version').fetchone()[0]
        if version not in (0, SCHEMA['version']):
            self.db.close()
            raise ValueError('incompatible')
        # Tables were added over releases under the same user_version, so check
        # them; a read keeps every RPC (status polls included) off the write lock.
        present = {r[0] for r in self.db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if version == 0 or not TABLE_NAMES <= present:
            with self.db:
                for statement in TABLES:
                    self.db.execute(statement)
                self.db.execute('PRAGMA user_version=1')

    def close(self):
        self.db.close()

    def event(self, job_id, code, progress, total):
        if code not in SCHEMA['events']:
            code = 'failed'
        sequence = self.db.execute('SELECT sequence FROM jobs WHERE id=?', (job_id,)).fetchone()[0] + 1
        event = dict(sequence=sequence, timestamp=time.time(), code=code, progress=progress, total=total)
        self.db.execute('UPDATE jobs SET sequence=? WHERE id=?', (sequence, job_id))
        self.db.execute('INSERT INTO events VALUES (?,?,?)', (job_id, sequence, json.dumps(event)))
        self.db.execute('DELETE FROM events WHERE id=? AND sequence<=?', (job_id, sequence - SCHEMA['maxEvents']))

    def checkpoint(self, job_id, number, code, total, progress=None):
        """Write the checkpoint and its event in the caller's transaction."""
        self.db.execute('UPDATE jobs SET checkpoint=? WHERE id=?', (number, job_id))
        self.event(job_id, code, number if progress is None else progress, total)

    def job(self, row, cursor=0, required=None):
        req = json.loads(row['request'])
        events = [json.loads(r[0]) for r in self.db.execute('SELECT event FROM events WHERE id=? AND sequence>? ORDER BY sequence', (row['id'], cursor))]
        return dict(id=row['id'], kind=req['kind'], count=req['count'], interval=req['interval'], status=row['status'], checkpoint=row['checkpoint'], sequence=row['sequence'], cancelRequested=bool(row['cancel']),
                    resumable=resumable(self, row, req, required), events=events)

    def response(self, code, jobs=None):
        row = self.db.execute('SELECT heartbeat FROM health WHERE id=1').fetchone()
        alive = row is not None and 0 <= time.time() - row[0] < ALIVE_WITHIN
        return dict(version=SCHEMA['version'], code=code, alive=alive, jobs=jobs or [])

    def request(self, request):
        # Job observation and cancellation only touch jobs.sqlite. They must
        # remain available while a probe or Xray watchdog owns the filesystem
        # lease during a slow panel call or service restart.
        # The SSH guard's actions touch only its own files and jail.
        # A search touches only its own files, never what the lock guards.
        if request.get('action') in ('status', 'list', 'cancel') + SSH_GUARD_ACTIONS + TLS_SEARCH_ACTIONS:
            return self._request(request)
        import connectivity_probe as probes
        import xray_transaction as upgrade
        # A scan is a slow read-only panel call; it never changes what the
        # operation lock guards, so it waits only for another scan.
        if request.get('action') == 'reality_scan':
            try:
                with probes.scan_lock(self):
                    return self._request(request)
            except probes.ProbeError as error:
                return self.response(error.code)
        try:
            with probes.operation_lock(self):
                action=request.get('action')
                if action in ('submit','resume','panel_cli','panel_connect','probe_begin') and upgrade.active(self):
                    return self.response('xray_check_busy')
                if action=='probe_end' and upgrade.holds_lease(self,request.get('id')):
                    return self.response('xray_check_busy')
                import upgrade_checks
                if action == 'probe_end' and upgrade_checks.held(self, request.get('id')):
                    return self.response('probe_busy')
                # A checked upgrade brings the live leases as its own checks.
                if action == 'submit' and probes.active(self) and not upgrade_checks.claims(self, request):
                    return self.response('probe_busy')
                return self._request(request)
        except probes.ProbeError as error:
            return self.response(error.code)

    def _request(self, request):
        req = validate_request(request)
        action = req['action']
        if action not in ('status', 'list', 'cancel') + SSH_GUARD_ACTIONS:
            _load_errors()
        if action in SSH_GUARD_ACTIONS:
            import ssh_guard
            try:
                if action == 'ssh_guard_state':
                    value = ssh_guard.public(self)
                elif action == 'ssh_guard_retry':
                    value = ssh_guard.request_retry(self)
                elif action == 'ssh_guard_unban':
                    value = ssh_guard.unban(self, req['address'])
                else:
                    value = ssh_guard.set_enabled(self, action == 'ssh_guard_enable')
                return {**self.response('ok'), 'sshGuard': value}
            except ssh_guard.GuardError as error:
                return self.response(error.code)
            except Exception:
                return self.response('ssh_guard_failed')
        if action in TLS_SEARCH_ACTIONS:
            import tls_search
            try:
                if action == 'tls_search_start':
                    value = tls_search.start(req['payload'])
                else:
                    if action == 'tls_search_cancel':
                        tls_search.cancel(req['id'])
                    value = tls_search.read(req['id'])
                return {**self.response('ok'), 'tlsSearch': value}
            except tls_search.SearchError as error:
                return self.response(error.code)
            except Exception:
                return self.response('failed')
        if action in ('egress_state', 'egress_plan', 'egress_check', 'egress_access_plan', 'egress_access_read',
                      'egress_access_link'):
            import client_egress as egress
            if action == 'egress_check' and self.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone():
                return self.response('busy')
            try:
                import egress_access
                if action == 'egress_access_plan': result = egress_access.plan(self, req)
                elif action == 'egress_access_read': result = egress_access.result(self, req['id'])
                elif action == 'egress_access_link': result = egress_access.current_link(self, req)
                elif action == 'egress_state': result = egress.public()
                elif action == 'egress_plan': result = egress.plan(self, req)
                else: result = egress.check(self, req['id'])
                return {**self.response('ok'), 'egress': result}
            except egress.EgressError as error:
                return self.response(error.code)
            except Exception:
                return self.response('egress_failed')
        if action in ('relay_state', 'relay_plan', 'relay_link'):
            import relay_inbound as relay
            try:
                if action == 'relay_state': result = relay.public(self)
                elif action == 'relay_plan': result = relay.plan(self, req)
                else: result = relay.link(self, req)
                return {**self.response('ok'), 'relay': result}
            except (relay.RelayError, VlessError) as error:
                return self.response(error.code if error.code in SCHEMA['codes'] else 'relay_failed')
            except Exception:
                return self.response('relay_failed')
        if action == 'component_upgrade_confirm':
            from component_upgrade import confirm_upgrade
            try:
                confirm_upgrade(self, req['id'])
                return self.response('ok')
            except ComponentUpgradeError as error:
                return self.response(error.code if error.code in SCHEMA['codes'] else 'upgrade_failed')
            except Exception:
                return self.response('upgrade_failed')
        if action in ('component_upgrade_commit', 'component_upgrade_abort'):
            import upgrade_checks
            try:
                (upgrade_checks.commit if action == 'component_upgrade_commit' else upgrade_checks.abort)(self, req)
                return self.response('ok')
            except ComponentUpgradeError as error:
                return self.response(error.code if error.code in SCHEMA['codes'] else 'upgrade_failed')
            except Exception:
                return self.response('upgrade_failed')
        if (action == 'submit' and req['kind'] in ('component_upgrade_apply', 'component_install') and
                self.db.execute('SELECT 1 FROM jobs WHERE id=?', (req['id'],)).fetchone() is None):
            import upgrade_checks
            try:
                upgrade_checks.admit(self, req)
            except ComponentUpgradeError as error:
                return self.response(error.code if error.code in SCHEMA['codes'] else 'upgrade_failed')
            except Exception:
                return self.response('upgrade_failed')
        if action == 'component_upgrade_check':
            try:
                res = component_upgrade_plan(self, req.get('component'), req.get('payload'))
                return {**self.response('ok'), 'componentUpgrade': res}
            except ComponentUpgradeError as error:
                return self.response(error.code if error.code in SCHEMA['codes'] else 'upgrade_failed')
            except Exception:
                return self.response('upgrade_failed')
        if action.startswith('xray_check_'):
            import xray_transaction as upgrade
            try:
                if action=='xray_check_plan': value=upgrade.plan(self,req['id'])
                elif action=='xray_check_latest': value=upgrade.latest(self,req['id'])
                elif action=='xray_check_status': value=upgrade.status(self,req)
                elif action=='xray_check_begin': value=upgrade.begin(self,req)
                else: value=upgrade.finish(self,req)
                return {**self.response('ok'),'xrayCheck':value}
            except upgrade.UpdateError as error:return self.response(error.code)
            except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError,VlessError,PanelError):
                return self.response('xray_check_failed')
        if action in ('probe_begin', 'probe_end'):
            import connectivity_probe as probes
            try:
                value = probes.begin(self, req) if action == 'probe_begin' else probes.end(self, req['id'])
                return {**self.response('ok'), 'connectionProbe': value}
            except probes.ProbeError as error:
                return self.response(error.code)
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError, VlessError):
                return self.response('probe_failed')
        if action == 'protocol_remove_plan':
            try:
                return {**self.response('ok'), 'removalPlan': protocol_removal_plan(req['protocol'])}
            except RemovalError as error:
                return self.response(error.code)
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError, VlessError):
                return self.response('protocol_remove_failed')
        if action in ('ssh_harden_plan', 'ssh_harden_status', 'ssh_harden_confirm', 'ssh_harden_commit', 'ssh_harden_abort'):
            try:
                if action == 'ssh_harden_plan':
                    return {**self.response('ok'), 'sshHardenPlan': ssh_harden_plan(self, req)}
                method = {'ssh_harden_status': SshHardenJob.status,
                          'ssh_harden_confirm': SshHardenJob.confirm,
                          'ssh_harden_commit': SshHardenJob.commit,
                          'ssh_harden_abort': SshHardenJob.abort}[action]
                result = method(self, req)
                if action in ('ssh_harden_commit', 'ssh_harden_abort'):
                    guard_sync(self)  # The SSH ports changed: the fail2ban jail follows them.
                return {**self.response('ok'), 'sshHardenResult': result}
            except SshHardenError as error:
                return self.response(error.code)
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                return self.response('ssh_harden_failed')
        if action == 'panel_update_plan':
            try:
                return {**self.response('ok'), 'panelUpdatePlan': panel_update_plan(self, req['id'])}
            except PanelError as error:
                return self.response(error.code)
            except Exception:
                return self.response('failed')
        if action == 'panel_connect':
            return {**self.response('ok'), 'panelAccess': connect_existing(req['payload']), 'panelVerified': True}
        if action == 'inbound_read':
            return {**self.response('ok'), 'inboundSnapshot': inbound_snapshot(self, req)}
        if action == 'inbound_plan':
            return {**self.response('ok'), 'inboundPlan': (inbound_removal_plan(self, req) if 'removals' in json.loads(req['payload']) else inbound_plan(self, req))}
        if action == 'apt_plan':
            try:
                return {**self.response('ok'), 'aptPlan': apt_plan()}
            except AptError as error:
                return self.response(error.code if error.code in SCHEMA['codes'] else 'apt_failed')
            except (OSError, ValueError, subprocess.SubprocessError):
                return self.response('apt_failed')
        if action == 'reality_scan':
            result = panel_call(self, req['id'], '/panel/api/server/scanRealityTarget',
                dict(target=req['target'], sni=req['sni'], xver='0', allowPrivate='false'), form=True)
            return {**self.response('ok'), 'realityScan': result}
        if action == 'panel_cli':
            install_cli()
            discovery, access = discover_panel(self)
            return {**self.response('ok'), 'panelDiscovery': discovery, 'panelAccess': access}
        if action == 'panel_discover':
            discovery, access = discover_panel(self)
            return {**self.response('ok'), 'panelDiscovery': discovery, 'panelAccess': access}
        if action == 'traffic_read':
            import traffic
            try:
                return {**self.response('ok'), 'traffic': traffic.read(self, req['id'])}
            except Exception:
                return self.response('traffic_failed')
        if action == 'tt_defaults':
            return {**self.response('ok'), 'tt': tt_defaults(self)}
        if action == 'tt_plan':
            return {**self.response('ok'), 'tt': tt_plan(self, req)}
        if action == 'tt_state':
            return {**self.response('ok'), 'tt': {'resources': tt_state(self, req['id'])}}
        if action == 'tt_discover':
            return {**self.response('ok'), 'tt': tt_discovery()}
        if action == 'tt_external_read':
            return {**self.response('ok'), 'tt': tt_snapshot(req['id'])}
        if action == 'tt_external_plan':
            return {**self.response('ok'), 'tt': tt_external_plan(req)}
        if action == 'tt_certificates':
            return {**self.response('ok'), 'tt': tt_certificates()}
        if action == 'tt_certificate_plan':
            return {**self.response('ok'), 'tt': tt_certificate_plan(req, self)}
        if action == 'submit' and req['kind'] == 'tt_apply':
            TtApply(self, req)
        if action == 'awg_discover':
            return {**self.response('ok'), 'awgExternal': awg_discovery()}
        if action == 'awg_external_read':
            return {**self.response('ok'), 'awgExternal': awg_snapshot(req['id'])}
        if action == 'awg_external_plan':
            return {**self.response('ok'), 'awgExternal': awg_external_plan(req)}
        if action == 'awg_defaults':
            return {**self.response('ok'), 'awgDefaults': awg_defaults(self)}
        if action == 'awg_plan':
            return {**self.response('ok'), 'awgPlan': awg_plan(self, req)}
        if action == 'awg_state':
            return {**self.response('ok'), 'awgState': awg_state(self, req['id'])}
        if action == 'submit' and req['kind'] == 'awg_apply':
            AwgApply(self, req)
        if action == 'vless_plan':
            return {**self.response('ok'), 'vlessPlan': vless_plan(self, req)}
        if action == 'vless_state':
            return {**self.response('ok'), 'vlessState': vless_state(self, req['id'])}
        if action == 'submit' and req['kind'] == 'vless_apply':
            payload = parse_payload(req['payload'])
            if req['count'] != len(payload['resources']) + 2 or req['interval'] != 1:
                raise VlessError()
        if action == 'panel_access':
            external = external_access()
            if external and external['id'] == req['id']:
                panel_for(self, req['id'])
                external = external_access() or external
                return {**self.response('ok'), 'panelAccess': external, 'panelVerified': True}
            row = self.db.execute("SELECT * FROM jobs WHERE id=? AND status='succeeded'", (req['id'],)).fetchone()
            if row is None:
                return self.response('missing')
            original = json.loads(row['request'])
            if original['kind'] != 'panel_install' or not PanelInstaller(self, original).owns():
                return self.response('conflict')
            try:
                PanelInstaller(self, original).assert_owned()
            except (PanelError, OSError):
                return self.response('conflict')
            access = access_for(req['id'], original['port'])
            # Upgrades replace the panel and/or its bundled Xray. Without this
            # the recorded versions stay at the install pins, the app's panel
            # verification fails forever and every VLESS change is deferred.
            from component_upgrade import installed_panel_versions, sync_installed_versions
            actual = installed_panel_versions()
            if actual and any(access.get(k) != v for k, v in actual.items()):
                sync_installed_versions()
                access = access_for(req['id'], original['port'])
            return {**self.response('ok'), 'panelAccess': access}
        if action in ('panel_plan', 'panel_verify', 'component_plan'):
            raise ValueError('invalid')  # Device-side operations, never arbitrary worker commands.
        if action == 'clear_managed_clients':
            # It rewrites the files and services that jobs own; never beside one.
            if self.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone():
                return self.response('busy')
            try:
                result = clear_managed_clients(self)
                return {**self.response('ok'), 'clearedClients': result}
            except Exception:
                return self.response('clear_managed_clients_failed')
        if action == 'list':
            if self.daemon_stopped():
                with self.db:
                    self.reap_stale_jobs()
            rows = self.db.execute('SELECT * FROM jobs ORDER BY created DESC LIMIT ?', (SCHEMA['pageSize'],)).fetchall()
            # Each listed job carries only its last event: when it last
            # changed and its outcome code, so a history shows time and
            # reason without a status read per job. The full timeline stays
            # with status. pageSize x 1 event keeps the reply small.
            required = {}  # Each component's installed files are read once per reply.
            return self.response('ok', [self.job(row, max(row['sequence'] - 1, 0), required) for row in rows])
        self.db.execute('BEGIN IMMEDIATE')
        try:
            stopped = self.daemon_stopped()
            if action != 'cancel' and stopped:
                self.reap_stale_jobs()
            row = self.db.execute('SELECT * FROM jobs WHERE id=?', (req['id'],)).fetchone()
            if action == 'submit':
                if req['kind'] == 'inbound_update' and (row is not None or not self.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone()):
                    req = stage_payload(self, req)
                encoded = json.dumps(req, sort_keys=True, separators=(',', ':'))
                if row is not None:
                    code = 'ok' if row['request'] == encoded else 'conflict'
                elif self.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone():
                    code = 'busy'
                elif self.db.execute('SELECT COUNT(*) FROM jobs').fetchone()[0] >= SCHEMA['maxJobs'] and not self.prune_jobs():
                    code = 'capacity'
                else:
                    self.db.execute('INSERT INTO jobs VALUES (?,?,?,0,0,0,?)', (req['id'], encoded, 'planned', time.time()))
                    self.event(req['id'], 'planned', 0, req['count'])
                    row = self.db.execute('SELECT * FROM jobs WHERE id=?', (req['id'],)).fetchone()
                    code = 'ok'
            elif row is None:
                code = 'missing'
            elif action == 'resume':
                original = json.loads(row['request'])
                if not resumable(self, row, original):
                    code = 'conflict'
                elif self.db.execute("SELECT 1 FROM jobs WHERE status IN ('planned','running')").fetchone():
                    code = 'busy'
                else:
                    self.db.execute("UPDATE jobs SET status='running', cancel=0 WHERE id=?", (req['id'],))
                    self.event(req['id'], 'recovered', row['checkpoint'], original['count'])
                    row = self.db.execute('SELECT * FROM jobs WHERE id=?', (req['id'],)).fetchone()
                    code = 'ok'
            elif action == 'cancel' and row['status'] not in SCHEMA['terminal']:
                if stopped:
                    # No worker will reach a step boundary: settle it here.
                    self.settle_stopped(row, cancel=True)
                elif not row['cancel']:
                    self.db.execute('UPDATE jobs SET cancel=1 WHERE id=?', (req['id'],))
                    self.event(req['id'], 'cancel_requested', row['checkpoint'], json.loads(row['request'])['count'])
                row = self.db.execute('SELECT * FROM jobs WHERE id=?', (req['id'],)).fetchone()
                code = 'ok'
            else:
                code = 'ok'
            jobs = [self.job(row, req.get('cursor', 0))] if row is not None else []
            self.db.commit()
            return self.response(code, jobs)
        except BaseException:
            self.db.rollback()
            raise

    def daemon_stopped(self):
        """True only when no worker runs: a stale heartbeat alone misreads a
        unit that is still starting after a reboot or restarting after a crash."""
        row = self.db.execute('SELECT heartbeat FROM health WHERE id=1').fetchone()
        if row is None or time.time() - row[0] <= STALE_AFTER:
            return False
        try:
            if float(Path('/proc/uptime').read_text().split()[0]) < BOOT_GRACE:
                return False
        except (OSError, ValueError, IndexError):
            pass
        return not worker_running(self.directory)

    def reap_stale_jobs(self):
        """Settle jobs of a stopped worker. Callers own the transaction."""
        cutoff = time.time() - STALE_AFTER
        rows = self.db.execute(
            "SELECT * FROM jobs WHERE status IN ('planned','running') AND (created < ? OR cancel=1)",
            (cutoff,)).fetchall()
        for r in rows:
            self.settle_stopped(r, cancel=bool(r['cancel']))

    def settle_stopped(self, row, cancel):
        """The one outcome of an unfinished job whose worker is stopped, for
        the reaper and a cancel alike: never "nothing happened" once earlier
        steps or a started apt unit changed the server. Callers own the
        transaction."""
        request = json.loads(row['request'])
        code = 'cancelled' if cancel else 'failed'
        if row['checkpoint'] > 0 and request['kind'] not in ('diagnostic', 'component_prepare'):
            status = 'partially_applied'  # Earlier steps changed the server.
        elif request['kind'] in ('apt_update', 'apt_upgrade') and (self.directory / ('apt-' + row['id'] + '.started')).exists():
            # Its transient apt unit runs on (or ran) without the worker.
            status, code = 'partially_applied', 'apt_interrupted'
        else:
            status = code
        self.db.execute('UPDATE jobs SET status=?, cancel=? WHERE id=?', (status, int(cancel or row['cancel']), row['id']))
        self.event(row['id'], code, row['checkpoint'], request['count'])

    def prune_jobs(self):
        """Free room for new jobs by forgetting old finished history.

        Only terminal jobs older than RETAIN_SECONDS go, never a kind whose row
        is an ownership/result record, nor the last job of a resource (its
        readback is confirmed through that row). Runs inside the caller's
        transaction. Returns whether a slot is free."""
        referenced = set()
        for table in ('vless_resources', 'awg_resources', 'tt_resources'):
            for (data,) in self.db.execute('SELECT data FROM ' + table):
                try:
                    referenced.add(json.loads(data).get('jobId'))
                except (ValueError, AttributeError):
                    continue
        keep = SCHEMA['maxJobs'] - SCHEMA['pageSize']
        total = self.db.execute('SELECT COUNT(*) FROM jobs').fetchone()[0]
        marks = ','.join('?' * len(SCHEMA['terminal']))
        removed = []
        for row in self.db.execute('SELECT id, request FROM jobs WHERE status IN (' + marks + ') AND created < ? ORDER BY created',
                                   (*SCHEMA['terminal'], time.time() - RETAIN_SECONDS)).fetchall():
            if total - len(removed) <= keep:
                break
            if row['id'] in referenced or json.loads(row['request']).get('kind') in RETAINED_KINDS:
                continue
            removed.append(row['id'])
        if total - len(removed) > keep:
            removed += self.prunable_records(total - len(removed) - keep, set(removed) | referenced)
        for job_id in removed:
            self.db.execute('DELETE FROM jobs WHERE id=?', (job_id,))
            self.db.execute('DELETE FROM events WHERE id=?', (job_id,))
            self.db.execute('DELETE FROM step_crashes WHERE id=?', (job_id,))
        for job_id in removed:
            cleanup_job_transients(self.directory, job_id)
            for prefix, _kind in WORK_PREFIXES:
                work = self.directory / (prefix + job_id)
                if work.is_dir() and not work.is_symlink():
                    shutil.rmtree(str(work), ignore_errors=True)
            (self.directory / ('egress-access-' + job_id + '.json')).unlink(missing_ok=True)
        return total - len(removed) < SCHEMA['maxJobs']

    def prunable_records(self, wanted, skip):
        """Old record jobs that later code no longer reads back, when the
        history is full of them: before, a server whose 1000 slots held only
        such rows refused every new job (capacity) for good.

        Kept: panel installs (the panel's identity), SSH hardening (its backups
        are matched by job id), the newest job and the newest succeeded job of
        each kind and target, unsettled jobs and upgrades whose directory
        still exists (an open or recent confirmation window)."""
        rows = self.db.execute("SELECT id, request, status, created FROM jobs WHERE status IN ('succeeded','failed','cancelled') "
                               "AND created < ? ORDER BY created", (time.time() - RETAIN_SECONDS,)).fetchall()
        newest = {}
        for row in self.db.execute('SELECT id, request, status, created FROM jobs ORDER BY created').fetchall():
            try:
                request = json.loads(row['request'])
                kind = request.get('kind')
            except (ValueError, AttributeError):
                continue
            scope = (kind, request.get('component') or request.get('panelId'))
            newest[scope] = row['id']
            if row['status'] == 'succeeded':
                newest[scope + ('succeeded',)] = row['id']
        protected = set(newest.values()) | skip
        chosen = []
        for row in rows:
            if len(chosen) >= wanted:
                break
            try:
                kind = json.loads(row['request']).get('kind')
            except (ValueError, AttributeError):
                continue
            if kind not in RETAINED_KINDS or kind in ('panel_install', 'ssh_harden') or row['id'] in protected \
                    or (self.directory / ('upgrade-' + row['id'])).exists():
                continue
            chosen.append(row['id'])
        return chosen

    def record_crash(self, job_id, checkpoint):
        """Count unexpected step crashes; return the attempts at this checkpoint."""
        with self.db:
            row = self.db.execute('SELECT checkpoint, attempts FROM step_crashes WHERE id=?', (job_id,)).fetchone()
            attempts = row['attempts'] + 1 if row is not None and row['checkpoint'] == checkpoint else 1
            self.db.execute('INSERT OR REPLACE INTO step_crashes VALUES (?,?,?)', (job_id, checkpoint, attempts))
        return attempts

    def park(self, job_id):
        """A step that keeps crashing needs a person, not a restart loop that
        ends with systemd giving up on the whole runner."""
        with self.db:
            row = self.db.execute('SELECT * FROM jobs WHERE id=?', (job_id,)).fetchone()
            if row is None or row['status'] in SCHEMA['terminal']:
                return
            self.db.execute("UPDATE jobs SET status='needs_attention' WHERE id=?", (job_id,))
            self.event(job_id, 'failed', row['checkpoint'], json.loads(row['request'])['count'])
            self.db.execute('DELETE FROM step_crashes WHERE id=?', (job_id,))

    def heartbeat(self):
        with self.db:
            self.db.execute('INSERT OR REPLACE INTO health VALUES (1,?)', (time.time(),))

    def finish(self, job_id, status, code, total):
        """Terminal status and its event, at the checkpoint the steps reached."""
        with self.db:
            progress = self.db.execute('SELECT checkpoint FROM jobs WHERE id=?', (job_id,)).fetchone()[0]
            self.db.execute('UPDATE jobs SET status=? WHERE id=?', (status, job_id))
            self.event(job_id, code, progress, total)
            self.db.execute('DELETE FROM step_crashes WHERE id=?', (job_id,))

    def recover_step(self, task, req, row, code, marker):
        """Undo a failed resource step on the server (task.recover). Restored:
        'failed', or 'partially_applied' when earlier steps of the job stay
        applied; untouched foreign state keeps the old statuses; a failed
        undo needs a person."""
        try:
            status = task.recover(row['checkpoint'])
        except TtError as error:
            if error.code == 'tt_busy':
                return 0.5  # The certificate watcher holds the lock; retry the undo.
            status = 'needs_attention'
        except Exception:
            # Codes and types only: upstream output may contain secrets.
            sys.stderr.write('[runner] %s recovery failed: %s\n' % (req['kind'], type(sys.exc_info()[1]).__name__))
            status = 'needs_attention'
        if status is None:
            status = 'partially_applied' if row['checkpoint'] > 0 else 'failed'
        self.finish(row['id'], status, code, req['count'])
        try:
            marker.unlink()
        except FileNotFoundError:
            pass
        return 0.1

    def recover(self):
        # Every admitted task defines recovery. Effectful steps verify owned
        # state before repeating a possibly completed API operation.
        with self.db:
            for row in self.db.execute("SELECT * FROM jobs WHERE status='running'").fetchall():
                self.event(row['id'], 'recovered', row['checkpoint'], json.loads(row['request'])['count'])

    def tick(self):
        # The heartbeat thread beats every HEARTBEAT_INTERVAL; an idle tick is
        # a read only (it used to commit a heartbeat four times a second).
        self.current = None
        row = self.db.execute("SELECT * FROM jobs WHERE status IN ('planned','running') ORDER BY created LIMIT 1").fetchone()
        if row is None:
            return 0.25
        _load_errors()
        req = validate_request(json.loads(row['request']))
        job_id = row['id']
        if req['kind'] in GUARD_APT_KINDS and not row['cancel'] and guard_apt_running(self):
            return 1  # Queued until the fail2ban install's apt-get ends.
        self.current = (job_id, row['checkpoint'])
        # Checkpointed steps record their own completion; the terminal status
        # is a separate commit. After a crash between the two the job resumes
        # with every step done: it succeeds without running a step past the end.
        pending = row['checkpoint'] < req['count']
        with self.db:
            if row['cancel'] and req['kind'] == 'diagnostic':
                self.db.execute("UPDATE jobs SET status='cancelled' WHERE id=?", (job_id,))
                self.event(job_id, 'cancelled', row['checkpoint'], req['count'])
                return 0.1
            if row['status'] == 'planned':
                self.db.execute("UPDATE jobs SET status='running' WHERE id=?", (job_id,))
                self.event(job_id, 'running', row['checkpoint'], req['count'])
        if row['status'] == 'planned':
            # A job may restart a service and with it the traffic counters:
            # they are read before its first step, once it shows as running
            # (2026-11-29: the reading kept jobs "queued" in the app).
            import traffic
            traffic.safe_sample(self)
        if req['kind'] in ('egress_apply', 'egress_access'):
            import client_egress as egress
            import egress_access
            task = egress.EgressApply(self, req) if req['kind'] == 'egress_apply' else egress_access.AccessApply(self, req)
            try:
                if row['cancel']:
                    if task.path.exists(): task.rollback()
                    status, code = 'cancelled', 'cancelled'
                else:
                    if pending:
                        task.step(row['checkpoint'])
                    if row['checkpoint'] + 1 < req['count']: return .1
                    status, code = 'succeeded', 'succeeded'
            except Exception as error:
                code = error.code if isinstance(error, egress.EgressError) else 'egress_failed'
                status = 'failed'
                if task.path.exists():
                    try: task.rollback()
                    except Exception:
                        status, code = 'needs_attention', 'egress_rollback_failed'
            self.finish(job_id, status, code, req['count'])
            if req['kind'] == 'egress_access':
                egress_access.settle(self, job_id, status)
            if req['kind'] == 'egress_apply' and status in ('succeeded', 'cancelled', 'failed'):
                # Applied or rolled back (egress jobs are not resumable): the
                # intent with the exit link is no longer needed.
                cleanup_job_transients(self.directory, job_id)
            return .1
        if req['kind'] == 'relay_apply':
            import relay_inbound as relay
            task = relay.RelayApply(self, req)
            try:
                if row['cancel']:
                    if task.path.exists(): task.rollback()
                    status, code = 'cancelled', 'cancelled'
                else:
                    if pending:
                        task.step(row['checkpoint'])
                    if row['checkpoint'] + 1 < req['count']: return .1
                    status, code = 'succeeded', 'succeeded'
            except Exception as error:
                # Codes only: upstream panel text may carry credentials.
                code = error.code if isinstance(error, relay.RelayError) else 'relay_failed'
                status = 'failed'
                if task.path.exists():
                    try: task.rollback()
                    except Exception as failure:
                        # Our objects changed outside the job: a person decides.
                        status = 'needs_attention'
                        code = failure.code if isinstance(failure, relay.RelayError) else 'relay_failed'
                if code not in SCHEMA['events']: code = 'relay_failed'
            self.finish(job_id, status, code, req['count'])
            if status in ('succeeded', 'cancelled', 'failed'):
                # Applied or rolled back: a rolled back job never replays
                # (another job may own these objects now), so its intent with
                # the client UUID is no longer needed.
                cleanup_job_transients(self.directory, job_id)
            return .1
        if req['kind']=='server_reboot':
            import server_reboot as reboot
            try:
                if row['cancel'] and row['checkpoint']==0 and not reboot.record_path(self,job_id).exists():
                    status,code='cancelled','cancelled'
                elif not reboot.poll(self,req):return 1
                else:status,code='succeeded','server_reboot_done'
            except Exception:status,code='needs_attention','server_reboot_failed'
            with self.db:
                self.db.execute('UPDATE jobs SET status=?,checkpoint=? WHERE id=?',(status,2 if status=='succeeded' else row['checkpoint'],job_id))
                self.event(job_id,code,2 if status=='succeeded' else row['checkpoint'],2)
            if status in ('succeeded', 'cancelled'):
                cleanup_job_transients(self.directory, job_id)  # The new boot id was read.
            return .1
        if req['kind'] in ('apt_update', 'apt_upgrade'):
            task = AptJob(self, req)
            try:
                if row['cancel']:
                    status = task.abort() if hasattr(task, 'abort') and row['checkpoint'] == 0 else ('cancelled' if row['checkpoint'] == 0 and not task.marker.exists() else 'partially_applied')
                    code = 'cancelled' if status == 'cancelled' else 'apt_interrupted'
                else:
                    if pending and task.step(row['checkpoint']) is False:
                        return 1  # The transient apt unit is still running.
                    if row['checkpoint'] + 1 < req['count']:
                        return 0.1
                    status, code = 'succeeded', 'succeeded'
            except (AptError, OSError, ValueError, subprocess.SubprocessError) as error:
                code = error.code if isinstance(error, AptError) else 'apt_failed'
                status = task.failure_status()
            self.finish(job_id, status, code, req['count'])
            if status == 'succeeded' or (status == 'cancelled' and row['checkpoint'] == 0):
                cleanup_job_transients(self.directory, job_id)
            return 0.1
        if req['kind'] in ('vless_apply', 'awg_apply', 'awg_external_edit', 'inbound_update', 'inbound_remove', 'tt_apply', 'tt_external_edit', 'tt_certificate'):
            task = (InboundRemove(self, req) if req['kind'] == 'inbound_remove' else TtApply(self, req) if req['kind'] == 'tt_apply' else ExternalTtEdit(self, req) if req['kind'] == 'tt_external_edit' else CertificateJob(self, req) if req['kind'] == 'tt_certificate' else ObservedInboundEdit(self, req) if req['kind'] == 'inbound_update' else ExternalAwgEdit(self, req) if req['kind'] == 'awg_external_edit' else AwgApply(self, req) if req['kind'] == 'awg_apply' else VlessApply(self, req))
            marker = self.directory / ('recover-' + job_id + '.json')
            if req['kind'] in RECOVERABLE_KINDS and marker.exists():
                # A step failed and its undo had not finished (lock busy or a
                # worker restart): finish the undo, never repeat the step.
                return self.recover_step(task, req, row, json.loads(marker.read_text())['code'], marker)
            try:
                if row['cancel']:
                    status = 'partially_applied' if row['checkpoint'] > 0 else 'cancelled'
                    code = 'vless_partial' if status == 'partially_applied' else 'cancelled'
                    if status == 'cancelled' and hasattr(task, 'rollback'):
                        try:
                            task.rollback()
                        except Exception as error:
                            # Keep the backup (cleaned only for a clean cancel).
                            sys.stderr.write('[runner] %s cancel rollback failed: %s\n' % (req['kind'], type(error).__name__))
                            status, code = 'needs_attention', 'failed'
                else:
                    if pending:
                        task.step(row['checkpoint'])
                    if row['checkpoint'] + 1 < req['count']:
                        return 0.1
                    status, code = 'succeeded', 'succeeded'
            except (VlessError, PanelError, OSError, ValueError, TypeError, KeyError, AttributeError, subprocess.SubprocessError):
                # Upstream errors can contain credentials; never persist text.
                error = sys.exc_info()[1]
                if isinstance(error, TtError) and error.code == 'tt_busy':
                    return 0.5  # The independent certificate watcher owns the lock.
                code = error.code if isinstance(error, VlessError) else 'tt_failed' if req['kind'].startswith('tt_') else 'awg_failed' if req['kind'] in ('awg_apply', 'awg_external_edit') else 'vless_api_failed'
                status = 'partially_applied' if row['checkpoint'] > 0 else 'failed'
                if req['kind'] in RECOVERABLE_KINDS and row['checkpoint'] > 0:
                    from panel import atomic_file
                    atomic_file(marker, json.dumps(dict(code=code)).encode())
                    return self.recover_step(task, req, row, code, marker)
            self.finish(job_id, status, code, req['count'])
            if status == 'succeeded' or (status == 'cancelled' and row['checkpoint'] == 0):
                cleanup_job_transients(self.directory, job_id)
                if req['kind'] in ('vless_apply', 'awg_apply', 'tt_apply'):
                    prune_adoption_intents(self)
            return 0.1
        if req['kind'] == 'protocol_remove':
            try:
                if row['cancel']:
                    status = 'partially_applied' if row['checkpoint'] > 0 else 'cancelled'
                    code = 'cancelled'
                else:
                    if pending:
                        ProtocolRemoval(self, req).step(row['checkpoint'])
                    if row['checkpoint'] + 1 < req['count']:
                        return 0.1
                    status, code = 'succeeded', 'succeeded'
            except (RemovalError, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
                code = error.code if isinstance(error, RemovalError) else 'protocol_remove_failed'
                status = 'partially_applied' if row['checkpoint'] > 0 else 'failed'
            self.finish(job_id, status, code, req['count'])
            return 0.1
        if req['kind'] == 'ssh_harden':
            SshHardenJob(self, req).tick()
            return 0.5
        if req['kind'] == 'component_upgrade_apply':
            task = ComponentUpgradeJob(self, req)

            def undo(status, code):
                # Before the switch only staging goes; after it the backup is
                # restored once. A failed restore needs a person and keeps the
                # backup (needs_attention is never cleaned up below).
                try:
                    if task.rollback(row['checkpoint']) and code == 'upgrade_healthcheck_failed':
                        code = 'upgrade_rolled_back'
                    return status, code
                except Exception as error:
                    sys.stderr.write(f"[runner] component_upgrade rollback failed: {type(error).__name__}\n")
                    return 'needs_attention', 'upgrade_rollback_failed'

            if row['cancel']:
                status, code = undo('cancelled', 'cancelled')
            else:
                try:
                    if pending:
                        task.step(row['checkpoint'])
                    if row['checkpoint'] + 1 < req['count']:
                        return 0.1
                    status, code = 'succeeded', 'succeeded'
                except (ComponentUpgradeError, OSError, ValueError, subprocess.SubprocessError) as error:
                    code = error.code if isinstance(error, ComponentUpgradeError) else 'upgrade_failed'
                    # Code and type only: error text may quote upstream output.
                    sys.stderr.write(f"[runner] component_upgrade failed ({code}): {type(error).__name__}\n")
                    status, code = undo('failed', code)
            self.finish(job_id, status, code, req['count'])
            if status == 'succeeded':
                # The backup stays until the app confirms or the window expires.
                from component_upgrade import window_open
                if not window_open(self.directory, job_id):
                    cleanup_job_transients(self.directory, job_id)
                else:
                    for leftover in ('staging', 'release_archive'):
                        target = self.directory / ('upgrade-' + job_id) / leftover
                        if target.is_dir():
                            shutil.rmtree(str(target), ignore_errors=True)
                        elif target.exists():
                            target.unlink()
            elif status in ('cancelled', 'failed'):
                # Rolled back (or never switched): archive, staging and backup
                # are of no further use. needs_attention keeps them.
                cleanup_job_transients(self.directory, job_id)
            return 0.1
        if req['kind'] in ('component_install', 'component_prepare'):
            installer = (ComponentInstaller if req['kind'] == 'component_install' else ComponentPreparer)(self, req)
            try:
                if row['cancel']:
                    status = installer.abort()
                    code = 'component_partial' if status == 'partially_applied' else 'cancelled'
                else:
                    if pending and installer.step(row['checkpoint']) is False:
                        return 0.5
                    if row['checkpoint'] + 1 < req['count']:
                        return 0.1
                    status, code = 'succeeded', 'succeeded'
            except (ComponentError, ComponentUpgradeError, PanelError, OSError, ValueError, KeyError, TypeError,
                    subprocess.SubprocessError) as error:
                # A device-check refusal before the switch is its own code (upgrade_checks_*).
                code = (error.code if isinstance(error, (ComponentError, ComponentUpgradeError))
                        else 'component_partial' if req['kind'] == 'component_install' else 'failed')
                status = installer.abort()
                if status == 'cancelled' and code != 'cancelled':
                    status = 'failed'
            self.finish(job_id, status, code, req['count'])
            if status == 'succeeded':
                slim_finished_job(self.directory, job_id)
                if req['kind'] == 'component_install':
                    try:
                        from components import prune_versions, sweep_cache
                        prune_versions(self, req['component'])
                        sweep_cache(self)
                    except Exception as error:
                        sys.stderr.write(f'[runner] version sweep skipped: {type(error).__name__}\n')
            return 0.1
        if req['kind'] in ('panel_install', 'panel_update'):
            installer = (PanelUpdate if req['kind'] == 'panel_update' else PanelInstaller)(self, req)
            try:
                if row['cancel']:
                    status = installer.abort()
                    code = 'panel_cancelled_partial' if status == 'partially_applied' else 'cancelled'
                else:
                    if pending:
                        installer.step(row['checkpoint'])
                    if row['checkpoint'] + 1 < req['count']:
                        return 0.1
                    status, code = 'succeeded', 'succeeded'
            except (PanelError, OSError, ValueError, subprocess.SubprocessError) as error:
                code = error.code if isinstance(error, PanelError) else 'panel_partial'
                status = installer.abort()
                if code != 'cancelled' and status == 'cancelled':
                    status = 'failed'
                if code == 'cancelled' and status == 'partially_applied':
                    code = 'panel_cancelled_partial'
            # A panel update restores the old panel after a failed switch.
            rolled_back = getattr(installer, 'rolled_back', None)
            if rolled_back is not None:
                code = 'upgrade_rolled_back' if rolled_back else 'upgrade_rollback_failed'
            self.finish(job_id, status, code, req['count'])
            if status == 'succeeded':
                slim_finished_job(self.directory, job_id)
            if req['kind'] == 'panel_update' and status in ('succeeded', 'cancelled'):
                installer.finished()  # Its backups hold a full DB copy and keys.
            return 0.1
        # Real, bounded probes. No configs, environment, logins or keys are read.
        try:
            uptime = float(Path('/proc/uptime').read_text().split()[0])
            disk = os.statvfs('/')
            if uptime < 0 or disk.f_bsize <= 0:
                raise ValueError('failed')
        except (OSError, ValueError):
            with self.db:
                self.db.execute("UPDATE jobs SET status='failed' WHERE id=?", (job_id,))
                self.event(job_id, 'failed', row['checkpoint'], req['count'])
            return 0.1
        progress = row['checkpoint'] + 1
        # Checkpoint + event + terminal state commit atomically. Re-reading the
        # probes after a crash before this commit is harmless.
        with self.db:
            self.checkpoint(job_id, progress, 'sample', req['count'])
            if progress == req['count']:
                self.db.execute("UPDATE jobs SET status='succeeded' WHERE id=?", (job_id,))
                self.event(job_id, 'succeeded', progress, req['count'])
        return req['interval']


RUNNER_BASE = Path('/usr/local/lib/antirkn-runner')
# Where files written by a runner name its own directory: AWG PostUp/PostDown
# hooks, the egress, certificate and watchdog units, transient units.
RUNNER_REFERENCES = (Path('/etc/systemd/system'), Path('/run/systemd/transient'), Path('/run/systemd/system'),
                     Path('/etc/antirkn-components'), Path('/etc/amnezia'), Path('/etc/amneziawg'))
RUNNER_PATH = re.compile(rb'/usr/local/lib/antirkn-runner/(v[0-9]{1,6})/')


def runner_references(roots=RUNNER_REFERENCES, proc=Path('/proc')):
    """Runner directories still named by a unit, hook or running process."""
    found = set()
    for root in roots:
        if not root.is_dir() or root.is_symlink():
            continue
        for directory, _dirs, files in os.walk(str(root)):
            for name in files:
                path = Path(directory) / name
                try:
                    if path.is_symlink() or not path.is_file() or path.stat().st_size > 1024 * 1024:
                        continue
                    found.update(m.decode() for m in RUNNER_PATH.findall(path.read_bytes()))
                except OSError:
                    continue
    for cmdline in proc.glob('[0-9]*/cmdline'):
        try:
            found.update(m.decode() for m in RUNNER_PATH.findall(cmdline.read_bytes().replace(b'\0', b' ')))
        except OSError:
            continue
    return found


def prune_runner_versions(base=RUNNER_BASE, current=None, references=None):
    """Directories of earlier runner releases: every update left one behind
    (about 2 MB each). Kept: this one, the one before it (an install that
    fails puts its unit back) and any still named by a unit, hook or process.
    Under the exclusive directory lock, so no RPC or install runs meanwhile."""
    current = Path(__file__).resolve().parent.name if current is None else current
    if not re.fullmatch(r'v[0-9]{1,6}', current) or base.is_symlink() or not base.is_dir():
        return
    numbers = sorted(int(p.name[1:]) for p in base.iterdir()
                     if re.fullmatch(r'v[0-9]{1,6}', p.name) and p.is_dir() and not p.is_symlink())
    older = [n for n in numbers if n < int(current[1:])]
    if len(older) < 2:
        return
    keep = {current, 'v%d' % older[-1]} | (runner_references() if references is None else references)
    lock = os.open(str(base.parent), os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return  # An RPC or install is running: the next sweep retries.
        for number in older:
            name = 'v%d' % number
            if name not in keep:
                shutil.rmtree(str(base / name), ignore_errors=True)
    finally:
        os.close(lock)


def sweep_disk(store):
    """Files that finished jobs no longer need, at start and then periodically:
    a long-running worker otherwise kept every failed download until a restart."""
    def versions(store):
        from components import sweep_versions
        sweep_versions(store)

    def prepared(store):
        from components import sweep_cache
        sweep_cache(store)

    def egress(store):
        from egress_access import settle
        now = time.time()
        for path in Path(store.directory).glob('egress-access-*.json'):
            job_id = path.name[len('egress-access-'):-len('.json')]
            row = store.db.execute('SELECT status, created FROM jobs WHERE id=?', (job_id,)).fetchone()
            if row is not None:
                changed = last_change(store.db, job_id, row['created'])
                settle(store, job_id, row['status'], expired=changed < now - RESUME_SECONDS)

    def windows(store):
        from component_upgrade import drop_closed_windows
        drop_closed_windows(store, time.time() - RESUME_SECONDS)

    for name, sweep in (('job directory', slim_finished_jobs), ('egress access', egress), ('component versions', versions),
                        ('prepared components', prepared), ('upgrade windows', windows), ('runner versions', lambda store: prune_runner_versions())):
        try:
            sweep(store)
        except Exception as error:
            sys.stderr.write(f'[runner] {name} sweep skipped: {type(error).__name__}\n')


def guard_apt_running(store):
    try:
        import ssh_guard
        return ssh_guard.apt_running(store)
    except Exception:
        return False


def guard_sync(store):
    try:
        import ssh_guard
        ssh_guard.request_sync(store)
    except Exception as error:
        sys.stderr.write(f'[runner] ssh guard sync skipped: {type(error).__name__}\n')


def daemon(directory=STATE):
    # FD lifetime, not a timestamp/PID file, owns the exclusive worker lock.
    with (directory / 'worker.lock').open('a') as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        store = Store(directory)
        heartbeat_stop = threading.Event()
        store.heartbeat()  # Before recovery, which may take a while.
        def heartbeat_loop():
            health_store = Store(directory)
            try:
                while not heartbeat_stop.wait(HEARTBEAT_INTERVAL):
                    health_store.heartbeat()
            finally:
                health_store.close()
        heartbeat_thread = threading.Thread(target=heartbeat_loop, daemon=True)
        heartbeat_thread.start()
        search_stop = threading.Event()
        try:
            import tls_search
            threading.Thread(target=tls_search.serve, args=(search_stop,), daemon=True).start()
        except Exception as error:
            sys.stderr.write(f'[runner] tls search unavailable: {type(error).__name__}\n')
        stopping = False
        def stop(_signal, _frame):
            nonlocal stopping
            stopping = True
        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        try:
            store.recover()
            try:
                from component_upgrade import recover_deadmen
                recover_deadmen(store)
            except Exception as error:
                sys.stderr.write(f'[runner] deadman recovery skipped: {type(error).__name__}\n')
            import traffic
            try:
                import ssh_guard
            except Exception as error:
                ssh_guard = None
                sys.stderr.write(f'[runner] ssh guard unavailable: {type(error).__name__}\n')
            next_sample = next_sweep = 0
            while not stopping:
                if time.monotonic() >= next_sweep:
                    sweep_disk(store)
                    next_sweep = time.monotonic() + SWEEP_INTERVAL
                if time.monotonic() >= next_sample:
                    traffic.safe_migrate(store)
                    traffic.safe_sample(store)
                    next_sample = time.monotonic() + traffic.INTERVAL
                if ssh_guard is not None:
                    ssh_guard.maintain(store)
                try:
                    delay = store.tick()
                except BaseException as error:
                    # Say where it broke without the message, which may carry
                    # panel responses or credentials.
                    import traceback
                    frames = traceback.extract_tb(error.__traceback__)[-3:]
                    where = ' <- '.join(f'{Path(f.filename).name}:{f.lineno}' for f in reversed(frames))
                    sys.stderr.write(f'[runner] job step failed: {type(error).__name__} at {where}\n')
                    sys.stderr.flush()
                    current = getattr(store, 'current', None)
                    if current is None or not isinstance(error, Exception):
                        raise
                    try:
                        store.db.rollback()
                        if store.record_crash(*current) < MAX_STEP_CRASHES:
                            raise error  # A fresh process resumes from the checkpoint.
                        store.park(current[0])
                        sys.stderr.write('[runner] job parked as needs_attention after repeated crashes\n')
                    except sqlite3.Error:
                        raise error
                    delay = 1
                deadline = time.monotonic() + delay
                while not stopping and time.monotonic() < deadline:
                    time.sleep(min(0.1, max(0, deadline - time.monotonic())))
        finally:
            search_stop.set()
            heartbeat_stop.set()
            heartbeat_thread.join(timeout=6)
            store.close()


def write_rpc_response(payload):
    encoded = (json.dumps(payload) + '\n').encode('utf-8')
    sys.stdout.buffer.write(encoded)
    sys.stdout.buffer.flush()


def main():
    os.umask(0o077)
    if os.geteuid() != 0 or len(sys.argv) != 2:
        raise ValueError('invalid')
    if sys.argv[1] == 'daemon':
        daemon()
        return
    if sys.argv[1] != 'rpc':
        raise ValueError('missing')
    import warnings
    warnings.simplefilter('ignore')
    print(INPUT_PROMPT, file=sys.stderr, flush=True)
    raw = sys.stdin.buffer.read(SCHEMA['maxRequestBytes'] + 1)
    if len(raw) > SCHEMA['maxRequestBytes']:
        raise ValueError('invalid')
    req = validate_request(strict_json(raw))
    if req['action'] == 'incident_report':
        from runner_incidents import report_response
        write_rpc_response(report_response())
        return
    if not (STATE / 'jobs.sqlite').is_file():
        raise ValueError('missing')
    lock = os.open('/usr/local/lib', os.O_RDONLY | os.O_DIRECTORY)
    fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    store = Store(STATE)
    try:
        write_rpc_response(store.request(req))
    finally:
        store.close()
        os.close(lock)


if __name__ == '__main__':
    try:
        main()
    except BlockingIOError:
        write_rpc_response(dict(version=SCHEMA['version'], code='busy', alive=False, jobs=[]))
        sys.exit(1)
    except sqlite3.OperationalError as error:
        code = 'busy' if 'lock' in str(error).lower() or 'busy' in str(error).lower() else 'failed'
        write_rpc_response(dict(version=SCHEMA['version'], code=code, alive=False, jobs=[]))
        sys.exit(1)
    except Exception as error:  # Upstream text may carry credentials; answer with a code only.
        code = getattr(error, 'code', str(error))
        if code not in SCHEMA['codes']:
            code = 'failed'
        write_rpc_response(dict(version=SCHEMA['version'], code=code, alive=False, jobs=[]))
        sys.exit(1)
