import copy
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from urllib.parse import unquote
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'server/runner'))
from runner import Store
from vless import VlessApply, VlessError, parse_payload, plan, state, normal, digest, client_id, canonical, marker


def spec(number=1,transport='raw'):
    return dict(id=f'{number:032x}',name='Managed VLESS',enabled=True,deleted=False,listen='127.0.0.1',port=23400+number,endpoint='203.0.113.10',externalPort=23400+number,transport=transport,security='reality',sni='example.com',target='example.com:443',path='/',host='',mode='auto',certificate='',certificateKey='',region='')
def payload():return dict(version=1,workspaceId='a'*32,panelId='b'*32,resources=[spec(),spec(2,'xhttp')],users=[dict(id='c'*32,enabled=True),dict(id='d'*32,enabled=True)])
class Api:
    def __init__(self):self.rows=[];self.effects=0;self.crash=False;self.list_calls=0;self.get_calls=0;self.annotate_list=False;self.extra_list_field=False;self.client_records={}
    def clients(self):
        attached = {}
        for row in self.rows:
            for client in normal(row).get('settings', {}).get('clients', []):
                email = client.get('email')
                if email:
                    attached.setdefault(email, []).append(row['id'])
                    if email not in self.client_records:
                        self.client_records[email] = dict(id=len(self.client_records)+1, email=email, uuid=client.get('id', ''))
        return [dict(record, inboundIds=attached.get(email, [])) for email,record in self.client_records.items()]
    def call(self,path,data=None):
        if path == '/panel/api/clients/list':return copy.deepcopy(self.clients())
        if path.startswith('/panel/api/clients/get/'):
            email=unquote(path.rsplit('/',1)[1]);record=next((r for r in self.clients() if r['email']==email),None)
            if record is None:raise ValueError('missing client')
            return dict(client={k:v for k,v in record.items() if k!='inboundIds'},inboundIds=record['inboundIds'])
        if path.startswith('/panel/api/clients/del/'):
            email=unquote(path.rsplit('/',1)[1]);self.client_records.pop(email);return None
        if path.endswith('/list'):
            self.list_calls+=1
            rows=copy.deepcopy(self.rows)
            if self.annotate_list:
                for row in rows:
                    row['originNodeGuid']='panel-guid'
                    row['fallbackParent']={'masterId':42}
            if self.extra_list_field:
                for row in rows:
                    row['listOnlyDiagnostic'] = 'computed-by-panel'
            return rows
        if '/get/' in path:
            self.get_calls+=1
            return copy.deepcopy(next((r for r in self.rows if r['id']==int(path.split('/')[-1])),None))
        if path.endswith('/status'):return dict(xray=dict(state='running'))
        if path.endswith('/restartXrayService'):self.restarts=getattr(self,'restarts',0)+1;return None
        if '/del/' in path:self.rows=[r for r in self.rows if r['id']!=int(path.split('/')[-1])]
        elif path.endswith('/add'):
            row=copy.deepcopy(data);row['id']=max([r['id'] for r in self.rows],default=0)+1;row['tag']='inbound-'+str(row['port'])
            row=normal(row)
            self.rows.append(row)
        elif '/update/' in path:
            row=normal(data);self.rows=[copy.deepcopy(row) if r['id']==row['id'] else r for r in self.rows]
        else:raise AssertionError(path)
        self.effects+=1
        if self.crash:self.crash=False;raise OSError('response lost')
        return None

class VlessCase(unittest.TestCase):
    """A store, a fake panel and the submit/finish helpers; no tests."""
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.store=Store(Path(self.temp.name));self.api=Api()
        self.patches=[patch('vless.panel_for',return_value=self.api),patch('vless.material',return_value=dict(privateKey='A'*43,publicKey='B'*43,shortId='0123456789abcdef')),patch('vless.secret',side_effect=lambda label:hashlib.sha256(label.encode()).digest()),patch('vless.command',return_value=b''),patch('vless.safe_file'),
                      # Inbound readiness after a restart: no real handshakes here.
                      patch('upgrade_probe.tls_ready',return_value=0.0)]
        for p in self.patches:p.start()
    def tearDown(self):
        for p in self.patches:p.stop()
        self.store.close();self.temp.cleanup()
    def submit(self,p=None,number=1):
        p=p or payload();preview=plan(self.store,dict(id=p['panelId'],payload=json.dumps(p)))
        req=dict(version=1,action='submit',id=f'{number:032x}',kind='vless_apply',count=len(p['resources'])+2,interval=1,payload=json.dumps(p),fingerprint=preview['fingerprint'])
        self.store.request(req);return req
    def job(self,req):return self.store.request(dict(version=1,action='status',id=req['id'],cursor=0))['jobs'][0]
    def finish(self,req):
        for _ in range(8):
            self.store.tick()
            if self.job(req)['status'] in ('succeeded','failed','partially_applied','cancelled'):break
        return self.job(req)

