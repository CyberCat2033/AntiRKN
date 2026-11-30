"""Device checks around 3x-ui, TrustTunnel and AmneziaWG upgrades."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import component_upgrade as cu
from component_upgrade import ComponentUpgradeError, ComponentUpgradeJob
import connectivity_probe as probes
import panel_update
import upgrade_checks as checks
from runner import Store
from runner_helpers import insert_job_row
from urllib.error import HTTPError, URLError
import vless

REAL_PANEL_ROWS = checks.panel_rows

KEY = 'k' * 40
NETWORK = 'e' * 64


class Base(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
        self.addCleanup(self.store.close)
        self.job_id = 'a' * 32
        self.timers = []
        self.owned = {}
        self.rows = [dict(id=1, enable=True, protocol='vless')]
        self.panel = 'b' * 32
        self.changed = set()
        for target, name, value in [
                (checks, '_start_deadman_timer', lambda job_id, seconds: self.timers.append((job_id, seconds))),
                (cu, '_start_deadman_timer', lambda job_id, seconds: self.timers.append((job_id, seconds))),
                (cu, '_stop_deadman_timer', lambda job_id: self.timers.append((job_id, 'stop'))),
                (probes, 'fingerprint', lambda store, info: 'changed' if info['id'] in self.changed else info['afterHash']),
                (checks, 'panel_rows', lambda store, panel_id, wait=0: list(self.rows)),
                (checks, 'panel_known', lambda store: bool(self.rows))]:
            p = patch.object(target, name, value)
            p.start()
            self.addCleanup(p.stop)
        for module in ('tt', 'awg'):
            p = patch(module + '.owned', lambda store: self.owned)
            p.start()
            self.addCleanup(p.stop)

    def lease(self, key, protocol='tt', resource='r1', expires=900, status='active', row=1):
        info = dict(id=key, status=status, protocol=protocol, expires=time.time() + expires, afterHash='h',
                    saved=dict(spec=dict(id=resource), panelId=self.panel), rowId=row)
        probes.save(self.store, info)
        return key

    def resource(self, rid='r1', enabled=True):
        self.owned[rid] = dict(spec=dict(id=rid, enabled=enabled, deleted=False))

    def device_check(self, leases, component='trusttunnel', baseline=None, **extra):
        value = dict(leases=leases, network=NETWORK, keyHash=hashlib.sha256(KEY.encode()).hexdigest(),
                     baseline=baseline if baseline is not None else [dict(lease=k, tcp=True, udp=True) for k in leases])
        if component == 'panel':
            value['panelId'] = self.panel
        value.update(extra)
        return value

    def request(self, component='trusttunnel', device_check=None, job_id=None):
        payload = dict(component=component, version='1.3.1')
        if device_check is not None:
            payload['deviceCheck'] = device_check
        return {'version': 1, 'action': 'submit', 'id': job_id or self.job_id, 'kind': 'component_upgrade_apply',
                'count': 6, 'interval': 1, 'payload': json.dumps(payload), 'fingerprint': 'f' * 64}

    def code(self, call, *args):
        with self.assertRaises(ComponentUpgradeError) as ctx:
            call(*args)
        return ctx.exception.code


class AdmissionTests(Base):
    def test_resources_need_checks_and_nothing_to_check_needs_none(self):
        checks.admit(self.store, self.request())
        self.resource()
        self.assertEqual(self.code(checks.admit, self.store, self.request()), 'upgrade_checks_required')
        self.resource('r2', enabled=False)
        checks.admit(self.store, self.request(device_check=self.device_check([self.lease('1' * 32)])))

    def test_every_enabled_resource_is_covered_by_its_own_lease(self):
        self.resource(); self.resource('r2')
        one = self.lease('1' * 32)
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([one]))),
                         'upgrade_checks_coverage')
        twice = self.lease('2' * 32)  # The same resource again.
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([one, twice]))),
                         'upgrade_checks_coverage')
        other = self.lease('3' * 32, protocol='awg', resource='r2')
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([one, other]))),
                         'upgrade_checks_coverage')
        checks.admit(self.store, self.request(device_check=self.device_check([one, self.lease('4' * 32, resource='r2')])))

    def test_lease_state_time_and_baseline(self):
        self.resource()
        key = self.lease('1' * 32, expires=checks.MIN_LEASE - 30)
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([key]))),
                         'upgrade_checks_timeout')
        key = self.lease('1' * 32)
        self.changed.add(key)
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([key]))),
                         'upgrade_checks_changed')
        self.changed.clear()
        failed = [dict(lease=key, tcp=False, udp=False)]
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([key], baseline=failed))),
                         'upgrade_checks_coverage')
        self.lease(key, status='closed')
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([key]))),
                         'upgrade_checks_changed')

    def test_panel_needs_every_enabled_inbound_and_only_vless(self):
        self.assertEqual(self.code(checks.admit, self.store, self.request('panel')), 'upgrade_checks_required')
        key = self.lease('1' * 32, protocol='vless')
        checks.admit(self.store, self.request('panel', self.device_check([key], 'panel')))
        self.rows.append(dict(id=2, enable=True, protocol='trojan'))
        self.assertEqual(self.code(checks.admit, self.store, self.request('panel', self.device_check([key], 'panel'))),
                         'upgrade_checks_coverage')
        self.rows[-1] = dict(id=2, enable=True, protocol='vless')
        self.assertEqual(self.code(checks.admit, self.store, self.request('panel', self.device_check([key], 'panel'))),
                         'upgrade_checks_coverage')
        foreign = self.lease('2' * 32, protocol='vless', row=2)
        probes.save(self.store, {**probes.load(self.store, foreign), 'saved': dict(spec=dict(id='x'), panelId='c' * 32)})
        self.assertEqual(self.code(checks.admit, self.store, self.request('panel', self.device_check([key, foreign], 'panel'))),
                         'upgrade_checks_coverage')

    def test_the_plan_names_what_the_device_checks(self):
        self.resource(); self.resource('r0'); self.resource('off', enabled=False)
        self.assertEqual(checks.targets(self.store, 'trusttunnel'), dict(resources=['r0', 'r1']))
        self.assertIsNone(checks.targets(self.store, 'xray'))
        with patch.object(checks, 'panel_id', return_value=self.panel):
            self.rows.append(dict(id=2, enable=False, protocol='trojan', remark='old', port=8443))
            found = checks.targets(self.store, 'panel')
        self.assertEqual(found['panelId'], self.panel)
        self.assertEqual([(r['id'], r['enabled'], r['protocol']) for r in found['inbounds']], [(1, True, 'vless'), (2, False, 'trojan')])
        with patch.object(checks, 'panel_id', return_value=None):
            self.assertEqual(checks.targets(self.store, 'panel'), dict(inbounds=[]))
        with patch.object(checks, 'panel_id', return_value=self.panel), \
                patch.object(checks, 'panel_rows', side_effect=ComponentUpgradeError('upgrade_checks_panel_api')):
            self.assertEqual(checks.targets(self.store, 'panel'), dict(error='upgrade_checks_panel_api'))

    def test_other_components_carry_no_device_checks(self):
        checks.admit(self.store, self.request('xray'))
        self.assertEqual(self.code(checks.admit, self.store, self.request('xray', self.device_check([]))), 'upgrade_checks_coverage')

    def test_a_submission_runs_beside_exactly_its_own_live_leases(self):
        one = self.lease('1' * 32)
        mine = self.request(device_check=self.device_check([one]))
        self.assertTrue(checks.claims(self.store, mine))
        self.lease('2' * 32, resource='r2')
        self.assertFalse(checks.claims(self.store, mine))
        self.assertFalse(checks.claims(self.store, {**mine, 'kind': 'vless_apply'}))
        self.lease('2' * 32, resource='r2', expires=-5)  # Expired: not live, as for probes.active.
        self.assertTrue(checks.claims(self.store, mine))

    def test_leases_stay_while_their_upgrade_is_unsettled(self):
        one = self.lease('1' * 32)
        request = self.request(device_check=self.device_check([one]))
        insert_job_row(self.store, request, status='running', checkpoint=3)
        self.assertTrue(checks.held(self.store, one))
        self.assertFalse(checks.held(self.store, '2' * 32))
        self.store.db.execute("UPDATE jobs SET status='succeeded'"); self.store.db.commit()
        self.assertFalse(checks.held(self.store, one))  # No window: finished.
        cu.arm_deadman(self.store, request, 120, checked=True)
        self.assertTrue(checks.held(self.store, one))
        self.assertEqual(self.code(checks.admit, self.store, self.request(device_check=self.device_check([one]), job_id='c' * 32)),
                         'upgrade_checks_changed')


class WindowTests(Base):
    def setUp(self):
        super().setUp()
        self.resource()
        self.key = self.lease('1' * 32)
        self.req = self.request(device_check=self.device_check([self.key], baseline=[dict(lease=self.key, tcp=True, udp=False)]))
        insert_job_row(self.store, self.req, status='succeeded', checkpoint=6)
        cu.arm_deadman(self.store, self.req, 200, checked=True)
        self.window = cu._deadman_path(self.root, self.job_id)
        self.timers.clear()

    def commit(self, key=KEY, network=NETWORK, tcp=True, udp=False):
        body = dict(key=key, network=network, checks=[dict(lease=self.key, tcp=tcp, udp=udp)])
        return checks.commit(self.store, dict(id=self.job_id, payload=json.dumps(body)))

    def info(self):
        return json.loads(self.window.read_text())

    def test_only_the_device_checks_confirm_a_checked_window(self):
        self.assertEqual(self.code(cu.confirm_upgrade, self.store, self.job_id), 'upgrade_checks_required')
        self.assertFalse(self.info()['confirmed'])
        self.commit(udp=True)  # Better than before is fine.
        self.assertTrue(self.info()['confirmed'])
        self.assertIn((self.job_id, 'stop'), self.timers)
        self.assertFalse(checks.held(self.store, self.key))

    def test_worse_results_or_another_network_roll_back_now(self):
        self.assertEqual(self.code(self.commit, KEY, NETWORK, False, True), 'upgrade_checks_failed')
        self.assertEqual(self.timers, [(self.job_id, 1)])
        self.assertLessEqual(self.info()['deadline'], time.time())
        self.assertFalse(self.info()['confirmed'])
        self.assertEqual(self.code(self.commit), 'upgrade_checks_timeout')  # Too late now.

    def test_changed_network_lease_or_panel(self):
        self.assertEqual(self.code(self.commit, KEY, 'd' * 64), 'upgrade_checks_changed')
        self.assertEqual(self.timers, [(self.job_id, 1)])

    def test_closed_lease_rolls_back(self):
        self.lease(self.key, status='closed')
        self.assertEqual(self.code(self.commit), 'upgrade_checks_changed')
        self.assertEqual(self.timers, [(self.job_id, 1)])

    def test_another_shape_of_the_same_lease_after_the_upgrade_is_fine(self):
        self.changed.add(self.key)
        self.commit()
        self.assertTrue(self.info()['confirmed'])

    def test_wrong_key_changes_nothing(self):
        self.assertEqual(self.code(self.commit, 'x' * 40), 'upgrade_conflict')
        self.assertEqual(self.timers, [])
        self.assertTrue(cu.window_open(self.root, self.job_id))

    def test_abort_rolls_back_now_and_never_after_a_commit(self):
        abort = dict(id=self.job_id, payload=json.dumps(dict(key=KEY)))
        self.assertEqual(self.code(checks.abort, self.store, dict(abort, payload=json.dumps(dict(key='y' * 40)))), 'upgrade_conflict')
        checks.abort(self.store, abort)
        self.assertEqual(self.timers, [(self.job_id, 1)])
        self.assertLessEqual(self.info()['deadline'], time.time())
        info = self.info(); info['deadline'] = time.time() + 100
        self.window.write_text(json.dumps(info))
        self.commit()
        self.assertEqual(self.code(checks.abort, self.store, abort), 'upgrade_conflict')

    def test_plain_jobs_have_no_commit(self):
        other = self.request(job_id='c' * 32)
        insert_job_row(self.store, other, status='succeeded', checkpoint=6)
        body = dict(id=other['id'], payload=json.dumps(dict(key=KEY, network=NETWORK, checks=[])))
        self.assertEqual(self.code(checks.commit, self.store, body), 'upgrade_conflict')


class JobTests(Base):
    def job(self, component='trusttunnel', leases=None):
        request = self.request(component, self.device_check(leases if leases is not None else [], component))
        insert_job_row(self.store, request, status='running', checkpoint=5)
        job = ComponentUpgradeJob(self.store, request)
        upgrader = job.upgrader
        upgrader._ensure_detection_and_metadata = MagicMock()
        upgrader.verify_health = MagicMock()
        upgrader.verify_connectivity = MagicMock()
        job._sync_panel_access_versions = MagicMock()
        return job

    def events(self):
        return [json.loads(r[0])['code'] for r in self.store.db.execute('SELECT event FROM events WHERE id=? ORDER BY sequence', (self.job_id,))]

    def test_checked_window_waits_for_checks_within_the_lease_time(self):
        self.resource()
        key = self.lease('1' * 32, expires=checks.MIN_WINDOW + checks.MARGIN + 50)
        self.job(leases=[key]).step(5)
        info = json.loads(cu._deadman_path(self.root, self.job_id).read_text())
        self.assertTrue(info['checked'])
        self.assertLessEqual(info['deadline'], time.time() + 50 + checks.MIN_WINDOW + 1)
        self.assertEqual(self.events()[-1], 'upgrade_awaiting_checks')

    def test_the_traffic_wait_shares_the_lease_time(self):
        """Step 5 opens the window only after the server's own traffic through
        the new version passes, within what the leases leave."""
        self.resource()
        key = self.lease('1' * 32, expires=checks.MIN_WINDOW + checks.MARGIN + 50)
        job = self.job(leases=[key])
        job.step(5)
        budget = job.upgrader.verify_connectivity.call_args.args[0]
        self.assertTrue(45 < budget <= 50)
        self.job_id = 'c' * 32
        unchecked = self.job(leases=[])
        unchecked.step(5)
        self.assertIsNone(unchecked.upgrader.verify_connectivity.call_args.args[0])

    def test_no_window_the_leases_cannot_outlive(self):
        self.resource()
        key = self.lease('1' * 32, expires=checks.MIN_WINDOW + checks.MARGIN - 5)
        self.assertEqual(self.code(self.job(leases=[key]).step, 5), 'upgrade_checks_timeout')
        self.assertFalse(cu._deadman_path(self.root, self.job_id).exists())

    def test_without_leases_the_plain_confirmation_stays(self):
        self.job(leases=[]).step(5)
        self.assertFalse(json.loads(cu._deadman_path(self.root, self.job_id).read_text()).get('checked'))
        self.assertEqual(self.events()[-1], 'upgrade_awaiting_confirmation')

    def test_panel_api_after_the_switch(self):
        key = self.lease('1' * 32, protocol='vless')
        job = self.job('panel', [key])
        checks.panel_inbounds(self.root, self.job_id).parent.mkdir(parents=True, exist_ok=True)
        checks.panel_inbounds(self.root, self.job_id).write_text('[1, 2]')
        self.assertEqual(self.code(job.step, 5), 'upgrade_checks_panel_api')
        checks.panel_inbounds(self.root, self.job_id).write_text('[1]')
        job.step(5)
        self.assertEqual(self.events()[-1], 'upgrade_awaiting_checks')

    def test_a_new_upgrade_never_confirms_a_checked_window(self):
        other = self.request(device_check=self.device_check([self.lease('1' * 32)]), job_id='c' * 32)
        insert_job_row(self.store, other, status='succeeded', checkpoint=6)
        cu.arm_deadman(self.store, other, 200, checked=True)
        request = self.request('xray')
        insert_job_row(self.store, request, status='running', checkpoint=0)
        job = ComponentUpgradeJob(self.store, request)
        job.upgrader.pre_check = MagicMock()
        with patch.object(cu, 'plan', return_value=dict(fingerprint='f' * 64)):
            self.assertEqual(self.code(job.step, 0), 'upgrade_conflict')
        self.assertTrue(cu.window_open(self.root, other['id']))

    def test_no_switch_without_time_for_checks(self):
        self.resource()
        key = self.lease('1' * 32, expires=checks.SWITCH_RESERVE - 10)
        payload = json.loads(self.request(device_check=self.device_check([key]))['payload'])
        self.assertEqual(self.code(checks.before_switch, self.store, payload), 'upgrade_checks_timeout')


class RpcTests(Base):
    def test_submit_beside_its_leases_and_the_new_actions(self):
        self.resource()
        self.assertEqual(self.store.request(self.request())['code'], 'upgrade_checks_required')
        key = self.lease('1' * 32)
        self.assertEqual(self.store.request(self.request(job_id='c' * 32))['code'], 'probe_busy')
        self.assertEqual(self.store.request({**self.request(device_check=self.device_check([key]))})['code'], 'ok')
        self.assertEqual(self.store.request(dict(version=1, action='probe_end', id=key))['code'], 'probe_busy')
        body = json.dumps(dict(key=KEY, network=NETWORK, checks=[dict(lease=key, tcp=True, udp=True)]))
        self.assertEqual(self.store.request(dict(version=1, action='component_upgrade_commit', id=self.job_id, payload=body))['code'],
                         'upgrade_conflict')  # Its window is not open yet.
        self.assertEqual(self.store.request(dict(version=1, action='component_upgrade_abort', id=self.job_id,
                                                 payload=json.dumps(dict(key=KEY))))['code'], 'upgrade_conflict')


class StartingPanel:
    """A fresh login to 3x-ui after the switch: `down` refused connections
    while its first start migrates the database, then the list."""
    def __init__(self, rows, down=0, failure=None):
        self.rows, self.down, self.failure, self.logins = rows, down, failure, 0

    def client(self, access):
        self.logins += 1
        if self.logins <= self.down:
            raise self.failure or URLError(ConnectionRefusedError(111, 'refused'))
        return self

    def call(self, path, data=None):
        assert path == '/panel/api/inbounds/list'
        return json.loads(json.dumps(self.rows))


class PanelApiTests(Base):
    """The API check of a 3x-ui upgrade (upgrade_checks.panel_api)."""
    ROWS = [dict(id=1, enable=True, protocol='vless', port=443, remark='AntiRKN:a:b'),
            dict(id=2, enable=False, protocol='trojan', port=8443, remark='foreign')]

    def setUp(self):
        super().setUp()
        for target, name, value in [(checks, 'panel_rows', REAL_PANEL_ROWS),
                                    (vless, 'access_for_panel', lambda store, panel_id: {}),
                                    (checks.time, 'sleep', lambda seconds: None)]:
            p = patch.object(target, name, value)
            p.start()
            self.addCleanup(p.stop)
        self.payload = dict(component='panel', deviceCheck=dict(panelId=self.panel))
        self.req = dict(id=self.job_id)

    def serve(self, rows=ROWS, **kwargs):
        panel = StartingPanel(rows, **kwargs)
        p = patch.object(panel_update, 'client', panel.client)
        p.start()
        self.addCleanup(p.stop)
        return panel

    def record(self, rows=ROWS):
        self.serve(rows)
        path = checks.panel_inbounds(self.root, self.job_id)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(checks.inbound_summary(checks.panel_rows(self.store, self.panel))))

    def test_a_panel_still_starting_is_waited_for(self):
        # 3.7.0 -> 3.11.0: the first logins after the switch are refused.
        self.record()
        panel = self.serve(down=5)
        checks.panel_api(self.store, self.req, self.payload, wait=checks.PANEL_WAIT)
        self.assertEqual(panel.logins, 6)

    def test_no_wait_no_retry_and_a_dead_panel_still_fails(self):
        self.record()
        self.serve(down=1)
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')
        self.serve(down=10 ** 6)
        with patch.object(checks.time, 'monotonic', side_effect=[0] + [i * 10 for i in range(1, 100)]):
            self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload, 30), 'upgrade_checks_panel_api')

    def test_server_errors_while_starting_are_retried_refusals_are_not(self):
        self.record()
        self.serve(down=2, failure=HTTPError('http://x', 502, 'bad gateway', {}, None))
        checks.panel_api(self.store, self.req, self.payload, wait=30)
        panel = self.serve(down=10, failure=ValueError('panel_login_limited'))
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload, 30), 'upgrade_checks_panel_api')
        self.assertEqual(panel.logins, 1)
        # A wrong password is tried once more only: 3x-ui locks after 5 failures.
        panel = self.serve(down=10, failure=ValueError('panel_auth_failed'))
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload, 30), 'upgrade_checks_panel_api')
        self.assertEqual(panel.logins, checks.LOGIN_ATTEMPTS)
        panel = self.serve(down=10, failure=HTTPError('http://x', 404, 'not found', {}, None))
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload, 30), 'upgrade_checks_panel_api')
        self.assertEqual(panel.logins, 1)

    def test_new_fields_and_new_rows_are_compatible_lost_or_changed_ones_are_not(self):
        self.record()
        newer = [dict(r, shareAddrStrategy='node', excludeFromSub=False) for r in self.ROWS]
        self.serve(newer + [dict(id=3, enable=True, protocol='vless', port=2083)])
        checks.panel_api(self.store, self.req, self.payload)
        self.serve(self.ROWS[:1])
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')
        self.serve([dict(self.ROWS[0], port=444), self.ROWS[1]])
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')
        self.serve([dict(self.ROWS[0], enable=False), self.ROWS[1]])
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')

    def test_a_list_of_another_shape_is_incompatible(self):
        self.record()
        for obj in (dict(inbounds=self.ROWS), [dict(r, id=str(r['id'])) for r in self.ROWS], None):
            self.serve(obj)
            self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')

    def test_temporary_target_probes_are_not_the_panel_s_inbounds(self):
        probe = dict(id=9, enable=True, protocol='vless', port=20001, remark=probes.TARGET_MARK + '1' * 32)
        self.record(self.ROWS + [probe])  # Recorded while a target check ran,
        self.serve(self.ROWS)  # gone with its lease after the switch.
        checks.panel_api(self.store, self.req, self.payload)
        self.serve(self.ROWS + [probe])
        self.assertEqual([r['id'] for r in checks.panel_rows(self.store, self.panel)], [1, 2])

    def test_a_record_of_runner_v79_is_still_read(self):
        path = checks.panel_inbounds(self.root, self.job_id)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('[1, 2]')
        self.serve()
        checks.panel_api(self.store, self.req, self.payload)
        self.serve(self.ROWS[:1])
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')
        path.write_text('{"1": true}')
        self.assertEqual(self.code(checks.panel_api, self.store, self.req, self.payload), 'upgrade_checks_panel_api')

    def test_the_window_waits_for_a_restarting_panel_within_the_lease(self):
        key = self.lease('1' * 32, protocol='vless', expires=checks.PANEL_WAIT + checks.MIN_WINDOW + checks.MARGIN + 60)
        self.record()
        self.serve(down=3)
        request = self.request('panel', self.device_check([key], 'panel'))
        seconds = checks.window(self.store, request, json.loads(request['payload']))
        self.assertGreaterEqual(seconds, checks.MIN_WINDOW)
        # Too little lease left to wait: the window is not opened on a guess.
        short = self.lease('2' * 32, protocol='vless', expires=checks.MIN_WINDOW + checks.MARGIN - 5)
        self.serve(down=3)
        request = self.request('panel', self.device_check([short], 'panel'))
        self.assertEqual(self.code(checks.window, self.store, request, json.loads(request['payload'])),
                         'upgrade_checks_panel_api')


class AfterRollbackTests(Base):
    """A rollback that restored the step-2 database brings back the test
    clients of leases that ended meanwhile; nothing else would remove them."""
    def setUp(self):
        super().setUp()
        from test_panel_clients_converge import Panel311
        self.api = Panel311()
        probe = lambda key: dict(id=str(uuid.uuid4()), email=vless.PROBE_EMAIL + key, enable=True)
        self.ended, self.live = '1' * 32, '2' * 32
        self.api.rows = [dict(id=7, protocol='vless', remark='AntiRKN:a:b', enable=True, port=443,
                              settings=dict(clients=[dict(id='u', email='ar_a_b', enable=True),
                                                     probe(self.ended), probe(self.live)]))]
        self.lease(self.live, protocol='vless', row=7)
        probes.save(self.store, dict(id=self.ended, status='closed', closedAt=time.time()))
        for target, name, value in [(checks, 'panel_rows', lambda store, panel_id, wait=0: self.api.call('/panel/api/inbounds/list')),
                                    (vless, 'panel_for', lambda store, panel_id: self.api)]:
            p = patch.object(target, name, value)
            p.start()
            self.addCleanup(p.stop)

    def emails(self):
        return [c['email'] for c in self.api.rows[0]['settings']['clients']]

    def payload(self, leases):
        return dict(component='panel', deviceCheck=self.device_check(leases, 'panel'))

    def test_only_clients_of_ended_leases_are_removed(self):
        self.assertEqual(checks.after_rollback(self.store, self.payload([self.ended, self.live])), 1)
        self.assertEqual(self.emails(), ['ar_a_b', vless.PROBE_EMAIL + self.live])
        self.assertEqual(checks.after_rollback(self.store, self.payload([self.ended, self.live])), 0)

    def test_live_leases_or_other_components_touch_nothing(self):
        self.api.routes.clear()
        self.assertEqual(checks.after_rollback(self.store, self.payload([self.live])), 0)
        self.assertEqual(checks.after_rollback(self.store, dict(component='trusttunnel')), 0)
        self.assertEqual(self.api.routes, [])


class RollbackSettlesTests(Base):
    """What a rollback of a 3x-ui upgrade leaves behind (component_upgrade)."""
    def test_a_job_rollback_records_the_restored_versions(self):
        request = self.request('panel', self.device_check([], 'panel'))
        insert_job_row(self.store, request, status='running', checkpoint=5)
        job = ComponentUpgradeJob(self.store, request)
        job.upgrader.rollback = MagicMock()
        with patch.object(cu, 'sync_installed_versions') as synced, \
                patch.object(checks, 'after_rollback') as cleaned:
            self.assertTrue(job.rollback(5))
        synced.assert_called_once_with()
        cleaned.assert_called_once()
        with patch.object(cu, 'sync_installed_versions') as synced:
            self.assertFalse(job.rollback(3))  # Nothing was switched.
        synced.assert_not_called()

    def window(self, component, checked):
        request = self.request(component, self.device_check([self.lease('1' * 32)], component) if checked else None)
        insert_job_row(self.store, request, status='succeeded', checkpoint=6)
        cu.arm_deadman(self.store, request, 200, checked=checked)
        with patch.object(cu, '_late_rollback') as late, patch.object(cu, 'settle_rollback') as settled:
            self.assertTrue(cu.fire_deadman(self.store, self.job_id, wait=False))
        settled.assert_called_once()
        return late.call_args.kwargs

    def test_the_window_rollback_waits_for_traffic_of_the_restored_version(self):
        request = self.request('panel', self.device_check([self.lease('1' * 32)], 'panel'))
        insert_job_row(self.store, request, status='succeeded', checkpoint=6)
        cu.arm_deadman(self.store, request, 200, checked=True)
        with patch.object(cu, '_late_rollback'), patch.object(cu, 'settle_rollback') as settled:
            cu.fire_deadman(self.store, self.job_id, wait=False)
        self.assertIsInstance(settled.call_args.args[3], cu.ComponentUpgrader)

    def upgrader(self, results):
        upgrader = MagicMock(component='panel', backup_metadata=dict(probeBefore={'vless:443': True, 'vless:80': False}))
        probe = patch.object(cu, 'probe_component', side_effect=results)
        clock = iter(range(0, 1000, 10))
        timing = patch.object(cu.time, 'monotonic', lambda: next(clock))
        return upgrader, probe, timing

    def test_rollback_traffic_waits_until_what_worked_before_passes(self):
        upgrader, probe, timing = self.upgrader([{'vless:443': False}, {'vless:443': True, 'vless:80': False}])
        with probe as probed, timing, patch.object(cu.time, 'sleep'):
            self.assertIsNotNone(cu.await_traffic(upgrader, 60))
        self.assertEqual(probed.call_count, 2)

    def test_rollback_traffic_not_confirmed_leaves_the_rollback(self):
        upgrader, probe, timing = self.upgrader(lambda *a, **k: {'vless:443': False})
        with probe, timing, patch.object(cu.time, 'sleep'), patch.object(cu, 'egress_state', return_value='none'):
            self.assertIsNone(cu.await_traffic(upgrader, 60))
        # settle_rollback keeps going after a failed wait.
        with patch.object(cu, 'await_traffic', side_effect=OSError()), \
                patch.object(cu, 'sync_installed_versions') as synced, patch.object(checks, 'after_rollback'):
            cu.settle_rollback(self.store, 'panel', {}, upgrader)
        synced.assert_called_once_with()

    def test_nothing_to_wait_for_without_a_baseline(self):
        upgrader = MagicMock(component='panel', backup_metadata=dict(probeBefore={'vless:443': False}))
        with patch.object(cu, 'probe_component') as probed:
            self.assertEqual(cu.await_traffic(upgrader), 0.0)
        probed.assert_not_called()

    def test_a_checked_3x_ui_window_restores_the_database_of_before(self):
        self.assertEqual(self.window('panel', True), dict(restore_data=True))

    def test_other_windows_keep_the_live_data(self):
        self.assertEqual(self.window('panel', False), dict(restore_data=False))
        self.store.db.execute('DELETE FROM jobs'); self.store.db.execute('DELETE FROM events'); self.store.db.commit()
        self.assertEqual(self.window('trusttunnel', True), dict(restore_data=False))

    def test_restoring_the_data_of_before_needs_no_health_guess(self):
        upgrader = MagicMock()
        with patch.object(cu, '_units_settled') as settled, patch.object(cu, 'probe_component') as probed:
            cu._late_rollback(upgrader, restore_data=True)
        upgrader.rollback.assert_called_once_with(restore_data=True)
        settled.assert_not_called()
        probed.assert_not_called()


if __name__ == '__main__':
    unittest.main()


class InstallTests(Base):
    """TrustTunnel and AmneziaWG updates through the component installer."""
    def setUp(self):
        super().setUp()
        self.record = dict(version='1.3.1')
        p = patch('components.installed', lambda component: self.record)
        p.start()
        self.addCleanup(p.stop)

    def install(self, device_check=None, choice=None, job_id=None):
        payload = dict(choice or {})
        if device_check is not None:
            payload['deviceCheck'] = device_check
        return {'version': 1, 'action': 'submit', 'id': job_id or self.job_id, 'kind': 'component_install',
                'component': 'trusttunnel', 'count': 6, 'interval': 1,
                'payload': json.dumps(payload) if payload else '', 'fingerprint': 'f' * 64}

    def armed(self, key):
        request = self.install(self.device_check([key]))
        insert_job_row(self.store, request, status='succeeded', checkpoint=6)
        cu.arm_deadman(self.store, request, 200, checked=True)
        self.timers.clear()
        return request

    def window(self):
        return json.loads(cu._deadman_path(self.root, self.job_id).read_text())

    def test_the_subject_of_an_install_is_its_component_and_device_check(self):
        self.assertEqual(checks.subject(self.install()), dict(component='trusttunnel'))
        choice = dict(version='1.3.2', archive=dict(url='u', bytes=1, sha256='a' * 64))
        value = self.device_check(['1' * 32])
        self.assertEqual(checks.subject(self.install(choice=choice)), dict(component='trusttunnel'))
        self.assertEqual(checks.subject(self.install(value, choice)), dict(component='trusttunnel', deviceCheck=value))
        self.assertEqual(self.code(checks.subject, dict(self.install(), payload='[1]')), 'upgrade_checks_coverage')

    def test_an_update_with_enabled_resources_needs_checks_a_fresh_install_none(self):
        checks.admit(self.store, self.install())  # Nothing enabled to check.
        self.resource()
        self.assertEqual(self.code(checks.admit, self.store, self.install()), 'upgrade_checks_required')
        self.record = None  # Not installed yet: nothing serves the resource.
        checks.admit(self.store, self.install())
        self.record = dict(version='1.3.1')
        checks.admit(self.store, self.install(self.device_check([self.lease('1' * 32)])))
        self.assertEqual(self.code(checks.admit, self.store, self.install(self.device_check([]))), 'upgrade_checks_coverage')

    def test_an_install_claims_and_holds_its_own_leases(self):
        one = self.lease('1' * 32)
        mine = self.install(self.device_check([one]))
        self.assertTrue(checks.claims(self.store, mine))
        self.assertFalse(checks.claims(self.store, self.install()))
        insert_job_row(self.store, mine, status='running', checkpoint=3)
        self.assertTrue(checks.held(self.store, one))
        self.store.db.execute("UPDATE jobs SET status='succeeded'"); self.store.db.commit()
        self.assertFalse(checks.held(self.store, one))
        cu.arm_deadman(self.store, mine, 120, checked=True)
        self.assertTrue(checks.held(self.store, one))

    def test_only_equal_or_better_checks_keep_an_installed_version(self):
        self.resource()
        key = self.lease('1' * 32)
        self.armed(key)
        self.assertEqual(self.code(cu.confirm_upgrade, self.store, self.job_id), 'upgrade_checks_required')
        worse = dict(key=KEY, network=NETWORK, checks=[dict(lease=key, tcp=True, udp=False)])
        self.assertEqual(self.code(checks.commit, self.store, dict(id=self.job_id, payload=json.dumps(worse))),
                         'upgrade_checks_failed')
        self.assertEqual(self.timers, [(self.job_id, 1)])
        info = self.window(); info['deadline'] = time.time() + 100
        cu._deadman_path(self.root, self.job_id).write_text(json.dumps(info))
        same = dict(worse, checks=[dict(lease=key, tcp=True, udp=True)])
        checks.commit(self.store, dict(id=self.job_id, payload=json.dumps(same)))
        self.assertTrue(self.window()['confirmed'])
        self.assertIn('upgrade_confirmed', [e['code'] for e in self.store.request(
            dict(version=1, action='status', id=self.job_id, cursor=0))['jobs'][0]['events']])

    def test_abort_of_an_install_rolls_back_now(self):
        self.resource()
        self.armed(self.lease('1' * 32))
        checks.abort(self.store, dict(id=self.job_id, payload=json.dumps(dict(key=KEY))))
        self.assertEqual(self.timers, [(self.job_id, 1)])
        self.assertLessEqual(self.window()['deadline'], time.time())

    def test_the_window_rolls_an_install_back_through_the_installer(self):
        import components
        self.resource()
        self.armed(self.lease('1' * 32))
        with patch.object(components.ComponentInstaller, 'window_rollback') as rollback, \
                patch.object(cu, 'ComponentUpgrader', side_effect=AssertionError('not an upgrade')):
            self.assertTrue(cu.fire_deadman(self.store, self.job_id, wait=False))
        rollback.assert_called_once_with()
        job = self.store.request(dict(version=1, action='status', id=self.job_id, cursor=0))['jobs'][0]
        self.assertEqual((job['status'], job['events'][-1]['code']), ('failed', 'upgrade_rolled_back'))
        self.assertTrue(self.window()['rolledBack'])

    def test_a_failed_install_rollback_needs_attention(self):
        import components
        self.resource()
        self.armed(self.lease('1' * 32))
        with patch.object(components.ComponentInstaller, 'window_rollback',
                          side_effect=components.ComponentError('upgrade_rollback_failed')):
            with self.assertRaises(components.ComponentError):
                cu.fire_deadman(self.store, self.job_id, wait=False)
        job = self.store.request(dict(version=1, action='status', id=self.job_id, cursor=0))['jobs'][0]
        self.assertEqual((job['status'], job['events'][-1]['code']), ('needs_attention', 'upgrade_rollback_failed'))

    def test_the_window_waits_for_its_own_job_to_finish_its_last_step(self):
        import components
        self.resource()
        request = self.armed(self.lease('1' * 32))
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET status='running', checkpoint=5")
            self.store.db.execute('INSERT OR REPLACE INTO health (id, heartbeat) VALUES (1, ?)', (time.time(),))
        finished = []
        def tick_ends_the_job(seconds):
            with self.store.db:
                self.store.db.execute("UPDATE jobs SET status='succeeded', checkpoint=6")
            finished.append(True)
        with patch.object(components.ComponentInstaller, 'window_rollback'), patch.object(cu.time, 'sleep', tick_ends_the_job):
            self.assertTrue(cu.fire_deadman(self.store, request['id']))
        self.assertEqual(finished, [True])
        job = self.store.request(dict(version=1, action='status', id=self.job_id, cursor=0))['jobs'][0]
        self.assertEqual(job['status'], 'failed')  # Settled after the job's own tick, never overwritten by it.