class VlessTests(VlessCase):
    def test_competing_prepared_revision_cannot_overwrite_first_devices_apply(self):
        first_payload = payload()
        other_payload = payload()
        other_payload['users'][0]['enabled'] = False
        other_preview = plan(self.store, dict(id=other_payload['panelId'], payload=json.dumps(other_payload)))
        first = self.submit(first_payload)
        self.assertEqual(self.finish(first)['status'], 'succeeded')
        before = copy.deepcopy(self.api.rows)
        effects = self.api.effects
        stale = dict(version=1, action='submit', id='9'*32, kind='vless_apply',
            count=len(other_payload['resources'])+2, interval=1,
            payload=json.dumps(other_payload), fingerprint=other_preview['fingerprint'])
        self.store.request(stale)
        self.assertEqual(self.finish(stale)['status'], 'failed')
        self.assertEqual(self.api.effects, effects)
        self.assertEqual(self.api.rows, before)
        self.assertIn('vless_conflict', [e['code'] for e in self.job(stale)['events']])

    def test_reality_client_version_is_zero_without_form_input(self):
        from vless import wanted_inbound
        p = payload()
        wanted = wanted_inbound(p, p['resources'][0])
        self.assertEqual(json.loads(wanted['streamSettings'])['realitySettings']['minClientVer'], '0.0.0')

    def test_deleted_id_cannot_resume_but_new_id_gets_new_credentials(self):
        original = self.submit()
        self.assertEqual(self.finish(original)['status'], 'succeeded')
        old_uuid = state(self.store, 'b'*32)[0]['clients'][0]['uuid']
        revoked = payload()
        revoked['users'][0]['enabled'] = False
        revoked['revokedUsers'] = ['c'*32]
        self.assertEqual(self.finish(self.submit(revoked, 2))['status'], 'succeeded')
        self.assertTrue(all(not r['clients'][0]['enabled'] and r['clients'][1]['enabled'] for r in state(self.store, 'b'*32)))
        effects = self.api.effects
        self.store.close()
        self.store = Store(Path(self.temp.name))
        with self.assertRaisesRegex(ValueError, 'revoked_client'):
            self.submit(payload(), 3)
        with self.assertRaisesRegex(ValueError, 'revoked_client'):
            VlessApply(self.store, original).step(1)
        self.assertEqual(self.api.effects, effects)
        recreated = payload()
        recreated['users'][0]['id'] = 'e'*32
        self.assertEqual(self.finish(self.submit(recreated, 4))['status'], 'succeeded')
        clients = state(self.store, 'b'*32)[0]['clients']
        self.assertEqual(clients[0]['id'], 'e'*32)
        self.assertTrue(clients[0]['enabled'])
        self.assertNotEqual(clients[0]['uuid'], old_uuid)

    def test_two_inbounds_have_distinct_stable_personal_credentials(self):
        req=self.submit();self.assertEqual(self.finish(req)['status'],'succeeded')
        self.assertTrue(all(r['sniffing']['enabled'] for r in self.api.rows))
        self.assertEqual(self.api.rows[0]['sniffing']['destOverride'], ['http','tls','quic','fakedns'])
        observed=state(self.store,'b'*32);ids=[u['uuid'] for r in observed for u in r['clients']]
        self.assertEqual(len(set(ids)),4);self.assertTrue(all(r['confirmed'] for r in observed))
        self.assertNotIn(ids[0],self.store.db.execute('SELECT request FROM jobs').fetchone()[0])
        p=payload();p['resources'][0]['name']='Переименован';p['users'][0]['enabled']=False
        second=self.submit(p,2);self.assertEqual(self.finish(second)['status'],'succeeded')
        self.assertEqual(ids,[u['uuid'] for r in state(self.store,'b'*32) for u in r['clients']])
        self.assertGreater(self.api.get_calls, 0)

    def test_prepare_reuses_list_snapshot_and_update_reads_only_target(self):
        req = self.submit()
        before = self.api.list_calls
        self.store.tick()
        self.assertEqual(self.api.list_calls - before, 1)
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        changed = payload()
        changed['users'][0]['enabled'] = False
        req = self.submit(changed, 2)
        self.store.tick()  # Preflight and backup share one snapshot.
        before_list, before_get = self.api.list_calls, self.api.get_calls
        self.store.tick()  # Update the first existing inbound.
        self.assertEqual(self.api.list_calls - before_list, 1)
        self.assertEqual(self.api.get_calls - before_get, 1)
        self.assertEqual(self.finish(req)['status'], 'succeeded')

    def test_point_readback_and_list_annotations_have_same_fingerprint(self):
        self.api.annotate_list=True
        req=self.submit()
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        changed=payload();changed['users'][0]['enabled']=False
        req=self.submit(changed,2)
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        self.assertTrue(all(r['confirmed'] for r in state(self.store,'b'*32)))

    def test_list_only_metadata_falls_back_to_detail_without_hiding_drift(self):
        self.api.extra_list_field = True
        first = self.submit()
        self.assertEqual(self.finish(first)['status'], 'succeeded')
        self.assertTrue(all(row['confirmed'] for row in state(self.store, 'b'*32)))
        changed = payload()
        changed['users'][0]['enabled'] = False
        second = self.submit(changed, 2)
        self.assertEqual(self.finish(second)['status'], 'succeeded')
        # A real edit to the stored row remains a conflict even though the
        # list contains fields that are absent from the detail endpoint.
        self.api.rows[0]['streamSettings']['security'] = 'tls'
        self.assertFalse(state(self.store, 'b'*32)[0]['confirmed'])
        with self.assertRaises(VlessError):
            self.submit(changed, 3)

    def test_resume_saved_final_checkpoint_with_list_metadata(self):
        first = self.submit()
        self.store.tick()  # preflight
        self.store.tick()  # first resource
        self.store.tick()  # second resource
        self.assertEqual(self.job(first)['checkpoint'], 3)
        effects = self.api.effects
        # Emulate a terminal job saved by an older runner just before its
        # final readback. Resuming must verify the existing rows, not reapply.
        self.store.db.execute(
            "UPDATE jobs SET status='partially_applied' WHERE id=?",
            (first['id'],),
        )
        self.store.db.commit()
        self.api.extra_list_field = True
        self.store.request(dict(version=1, action='resume', id=first['id']))
        self.assertEqual(self.finish(first)['status'], 'succeeded')
        self.assertEqual(self.api.effects, effects)

    def test_legacy_list_fingerprint_can_be_verified_after_upgrade(self):
        self.api.annotate_list = True
        first = self.submit()
        self.assertEqual(self.finish(first)['status'], 'succeeded')
        resource = payload()['resources'][0]['id']
        saved = json.loads(self.store.db.execute(
            'SELECT data FROM vless_resources WHERE id=?', (resource,),
        ).fetchone()[0])
        legacy_row = normal(self.api.rows[0])
        legacy_row['originNodeGuid'] = 'panel-guid'
        legacy_row['fallbackParent'] = {'masterId': 42}
        saved['observedHash'] = digest(legacy_row)
        self.store.db.execute(
            'UPDATE vless_resources SET data=? WHERE id=?',
            (json.dumps(saved), resource),
        )
        self.store.db.commit()
        self.assertTrue(state(self.store, 'b'*32)[0]['confirmed'])
        changed = payload()
        changed['users'][0]['enabled'] = False
        self.assertEqual(self.finish(self.submit(changed, 2))['status'], 'succeeded')

    def test_panel_session_reused_but_pinned_version_checked_each_step(self):
        self.patches[0].stop()
        from vless import panel_for
        access = dict(port=12345, username='user', password='secret',
            panelVersion='3.8.0', xrayVersion='26.9.9')
        class Session:
            logins = 0
            version = '26.9.9'
            def login(self, *_):self.logins += 1
            def call(self, path):
                self.assert_path = path
                return dict(panelVersion='3.8.0', xray=dict(version=self.version))
        session = Session()
        try:
            with patch('vless.access_for_panel', return_value=access), patch('vless.PanelApi', return_value=session):
                self.assertIs(panel_for(self.store, 'b'*32), session)
                self.assertIs(panel_for(self.store, 'b'*32), session)
                self.assertEqual(session.logins, 1)
                session.version = 'other'
                with self.assertRaises(VlessError):panel_for(self.store, 'b'*32)
        finally:
            self.patches[0].start()

    def test_panel_session_auto_syncs_external_panel_on_version_upgrade(self):
        self.patches[0].stop()
        from vless import panel_for
        panel_id = 'c' * 32
        access = dict(id=panel_id, port=12345, username='user', password='secret',
            panelVersion='3.8.0', xrayVersion='26.7.28')
        class Session:
            logins = 0
            def login(self, *_): self.logins += 1
            def call(self, path):
                return dict(panelVersion='3.11.0', xray=dict(version='26.10.21'))
        session = Session()
        ext_saved = dict(access)
        try:
            with patch('vless.access_for_panel', side_effect=lambda *a: dict(access)), \
                 patch('vless.PanelApi', return_value=session), \
                 patch('panel_discovery.external_access', return_value=ext_saved), \
                 patch('vless.atomic_file') as mock_atomic:
                # A read-only RPC (plan/state) accepts it but writes nothing.
                self.assertIs(panel_for(self.store, panel_id), session)
                mock_atomic.assert_not_called()
                self.store.current = ('f' * 32, 1)  # Inside a job.
                result = panel_for(self.store, panel_id)
                self.assertIs(result, session)
                self.assertEqual(session.logins, 1)
                self.assertTrue(mock_atomic.called)
                written = json.loads(mock_atomic.call_args.args[1])
                self.assertEqual((written['panelVersion'], written['xrayVersion']), ('3.11.0', '26.10.21'))
        finally:
            self.store.current = None
            self.patches[0].start()

    def test_installed_panel_version_change_needs_its_own_marker(self):
        self.patches[0].stop()
        from vless import panel_for
        panel_id = 'c' * 32
        database = Path(self.temp.name) / 'etc-x-ui'
        database.mkdir()
        access = dict(id=panel_id, port=12345, username='user', password='secret',
            panelVersion='3.8.0', xrayVersion='26.7.28')
        class Session:
            def login(self, *_): pass
            def call(self, path):
                return dict(panelVersion='3.9.0', xray=dict(version='26.7.28'))
        try:
            with patch('vless.access_for_panel', side_effect=lambda *a: dict(access)), \
                 patch('vless.PanelApi', return_value=Session()), \
                 patch('panel_discovery.external_access', return_value=None), \
                 patch('panel.DATABASE', database):
                # The owner marker names another installation: the job id alone
                # (always equal to panel_id) no longer authorizes the change.
                (database / '.tunhub-owner').write_text('d' * 32)
                with self.assertRaises(VlessError):
                    panel_for(self.store, panel_id)
                (database / '.tunhub-owner').write_text(panel_id)
                panel_for(self.store, panel_id)
                self.assertFalse((database / '.tunhub-versions').exists())
                self.store.current = ('f' * 32, 1)
                panel_for(self.store, panel_id)
                recorded = json.loads((database / '.tunhub-versions').read_text())
                self.assertEqual((recorded['id'], recorded['panelVersion']), (panel_id, '3.9.0'))
        finally:
            self.store.current = None
            self.patches[0].start()

    def test_panel_session_evicted_and_retried_on_404_or_auth_failure(self):
        self.patches[0].stop()
        import io
        from urllib.error import HTTPError
        from vless import panel_for
        access = dict(port=12345, username='user', password='secret',
            panelVersion='3.8.0', xrayVersion='26.9.9')
        class Session:
            def __init__(self, fail_first=False):
                self.logins = 0
                self.calls = 0
                self.fail_first = fail_first
            def login(self, *_):
                self.logins += 1
            def call(self, path):
                self.calls += 1
                if self.fail_first and self.calls == 1:
                    raise HTTPError('http://127.0.0.1/status', 404, 'Not Found', hdrs=None, fp=io.BytesIO(b''))
                return dict(panelVersion='3.8.0', xray=dict(version='26.9.9'))
        sessions = [Session(fail_first=False), Session(fail_first=False)]
        try:
            with patch('vless.access_for_panel', return_value=access), patch('vless.PanelApi', side_effect=sessions):
                api1 = panel_for(self.store, 'b'*32)
                self.assertIs(api1, sessions[0])
                # Simulate cached session returning 404 (3x-ui expired session):
                sessions[0].fail_first = True
                sessions[0].calls = 0
                api2 = panel_for(self.store, 'b'*32)
                self.assertIs(api2, sessions[1])
                self.assertEqual(sessions[1].logins, 1)
        finally:
            self.patches[0].start()

    def test_internal_inbound_revokes_our_clients_and_reopens_with_same_credentials(self):
        self.finish(self.submit())
        before=[c['uuid'] for c in state(self.store,'b'*32)[0]['clients']]
        p=payload();p['resources'][0]['internal']=True
        self.assertEqual(self.finish(self.submit(p,2))['status'],'succeeded')
        self.assertTrue(self.api.rows[0]['enable'])
        self.assertEqual(self.api.rows[0]['settings']['clients'],[])
        self.assertEqual(state(self.store,'b'*32)[0]['clients'],[])
        p['resources'][0]['internal']=False
        self.assertEqual(self.finish(self.submit(p,3))['status'],'succeeded')
        self.assertEqual(before,[c['uuid'] for c in state(self.store,'b'*32)[0]['clients']])
    def test_xhttp_options_reach_api_and_conflicts_are_rejected(self):
        p=payload();p['resources'][1]['xhttp']={'xmux':{'maxConnections':'2-3','hKeepAlivePeriod':30},'xPaddingBytes':'200-400','headers':{'X-Fixture':'yes'},'noSSEHeader':True}
        self.assertEqual(self.finish(self.submit(p))['status'],'succeeded')
        observed=self.api.rows[1]['streamSettings']['xhttpSettings']
        self.assertEqual(observed['xmux']['maxConnections'],'2-3')
        self.assertEqual(observed['xPaddingBytes'],'200-400')
        for extra in [{'xmux':{'maxConnections':'2','maxConcurrency':'4'}},{'xPaddingBytes':'400-200'},{'headers':{'Host':'bad'}},{'headers':{'X-Test':'bad\r\nInjected:yes'}},{'uplinkDataPlacement':'cookie'}]:
            p['resources'][1]['xhttp']=extra
            with self.subTest(extra=extra),self.assertRaises((ValueError,VlessError)): parse_payload(json.dumps(p))
    def test_crash_after_panel_effect_resumes_without_duplicate(self):
        req=self.submit();self.store.tick();self.api.crash=True;self.store.tick()
        self.assertEqual(self.job(req)['status'],'partially_applied');self.assertEqual(len(self.api.rows),1)
        self.store.request(dict(version=1,action='resume',id=req['id']));self.assertEqual(self.finish(req)['status'],'succeeded')
        self.assertEqual(len(self.api.rows),2);self.assertEqual(self.api.effects,2)
    def test_drift_and_foreign_inbounds_are_never_overwritten(self):
        req=self.submit();self.finish(req);effects=self.api.effects
        self.api.rows[0]['streamSettings']['externalOption']='foreign'
        with self.assertRaises(VlessError):self.submit(payload(),2)
        self.assertEqual(self.api.effects,effects)
        self.assertFalse(state(self.store,'b'*32)[0]['confirmed'])
    def test_precondition_change_after_preview_causes_no_effect(self):
        req=self.submit();self.api.rows.append(dict(id=44,protocol='vless',port=24500,listen='127.0.0.1',enable=True,remark='Unmanaged',settings={},streamSettings={}))
        job=self.finish(req);self.assertEqual(job['status'],'failed');self.assertEqual(self.api.effects,0)
    def test_cancel_at_safe_checkpoint_preserves_applied_resource(self):
        req=self.submit();self.store.tick();self.store.tick();self.store.request(dict(version=1,action='cancel',id=req['id']))
        job=self.finish(req);self.assertEqual(job['status'],'partially_applied');self.assertEqual(len(self.api.rows),1)
        self.assertTrue((Path(self.temp.name)/('vless-backup-'+req['id']+'.json')).exists())
    def test_delete_only_owned_resource(self):
        req=self.submit();self.finish(req)
        emails = {c['email'] for c in self.api.clients()}
        p=payload();p['resources'][0].update(enabled=False,deleted=True)
        second=self.submit(p,2);self.assertEqual(self.finish(second)['status'],'succeeded');self.assertEqual(len(self.api.rows),1)
        self.assertTrue(state(self.store,'b'*32)[0]['confirmed'])
        self.assertEqual({c['email'] for c in self.api.clients()},
                         {email for email in emails if p['resources'][1]['id'] in email})
    def test_contract_rejects_unknown_fields_injection_invalid_combinations_and_duplicates(self):
        for change in [dict(listen='$(id)'),dict(port=True),dict(endpoint='0.0.0.0'),dict(transport='ws'),dict(transport='raw',security='tls'),dict(transport='xhttp',mode='packet-up'),dict(certificate='/etc/../key')]:
            p=payload();p['resources'][0].update(change)
            with self.subTest(change=change),self.assertRaises((ValueError,VlessError)):parse_payload(json.dumps(p))
        p=payload();p['users'].append(p['users'][0])
        with self.assertRaises(VlessError):parse_payload(json.dumps(p))
    def test_checkpoint_registry_event_atomic_on_storage_error(self):
        req=self.submit();self.store.tick()
        self.store.db.execute("CREATE TRIGGER fail_resource BEFORE INSERT ON vless_resources BEGIN SELECT RAISE(ABORT,'fixture'); END")
        import sqlite3
        with self.assertRaises(sqlite3.Error):self.store.tick()
        self.assertEqual(self.job(req)['checkpoint'],1);self.assertEqual(len(self.api.rows),1)
        self.store.db.execute('DROP TRIGGER fail_resource');self.store.recover();self.assertEqual(self.finish(req)['status'],'succeeded')
        self.assertEqual(len(self.api.rows),2)
    def test_plan_allows_coexisting_inbounds_on_different_listen_ips(self):
        self.api.rows.append(dict(id=99, protocol='vless', port=23401, listen='127.0.0.2', enable=True, remark='other', settings={}, streamSettings={}))
        preview = plan(self.store, dict(id='b'*32, payload=json.dumps(payload())))
        self.assertIn('fingerprint', preview)
    def test_plan_rejects_colliding_port_on_wildcard_or_same_ip(self):
        self.api.rows.append(dict(id=99, protocol='vless', port=23401, listen='0.0.0.0', enable=True, remark='wildcard', settings={}, streamSettings={}))
        with self.assertRaises(VlessError) as ctx:
            plan(self.store, dict(id='b'*32, payload=json.dumps(payload())))
        self.assertEqual(str(ctx.exception), 'vless_port_busy')
    def test_replacing_inbound_on_same_port_in_one_plan(self):
        # Reported on a real server: delete RAW and add XHTTP on the same port
        # -> every plan failed with vless_port_busy and both stayed pending.
        p=payload();req=self.submit(p);self.assertEqual(self.finish(req)['status'],'succeeded')
        old=p['resources'][0];new=spec(3,'xhttp');new.update(port=old['port'],externalPort=old['port'])
        p2=copy.deepcopy(p);p2['resources'][0].update(enabled=False,deleted=True);p2['resources'].insert(0,new)
        second=self.submit(p2,2);self.assertEqual(self.finish(second)['status'],'succeeded')
        ports={(r['port'],r['remark']) for r in self.api.rows}
        self.assertEqual(len(self.api.rows),2)
        self.assertIn((old['port'],marker(p['workspaceId'],new['id'])),ports)
        self.assertNotIn((old['port'],marker(p['workspaceId'],old['id'])),ports)
    def test_port_of_foreign_row_stays_busy_even_when_deleting_own(self):
        p=payload();req=self.submit(p);self.assertEqual(self.finish(req)['status'],'succeeded')
        self.api.rows.append(dict(id=99,protocol='vless',port=23409,listen='0.0.0.0',enable=True,remark='foreign',settings={},streamSettings={}))
        new=spec(3,'xhttp');new.update(port=23409,externalPort=23409)
        p2=copy.deepcopy(p);p2['resources'][0].update(enabled=False,deleted=True);p2['resources'].append(new)
        with self.assertRaises(VlessError) as ctx:plan(self.store,dict(id=p2['panelId'],payload=json.dumps(p2)))
        self.assertEqual(str(ctx.exception),'vless_port_busy')

    def test_plan_allows_transport_change_on_same_port_when_panel_reports_empty_listen(self):
        import socket
        # 3x-ui stores and returns '' or None for wildcard 0.0.0.0 on add/list,
        # while Xray actively holds the port in LISTEN state.
        orig_call = self.api.call
        for index, stored_listen in enumerate(('', None, '0.0.0.0'), 1):
            with self.subTest(stored_listen=stored_listen):
                with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
                    probe.bind(('0.0.0.0', 0))
                    port = probe.getsockname()[1]
                self.api.rows = []
                def api_call(path, data=None, _stored=stored_listen):
                    res = orig_call(path, data)
                    if path.endswith('/add'):
                        self.api.rows[-1]['listen'] = _stored
                    return res
                p = payload()
                p['resources'] = [dict(spec(index, 'raw'), listen='0.0.0.0', port=port, externalPort=port)]
                with patch.object(self.api, 'call', side_effect=api_call):
                    req = self.submit(p, index)
                    self.assertEqual(self.finish(req)['status'], 'succeeded')
                    self.assertEqual(self.api.rows[0]['listen'], stored_listen)
                    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
                        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                        listener.bind(('0.0.0.0', port))
                        listener.listen(1)
                        p2 = copy.deepcopy(p)
                        p2['resources'][0]['transport'] = 'xhttp'
                        preview = plan(self.store, dict(id=p2['panelId'], payload=json.dumps(p2)))
                        self.assertIn('fingerprint', preview)

    def test_plan_allows_moving_listen_address_on_the_port_the_inbound_holds(self):
        import socket
        # Reported on a real server: 0.0.0.0:443 -> <public IP>:443 failed with
        # vless_port_busy, because Xray held the port for this very inbound.
        for index, (held, moved) in enumerate((('0.0.0.0', '127.0.0.1'), ('127.0.0.1', '0.0.0.0')), 1):
            with self.subTest(held=held, moved=moved):
                with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
                    probe.bind(('0.0.0.0', 0))
                    port = probe.getsockname()[1]
                self.api.rows = []
                p = payload()
                p['resources'] = [dict(spec(index, 'raw'), listen=held, port=port, externalPort=port)]
                self.assertEqual(self.finish(self.submit(p, index))['status'], 'succeeded')
                with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as xray:
                    xray.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                    xray.bind((held, port))
                    xray.listen(1)
                    p2 = copy.deepcopy(p)
                    p2['resources'][0]['listen'] = moved
                    self.assertIn('fingerprint', plan(self.store, dict(id=p2['panelId'], payload=json.dumps(p2))))

    def test_plan_allows_port_in_time_wait_but_rejects_active_listener(self):
        import socket
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(('127.0.0.1', 0))
            port_tw = listener.getsockname()[1]
            listener.listen(1)
            with socket.create_connection(('127.0.0.1', port_tw)) as client:
                conn, _ = listener.accept()
                conn.close()
                self.assertEqual(client.recv(1), b'')
        # Confirm port_tw is genuinely in TIME_WAIT (plain bind without SO_REUSEADDR fails).
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as plain:
            with self.assertRaises(OSError):
                plain.bind(('127.0.0.1', port_tw))
        p = payload()
        p['resources'] = [dict(spec(1, 'raw'), listen='127.0.0.1', port=23415, externalPort=23415)]
        req = self.submit(p)
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        p2 = copy.deepcopy(p)
        p2['resources'][0].update(port=port_tw, externalPort=port_tw)
        preview = plan(self.store, dict(id=p2['panelId'], payload=json.dumps(p2)))
        self.assertIn('fingerprint', preview)

        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as active:
            active.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            active.bind(('127.0.0.1', 0))
            port_busy = active.getsockname()[1]
            active.listen(1)
            p3 = copy.deepcopy(p)
            p3['resources'][0].update(port=port_busy, externalPort=port_busy)
            with self.assertRaises(VlessError) as ctx:
                plan(self.store, dict(id=p3['panelId'], payload=json.dumps(p3)))
            self.assertEqual(str(ctx.exception), 'vless_port_busy')
    def test_tls_hostname_mismatch_blocks_before_any_mutation(self):
        p=payload();p['resources'][0].update(transport='xhttp',security='tls',certificate='/fixture.crt',certificateKey='/fixture.key')
        with patch('vless.command',return_value=b'Hostname example.com does NOT match certificate\n'):
            with self.assertRaises(VlessError):self.submit(p)
        self.assertEqual(self.api.effects,0)

    def test_state_reconciles_manually_deleted_panel_inbound(self):
        req = self.submit()
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        self.assertEqual(len(self.api.rows), 2)
        deleted_id = self.api.rows[0]['id']
        self.api.rows = [r for r in self.api.rows if r['id'] != deleted_id]
        st = state(self.store, 'b' * 32)
        self.assertEqual(len(st), 2)
        deleted_obs = [s for s in st if not s['exists']][0]
        self.assertTrue(deleted_obs['deleted'])
        self.assertTrue(deleted_obs['confirmed'])
        self.assertFalse(deleted_obs['exists'])

    def test_preflight_allows_deleting_manually_removed_panel_inbound(self):
        p = payload()
        req = self.submit(p)
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        self.api.rows = self.api.rows[1:]
        p_del = copy.deepcopy(p)
        p_del['resources'][0]['deleted'] = True
        p_del['resources'][0]['enabled'] = False
        preview = plan(self.store, dict(id=p_del['panelId'], payload=json.dumps(p_del)))
        self.assertIn('fingerprint', preview)
        second = self.submit(p_del, 2)
        self.assertEqual(self.finish(second)['status'], 'succeeded')

    def test_preflight_allows_adding_inbound_when_old_was_manually_deleted_from_panel(self):
        p = payload()
        req = self.submit(p)
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        self.api.rows = self.api.rows[1:]
        p_new = copy.deepcopy(p)
        p_new['resources'] = [p['resources'][1], spec(3, 'raw')]
        preview = plan(self.store, dict(id=p_new['panelId'], payload=json.dumps(p_new)))
        self.assertIn('fingerprint', preview)
        second = self.submit(p_new, 2)
        self.assertEqual(self.finish(second)['status'], 'succeeded')

    def test_state_confirms_inbound_after_panel_reinstall_with_new_panel_id(self):
        req = self.submit()
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        self.assertEqual(len(self.api.rows), 2)
        # Panel is reinstalled with a new panel ID
        new_panel_id = 'c' * 32
        st = state(self.store, new_panel_id)
        self.assertEqual(len(st), 2)
        self.assertTrue(all(s['confirmed'] for s in st))
        self.assertTrue(all(s['exists'] for s in st))
        self.assertFalse(any(s['deleted'] for s in st))
        # Verify that stored panelId was updated in vless_resources
        for row in self.store.db.execute('SELECT data FROM vless_resources'):
            data = json.loads(row[0])
            self.assertEqual(data['panelId'], new_panel_id)

    def test_state_recovers_and_confirms_inbound_after_transient_deletion(self):
        req = self.submit()
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        saved_rows = copy.deepcopy(self.api.rows)
        # 3x-ui service is restarting or temporarily empty
        self.api.rows = []
        st_empty = state(self.store, 'b' * 32)
        self.assertTrue(all(s['deleted'] for s in st_empty))
        self.assertFalse(any(s['exists'] for s in st_empty))
        # 3x-ui restarts and inbounds are back
        self.api.rows = saved_rows
        st_recovered = state(self.store, 'b' * 32)
        self.assertEqual(len(st_recovered), 2)
        self.assertTrue(all(s['confirmed'] for s in st_recovered))
        self.assertTrue(all(s['exists'] for s in st_recovered))
        self.assertFalse(any(s['deleted'] for s in st_recovered))
        # Verify that observedHash was restored
        for row in self.store.db.execute('SELECT data FROM vless_resources'):
            data = json.loads(row[0])
            self.assertIsNotNone(data['observedHash'])
            self.assertFalse(data['deleted'])

    def test_state_and_preflight_confirm_recreated_inbound_cleanly(self):
        p = payload()
        req = self.submit(p)
        self.assertEqual(self.finish(req)['status'], 'succeeded')
        # Recreate inbound in 3x-ui (e.g. traffic reset or reinstalled panel recreating inbounds)
        # Clear observedHash in stored resources to simulate hash mismatch
        for rid in (r['id'] for r in p['resources']):
            row = self.store.db.execute('SELECT data FROM vless_resources WHERE id=?', (rid,)).fetchone()
            data = json.loads(row[0])
            data['observedHash'] = '0' * 64
            self.store.db.execute('UPDATE vless_resources SET data=? WHERE id=?', (canonical(data), rid))
        # state() should validate against expected spec and confirm
        st = state(self.store, p['panelId'])
        self.assertEqual(len(st), 2)
        self.assertTrue(all(s['confirmed'] for s in st))
        # preflight() / plan() should accept cleanly without vless_conflict
        preview = plan(self.store, dict(id=p['panelId'], payload=json.dumps(p)))
        self.assertIn('fingerprint', preview)
        second = self.submit(p, 2)
        self.assertEqual(self.finish(second)['status'], 'succeeded')

    def test_vless_subset_resilience_and_clients_isolation(self):
        """subset() tolerates default 3x-ui fields and empty transport configs, but rejects extra clients."""
        from vless import subset, normal
        req = self.submit()
        self.assertEqual(self.finish(req)['status'], 'succeeded')

        desired = normal(self.api.rows[0])
        for k in ('id', 'tag', 'up', 'down', 'total', 'userId', 'nodeId'):
            desired.pop(k, None)
        dirty_actual = copy.deepcopy(desired)
        # 3x-ui adds default fields: allocate, empty xhttpSettings, reordered destOverride
        dirty_actual['allocate'] = {'strategy': 'always', 'refresh': 5, 'concurrency': 3}
        dirty_actual['streamSettings']['xhttpSettings'] = None
        dirty_actual['sniffing']['destOverride'] = ['tls', 'http', 'fakedns', 'quic']

        # subset should accept despite order of destOverride and extra 3x-ui defaults
        self.assertTrue(subset(desired, dirty_actual))

        # But if an unmanaged extra client is injected into actual:
        with_extra_client = copy.deepcopy(dirty_actual)
        with_extra_client['settings']['clients'].append({'id': 'intruder-uuid', 'email': 'intruder@evil.com', 'enable': True})
        self.assertFalse(subset(desired, with_extra_client))

        # And if a client has different id:
        with_wrong_client = copy.deepcopy(dirty_actual)
        with_wrong_client['settings']['clients'][0]['id'] = 'different-uuid'
        self.assertFalse(subset(desired, with_wrong_client))

        # And foreign streamSettings key is rejected
        with_foreign_key = copy.deepcopy(dirty_actual)
        with_foreign_key['streamSettings']['maliciousKey'] = 'value'
        self.assertFalse(subset(desired, with_foreign_key))

    def test_vless_3xui_311_normalization(self):
        """Realistic JSON dump from 3x-ui 3.11+ (dest instead of target, masked privateKey, empty externalProxy) passes verify_inbound_spec."""
        from vless import verify_inbound_spec
        desired = {
            'enable': True,
            'port': 443,
            'protocol': 'vless',
            'listen': '::',
            'settings': {
                'clients': [{'id': '11111111-2222-3333-4444-555555555555', 'flow': 'xtls-rprx-vision', 'enable': True}],
                'decryption': 'none',
                'fallbacks': [],
            },
            'streamSettings': {
                'network': 'xhttp',
                'security': 'reality',
                'realitySettings': {
                    'show': False,
                    'target': 'example.com:443',
                    'xver': 0,
                    'minClientVer': '0.0.0',
                    'serverNames': ['example.com'],
                    'privateKey': 'REALITY_PRIV_KEY',
                    'shortIds': ['0123456789abcdef'],
                    'settings': {
                        'publicKey': 'REALITY_PUB_KEY',
                        'fingerprint': 'chrome',
                        'serverName': 'example.com',
                        'spiderX': '/',
                    },
                },
                'xhttpSettings': {
                    'path': '/stream',
                    'host': 'example.com',
                    'mode': 'auto',
                },
            },
            'sniffing': {
                'enabled': True,
                'destOverride': ['http', 'tls', 'quic', 'fakedns'],
                'metadataOnly': False,
                'routeOnly': False,
            },
        }

        actual_3xui = {
            'id': 10,
            'up': 123456,
            'down': 654321,
            'total': 777777,
            'remark': 'TunHub:workspace1:inbound1',
            'enable': True,
            'port': 443,
            'protocol': 'vless',
            'listen': '::',
            'settings': json.dumps({
                'clients': [{
                    'id': '11111111-2222-3333-4444-555555555555',
                    'flow': 'xtls-rprx-vision',
                    'email': 'ar_inbound1_user1',
                    'limitIp': 0,
                    'totalGB': 0,
                    'expiryTime': 0,
                    'enable': True,
                    'tgId': 0,
                    'subId': '',
                    'reset': 0,
                    'delayedTime': 0,
                    'createdAt': 1731790000000,
                    'updatedAt': 1731790000000,
                }],
                'decryption': 'none',
                'fallbacks': [],
            }),
            'streamSettings': json.dumps({
                'network': 'xhttp',
                'security': 'reality',
                'externalProxy': [],
                'dialerProxy': '',
                'sockopt': None,
                'tcpSettings': {},
                'wsSettings': {},
                'grpcSettings': {},
                'realitySettings': {
                    'show': False,
                    'dest': 'example.com:443',
                    'xver': 0,
                    'serverNames': ['example.com'],
                    'privateKey': '***',
                    'shortIds': ['0123456789abcdef'],
                    'settings': {
                        'publicKey': 'REALITY_PUB_KEY',
                        'fingerprint': 'chrome',
                        'serverName': 'example.com',
                        'spiderX': '/',
                    },
                },
                'xhttpSettings': {
                    'path': '/stream',
                    'host': 'example.com',
                    'mode': 'auto',
                },
            }),
            'sniffing': json.dumps({
                'enabled': True,
                'destOverride': ['http', 'tls', 'quic', 'fakedns'],
                'metadataOnly': False,
                'routeOnly': False,
            }),
        }

        ok, reasons = verify_inbound_spec(desired, actual_3xui)
        self.assertTrue(ok, f"Expected verification to succeed, got reasons: {reasons}")
        self.assertEqual(reasons, [])

    def test_vless_rogue_client_rejected(self):
        """When 3x-ui inbound has an unauthorized client, verify_inbound_spec rejects it with rogue_clients_detected."""
        from vless import verify_inbound_spec
        desired = {
            'enable': True,
            'port': 443,
            'protocol': 'vless',
            'settings': {
                'clients': [{'id': '11111111-2222-3333-4444-555555555555', 'enable': True}],
            },
            'streamSettings': {'network': 'tcp', 'security': 'none'},
        }
        actual_with_rogue = {
            'enable': True,
            'port': 443,
            'protocol': 'vless',
            'settings': {
                'clients': [
                    {'id': '11111111-2222-3333-4444-555555555555', 'enable': True},
                    {'id': '99999999-9999-9999-9999-999999999999', 'enable': True},
                ],
            },
            'streamSettings': {'network': 'tcp', 'security': 'none'},
        }
        ok, reasons = verify_inbound_spec(desired, actual_with_rogue)
        self.assertFalse(ok)
        self.assertIn('rogue_clients_detected', reasons)

    def test_changed_transport_settings_are_applied_not_assumed(self):
        """Fields the old comparison ignored: each change must reach the panel."""
        p = payload()
        p['resources'][1]['xhttp'] = {'xPaddingBytes': '100-200'}
        self.assertEqual(self.finish(self.submit(p))['status'], 'succeeded')
        changes = [
            (1, 'xhttp', {'xPaddingBytes': '300-600'}, lambda s: s['xhttpSettings']['xPaddingBytes'], '300-600'),
            (1, 'xhttp', {'xPaddingBytes': '300-600', 'headers': {'X-Fixture': 'yes'}}, lambda s: s['xhttpSettings']['headers'], {'X-Fixture': 'yes'}),
            (0, 'fingerprint', 'firefox', lambda s: s['realitySettings']['settings']['fingerprint'], 'firefox'),
        ]
        for number, (index, key, value, read, expected) in enumerate(changes, 2):
            with self.subTest(key=key, value=value):
                p = copy.deepcopy(p)
                p['resources'][index][key] = value
                effects = self.api.effects
                self.assertEqual(self.finish(self.submit(p, number))['status'], 'succeeded')
                self.assertEqual(self.api.effects, effects + 1)
                row = next(r for r in self.api.rows if r['remark'] == marker(p['workspaceId'], p['resources'][index]['id']))
                self.assertEqual(read(row['streamSettings']), expected)

    def test_tls_certificate_path_change_is_applied(self):
        p = payload()
        p['resources'] = [p['resources'][1]]
        p['resources'][0].update(security='tls', certificate='/etc/old.crt', certificateKey='/etc/old.key')
        with patch('vless.command', return_value=b'Hostname example.com does match certificate\n'):
            self.assertEqual(self.finish(self.submit(p))['status'], 'succeeded')
            p['resources'][0].update(certificate='/etc/new.crt', certificateKey='/etc/new.key')
            effects = self.api.effects
            self.assertEqual(self.finish(self.submit(p, 2))['status'], 'succeeded')
        self.assertEqual(self.api.effects, effects + 1)
        certificate = self.api.rows[0]['streamSettings']['tlsSettings']['certificates'][0]
        self.assertEqual((certificate['certificateFile'], certificate['keyFile']), ('/etc/new.crt', '/etc/new.key'))

    def test_inbound_spec_compares_every_field_that_is_sent(self):
        from vless import verify_inbound_spec, wanted_inbound
        p = payload()
        tls = dict(p['resources'][1], security='tls', certificate='/etc/a.crt', certificateKey='/etc/a.key',
                   xhttp={'xPaddingBytes': '100-200', 'xmux': {'maxConnections': '2'}, 'headers': {'X-A': '1'}})
        for resource in (p['resources'][0], tls):
            base = normal(wanted_inbound(p, resource))
            self.assertEqual(verify_inbound_spec(base, copy.deepcopy(base)), (True, []))
            # A panel may add neutral defaults.
            added = copy.deepcopy(base)
            added['streamSettings'].setdefault('tlsSettings' if resource is tls else 'realitySettings', {})['maxTimediff'] = 0
            added['sniffing']['ipsExcluded'] = []
            self.assertTrue(verify_inbound_spec(base, added)[0])
            # ...and fields of its own outside the sections TunHub owns.
            panel = copy.deepcopy(base)
            panel['settings']['encryption'] = 'none'
            panel['sniffing']['domainsExcluded'] = ['courier.push.apple.com']
            if resource is tls:
                panel['streamSettings']['tlsSettings']['certificates'][0]['ocspStapling'] = 3600
            self.assertTrue(verify_inbound_spec(base, panel)[0], verify_inbound_spec(base, panel)[1])
        edits = [
            lambda r: r['streamSettings']['tlsSettings']['certificates'][0].update(certificateFile='/etc/b.crt'),
            lambda r: r['streamSettings']['tlsSettings'].update(minVersion='1.3'),
            lambda r: r['streamSettings']['xhttpSettings'].update(xPaddingBytes='100-900'),
            lambda r: r['streamSettings']['xhttpSettings']['xmux'].update(maxConnections='4'),
            lambda r: r['streamSettings']['xhttpSettings'].update(headers={'X-A': '2'}),
            lambda r: r['streamSettings']['xhttpSettings'].update(sessionIDTable=True),
            lambda r: r['sniffing'].update(enabled=False),
            lambda r: r.update(remark='Renamed'),
            lambda r: r.update(listen='0.0.0.0'),
        ]
        base = normal(wanted_inbound(p, tls))
        for edit in edits:
            actual = copy.deepcopy(base); edit(actual)
            self.assertFalse(verify_inbound_spec(base, actual)[0], actual)
        base = normal(wanted_inbound(p, p['resources'][0]))
        for edit in (lambda r: r['streamSettings']['realitySettings']['settings'].update(fingerprint='safari'),
                     lambda r: r['streamSettings']['realitySettings']['settings'].update(spiderX='/x'),
                     lambda r: r['streamSettings']['realitySettings'].update(xver=1),
                     lambda r: r['streamSettings']['realitySettings'].update(serverNames=['other.example'])):
            actual = copy.deepcopy(base); edit(actual)
            self.assertFalse(verify_inbound_spec(base, actual)[0], actual)

    def test_inbound_spec_matches_clients_without_an_id(self):
        # Foreign Trojan/Shadowsocks inbounds (observed edits) key clients by password.
        from vless import verify_inbound_spec
        base = dict(remark='t', settings=dict(clients=[dict(password='p1', email='a'), dict(password='p2', email='b')]))
        self.assertTrue(verify_inbound_spec(base, copy.deepcopy(base))[0])
        rogue = copy.deepcopy(base); rogue['settings']['clients'].append(dict(password='p3', email='c'))
        self.assertIn('rogue_clients_detected', verify_inbound_spec(base, rogue)[1])
        changed = copy.deepcopy(base); changed['settings']['clients'][1]['email'] = 'other'
        self.assertFalse(verify_inbound_spec(base, changed)[0])

    def test_rollback_restores_only_this_workspace_and_keeps_a_failed_backup(self):
        req = self.submit()
        self.store.tick()  # Checkpoint 0 writes the backup.
        job = VlessApply(self.store, req)
        backup = Path(self.temp.name) / ('vless-backup-' + req['id'] + '.json')
        self.assertTrue(backup.exists())
        other = dict(workspaceId='e' * 32, note='"workspaceId":"' + 'a' * 32 + '"')
        self.store.db.execute('INSERT INTO vless_resources VALUES (?,?)', ('9' * 32, canonical(other)))
        self.store.db.commit()
        effects = self.api.effects
        job.rollback()
        self.assertFalse(backup.exists())
        self.assertEqual(self.api.effects, effects)  # Nothing on the panel to undo.
        kept = self.store.db.execute('SELECT data FROM vless_resources WHERE id=?', ('9' * 32,)).fetchone()
        self.assertEqual(json.loads(kept[0]), other)
        backup.write_text('{broken')
        with self.assertRaises(ValueError):
            job.rollback()
        self.assertTrue(backup.exists())

    def test_reality_material_is_derived_once_per_process(self):
        self.patches[1].stop(); self.patches[2].stop()
        import vless
        try:
            key = Path(self.temp.name) / 'key'; key.write_bytes(bytes(range(32)))
            calls = []
            def openssl(argv, input_data=None, **_):
                calls.append(argv)
                return b'\x00' * 12 + hashlib.sha256(input_data).digest()
            with patch('vless.KEY', key), patch('vless.command', side_effect=openssl), \
                    patch('pathlib.Path.read_bytes', autospec=True, side_effect=Path.read_bytes) as reads:
                first = vless.material('a' * 32, 'b' * 32)
                self.assertEqual(vless.material('a' * 32, 'b' * 32), first)
                vless.client_id('a' * 32, 'b' * 32, 'c' * 32)
                vless.client_id('a' * 32, 'b' * 32, 'd' * 32)
            self.assertEqual(len(calls), 1)
            self.assertEqual(sum(1 for c in reads.call_args_list if c.args[0] == key), 1)
        finally:
            self.patches[1].start(); self.patches[2].start()


class XrayRestartTests(VlessCase):
    """A client-only change is served by the running Xray without a restart
    only when its API shows exactly the wanted clients."""
    def live(self, tag):
        from vless import _wanted_clients
        row = next(r for r in self.api.rows if r.get('tag') == tag)
        return _wanted_clients(row)

    def revoke(self, number=2):
        changed = payload()
        changed['users'][0]['enabled'] = False
        changed['revokedUsers'] = ['c'*32]
        return self.finish(self.submit(changed, number))

    def provisioned(self):
        self.assertEqual(self.finish(self.submit())['status'], 'succeeded')
        self.api.restarts = 0

    def test_matching_live_clients_skip_the_restart(self):
        self.provisioned()
        with patch('vless._api_address', return_value='127.0.0.1:62789'), \
                patch('vless._live_clients', side_effect=lambda address, tag: self.live(tag)) as live:
            self.assertEqual(self.revoke()['status'], 'succeeded')
        self.assertEqual(self.api.restarts, 0)
        self.assertEqual(live.call_count, 2)
        self.assertTrue(all(not r['clients'][0]['enabled'] for r in state(self.store, 'b'*32)))

    def test_a_revoked_client_still_served_restarts(self):
        self.provisioned()
        stale = {('stale@x', 'f'*36, '')}
        with patch('vless._api_address', return_value='127.0.0.1:62789'), \
                patch('vless._live_clients', side_effect=lambda address, tag: self.live(tag) | stale):
            self.assertEqual(self.revoke()['status'], 'succeeded')
        self.assertEqual(self.api.restarts, 1)

    def test_an_api_without_answer_restarts(self):
        self.provisioned()
        for address, answer in (('127.0.0.1:62789', None), (None, set())):
            with patch('vless._api_address', return_value=address), \
                    patch('vless._live_clients', return_value=answer):
                self.api.restarts = 0
                # Each round changes Bob's access, so there is something to serve.
                p = payload()
                p['users'][1]['enabled'] = address is None
                self.assertEqual(self.finish(self.submit(p, 3 if address else 4))['status'], 'succeeded')
            self.assertEqual(self.api.restarts, 1)

    def test_an_inbound_change_restarts_even_when_clients_match(self):
        self.provisioned()
        moved = payload()
        moved['resources'][0]['port'] += 100
        with patch('vless._api_address', return_value='127.0.0.1:62789'), \
                patch('vless._live_clients', side_effect=lambda address, tag: self.live(tag)):
            self.assertEqual(self.finish(self.submit(moved, 5))['status'], 'succeeded')
        self.assertEqual(self.api.restarts, 1)

    def test_a_new_inbound_restarts(self):
        with patch('vless._api_address', return_value='127.0.0.1:62789'), \
                patch('vless._live_clients', side_effect=lambda address, tag: self.live(tag)):
            self.assertEqual(self.finish(self.submit())['status'], 'succeeded')
        self.assertEqual(self.api.restarts, 1)

    def readiness(self, job):
        return [e['code'] for e in job['events'] if e['code'] in ('inbound_ready', 'inbound_not_ready')]

    def tls_only(self):
        p = payload()
        for r in p['resources']:
            r.update(transport='xhttp', security='tls', certificate='/fixture.crt', certificateKey='/fixture.key')
        return p

    def test_a_restart_waits_for_every_job_inbound(self):
        with patch('upgrade_probe.tls_ready', return_value=0.0) as ready:
            job = self.finish(self.submit())
        self.assertEqual(job['status'], 'succeeded')
        self.assertEqual([c.args[:3] for c in ready.call_args_list],
                         [('127.0.0.1', 23401, 'example.com'), ('127.0.0.1', 23402, 'example.com')])
        # One shared, bounded deadline for the whole job.
        self.assertEqual(len({c.args[3] for c in ready.call_args_list}), 1)

    def test_a_restarted_reality_inbound_is_not_confirmed_by_a_tls_handshake(self):
        # REALITY holds its clients' handshakes until its probe of the target
        # ended; a handshake without its keys passes before that.
        with patch('upgrade_probe.tls_ready', return_value=0.0):
            job = self.finish(self.submit())
        self.assertEqual(self.readiness(job), ['inbound_not_ready'])

    def test_restarted_tls_inbounds_that_answer_are_reported_ready(self):
        with patch('upgrade_probe.tls_ready', return_value=0.0) as ready, \
                patch('vless.command', return_value=b'Hostname example.com does match certificate\n'):
            job = self.finish(self.submit(self.tls_only()))
        self.assertEqual(job['status'], 'succeeded')
        self.assertEqual(len(ready.call_args_list), 2)
        self.assertEqual(self.readiness(job), ['inbound_ready'])
        # Reported with the last step, before its own step event.
        codes = [e['code'] for e in job['events']]
        self.assertEqual(codes[-3:], ['inbound_ready', 'vless_checking', 'succeeded'])

    def test_a_job_that_only_deletes_is_ready(self):
        self.assertEqual(self.finish(self.submit())['status'], 'succeeded')
        p = payload()
        for r in p['resources']:
            r.update(deleted=True, enabled=False)
        with patch('upgrade_probe.tls_ready') as ready:
            job = self.finish(self.submit(p, 2))
        self.assertEqual(job['status'], 'succeeded')
        ready.assert_not_called()
        self.assertEqual(self.readiness(job), ['inbound_ready'])

    def test_not_ready_is_logged_and_reported_and_the_job_still_succeeds(self):
        import io
        with patch('upgrade_probe.tls_ready', return_value=None), patch('sys.stderr', new_callable=io.StringIO) as err:
            job = self.finish(self.submit())
        self.assertEqual(job['status'], 'succeeded')
        self.assertEqual(self.readiness(job), ['inbound_not_ready'])
        self.assertIn('inbounds not ready', err.getvalue())
        self.assertIn('2 of 2', err.getvalue())
        self.assertNotIn('example.com', err.getvalue())

    def test_one_late_inbound_is_not_ready(self):
        with patch('upgrade_probe.tls_ready', side_effect=[0.0, None]), \
                patch('vless.command', return_value=b'Hostname example.com does match certificate\n'):
            job = self.finish(self.submit(self.tls_only()))
        self.assertEqual(self.readiness(job), ['inbound_not_ready'])

    def test_no_restart_no_wait_and_ready(self):
        self.provisioned()
        with patch('vless._api_address', return_value='127.0.0.1:62789'), \
                patch('vless._live_clients', side_effect=lambda address, tag: self.live(tag)), \
                patch('upgrade_probe.tls_ready') as ready:
            job = self.revoke()
        self.assertEqual(job['status'], 'succeeded')
        ready.assert_not_called()
        self.assertEqual(self.readiness(job), ['inbound_ready'])

    def test_disabled_and_deleted_inbounds_are_not_awaited_tls_ones_are(self):
        p = payload()
        p['resources'][1]['enabled'] = False
        self.assertEqual(self.finish(self.submit(p))['status'], 'succeeded')
        from vless import job_rows, tls_endpoints
        rows = self.api.call('/panel/api/inbounds/list')
        self.assertEqual(tls_endpoints(job_rows(rows, p)), [('127.0.0.1', 23401, 'example.com')])
        p['resources'][0]['deleted'] = True
        self.assertEqual([row['port'] for row in job_rows(rows, p)], [23402])
        self.assertEqual(tls_endpoints(job_rows(rows, p)), [])
        tls = copy.deepcopy(rows[0]); stream = normal(tls)['streamSettings']; stream['security'] = 'tls'
        stream.pop('realitySettings', None); stream['tlsSettings'] = dict(serverName='tls.example')
        tls['streamSettings'] = json.dumps(stream)
        plain = copy.deepcopy(rows[0]); stream = normal(plain)['streamSettings']; stream['security'] = 'none'
        plain['streamSettings'] = json.dumps(stream)
        unnamed = copy.deepcopy(tls); stream = normal(unnamed)['streamSettings']; stream['tlsSettings'] = {}
        unnamed['streamSettings'] = json.dumps(stream)
        wild = dict(copy.deepcopy(rows[0]), listen='')
        socket_path = dict(copy.deepcopy(rows[0]), listen='/run/x.sock')
        self.assertEqual(tls_endpoints([tls, plain, unnamed, wild, socket_path]),
                         [('127.0.0.1', 23401, 'tls.example'), ('127.0.0.1', 23401, 'example.com')])


class RealityMaterialTests(unittest.TestCase):
    def test_regenerate_changes_only_reality_material_and_is_stable_on_retry(self):
        from vless import material
        with tempfile.TemporaryDirectory() as directory:
            key=Path(directory)/'key';key.write_bytes(bytes(range(32)))
            with patch('vless.KEY',key),patch('vless.safe_file'):
                original=material('a'*32,'b'*32)
                regenerated=material('a'*32,'b'*32,'c'*32)
                self.assertEqual(regenerated,material('a'*32,'b'*32,'c'*32))
                self.assertNotEqual(original['publicKey'],regenerated['publicKey'])
                self.assertNotEqual(original['shortId'],regenerated['shortId'])
                self.assertEqual([len(x) for x in regenerated['shortIds']],list(range(2,17,2)))
                before=client_id('a'*32,'b'*32,'d'*32)
                material('a'*32,'b'*32,'e'*32)
                self.assertEqual(before,client_id('a'*32,'b'*32,'d'*32))

if __name__=='__main__':unittest.main()


class PanelUpgradeObservationTests(unittest.TestCase):
    """3x-ui upgrades add columns with defaults (3.11: excludeFromSub=false)."""

    def setUp(self):
        from vless import observed_fingerprint
        self.fp = observed_fingerprint
        self.before = {'id': 1, 'remark': 'TunHub:a:b', 'enable': True, 'port': 443, 'protocol': 'vless',
                       'settings': {'clients': [{'id': 'u', 'email': 'e', 'enable': True}]},
                       'streamSettings': {'network': 'tcp'}, 'disableFlow': False, 'shareAddr': ''}
        self.observed = digest(self.before)

    def test_added_default_column_keeps_the_observation(self):
        after = {**self.before, 'excludeFromSub': False}
        self.assertEqual(self.fp(after, self.observed), self.observed)

    def test_added_non_default_column_is_a_change(self):
        after = {**self.before, 'excludeFromSub': True}
        self.assertNotEqual(self.fp(after, self.observed), self.observed)

    def test_real_edit_is_still_detected(self):
        after = {**self.before, 'port': 8443, 'excludeFromSub': False}
        self.assertNotEqual(self.fp(after, self.observed), self.observed)
        after = {**self.before, 'disableFlow': True}
        self.assertNotEqual(self.fp(after, self.observed), self.observed)

    def test_structural_default_is_never_dropped(self):
        after = {**self.before, 'enable': False}
        self.assertNotEqual(self.fp(after, self.observed), self.observed)
