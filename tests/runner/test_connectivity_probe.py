import copy
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import connectivity_probe as probe
import managed_existing
import awg
import tt
import vless
import test_managed_existing as adoption_fixture
import test_vless as vless_fixture


def probe_api(api):
    original = api.call
    def call(path, data=None):
        if path == '/panel/api/clients/add' or path.startswith('/panel/api/clients/del/'):
            # This fixture is a panel without the 3.7+ client routes.
            import urllib.error
            raise urllib.error.HTTPError(path, 404, 'Not Found', {}, None)
        if path.endswith('/addClient'):
            row = next(r for r in api.rows if r['id'] == data['id'])
            row['settings']['clients'].extend(json.loads(data['settings'])['clients'])
            api.effects += 1
        elif '/delClient/' in path:
            rid, key = path.split('/')[-3], path.split('/')[-1]
            row = next(r for r in api.rows if r['id'] == int(rid))
            row['settings']['clients'] = [c for c in row['settings']['clients'] if c['id'] != key]
            api.effects += 1
        else:
            return original(path, data)
    api.call = call


class AdoptedProbeTests(unittest.TestCase):
    def setUp(self):
        adoption_fixture.AdoptionTests.setUp(self)
        patcher=patch.object(probe,'safe_file');patcher.start();self.patches.append(patcher)
    tearDown = adoption_fixture.AdoptionTests.tearDown
    awg_snapshot = adoption_fixture.AdoptionTests.awg_snapshot
    awg_write = adoption_fixture.AdoptionTests.awg_write
    tt_snapshot = adoption_fixture.AdoptionTests.tt_snapshot
    tt_write = adoption_fixture.AdoptionTests.tt_write
    payload = adoption_fixture.AdoptionTests.payload
    submit = adoption_fixture.AdoptionTests.submit
    finish = adoption_fixture.AdoptionTests.finish
    def awg_exec(self, resource, args, data=None, check=True):
        if 'remove' in args:
            self.runtime = probe.remove_peer(self.runtime, args[-2])
        return adoption_fixture.AdoptionTests.awg_exec(self, resource, args, data, check)

    def begin(self, protocol, number=1):
        p = self.payload(protocol)
        self.assertEqual(self.finish(self.submit(p, protocol, number))['status'], 'succeeded')
        request = dict(version=1, action='probe_begin', id=f'{number+100:032x}', payload=json.dumps(dict(
            protocol=protocol, resource='b'*32, workspace='a'*32, spec=p['resources'][0])))
        return request

    def test_all_protocols_temporary_access_does_not_enter_managed_clients(self):
        probe_api(self.api)
        for i, protocol in enumerate(('vless','awg','tt'),1):
            with self.subTest(protocol=protocol), patch.object(probe,'arm'), patch.object(probe,'retire'):
                req=self.begin(protocol,i)
                before=copy.deepcopy(dict(vless=vless.owned_rows, awg=awg.owned, tt=tt.owned)[protocol](self.store))
                raw_before=self.raw; credentials_before=self.credentials; rows_before=copy.deepcopy(self.api.rows)
                result=self.store.request(req)
                self.assertEqual(result['code'],'ok', result)
                info=result['connectionProbe']; self.assertEqual(info['observation']['clients'][0]['id'],req['id'])
                self.assertEqual(dict(vless=vless.owned_rows, awg=awg.owned, tt=tt.owned)[protocol](self.store),before)
                self.assertEqual(self.store.request(req)['connectionProbe'],info)
                end=self.store.request(dict(version=1,action='probe_end',id=req['id']))
                self.assertEqual(end['connectionProbe'],dict(closed=True,stable=True),end)
                self.assertEqual(self.raw,raw_before);self.assertEqual(self.credentials,credentials_before)
                self.assertEqual(self.api.rows,rows_before)
                private=probe.load(self.store,req['id']);self.assertEqual(private['status'],'closed')
                self.assertNotIn('saved',private);self.assertNotIn('observation',private)

    def test_unmanaged_all_protocols_are_probed_without_adoption(self):
        probe_api(self.api)
        for i, protocol in enumerate(('vless','awg','tt')):
            with self.subTest(protocol=protocol), patch.object(probe,'arm'), patch.object(probe,'retire'):
                p=self.payload(protocol)
                req=dict(version=1,action='probe_begin',id=f'{i+200:032x}',payload=json.dumps(dict(protocol=protocol,resource='b'*32,workspace='a'*32,spec=p['resources'][0],external=True)))
                original=([vless.normal(r) for r in self.api.rows],self.raw,self.credentials)
                response=self.store.request(req);self.assertEqual(response['code'],'ok',response)
                self.assertEqual(managed_existing.records(self.store,protocol),{})
                self.assertEqual(probe.end(self.store,req['id']),dict(closed=True,stable=True))
                self.assertEqual(([vless.normal(r) for r in self.api.rows],self.raw,self.credentials),original)

    def test_cleanup_preserves_concurrent_file_and_runtime_peers(self):
        with patch.object(probe,'arm'), patch.object(probe,'retire'):
            req=self.begin('awg');self.assertEqual(self.store.request(req)['code'],'ok')
            foreign='\n[Peer]\nPublicKey = BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ=\nAllowedIPs = 10.9.0.20/32\n'
            self.raw+=foreign;self.runtime+=foreign
            runtime_only='\n[Peer]\nPublicKey = BQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQU=\nAllowedIPs = 10.9.0.21/32\n'
            self.runtime+=runtime_only
            end=self.store.request(dict(version=1,action='probe_end',id=req['id']))
            self.assertEqual(end['connectionProbe'],dict(closed=True,stable=False),end)
            self.assertIn(foreign,self.raw);self.assertIn(runtime_only,self.runtime)

    def test_external_vless_traffic_counters_do_not_invalidate_probe(self):
        probe_api(self.api)
        with patch.object(probe, 'arm'), patch.object(probe, 'retire'):
            p = self.payload('vless')
            req = dict(version=1, action='probe_begin', id='e'*32,
                       payload=json.dumps(dict(protocol='vless', resource='b'*32,
                           workspace='a'*32, spec=p['resources'][0], external=True)))
            response = self.store.request(req)
            self.assertEqual(response['code'], 'ok', response)
            before = copy.deepcopy(vless.normal(self.api.rows[0]))
            self.api.rows[0].update(up=1024, down=8192, allTime=9216,
                clientStats=[dict(id=1, up=1024, down=8192, lastOnline=123456)])
            # Panel JSON formatting, client order and timestamps are not settings.
            settings = self.api.rows[0]['settings']
            for client in settings['clients']:
                client['updated_at'] = 123456
            settings['clients'].reverse()
            self.api.rows[0]['settings'] = json.dumps(settings, indent=2)
            self.assertEqual(vless.normal(self.api.rows[0]), before)
            self.assertEqual(self.store.request(req)['connectionProbe'], response['connectionProbe'])
            self.api.rows[0]['settings'] = settings  # fixture API expects a map
            self.assertEqual(probe.end(self.store, req['id']), dict(closed=True, stable=True))
            self.assertEqual(len(self.api.rows[0]['settings']['clients']), 1)
            self.assertEqual(self.api.rows[0]['up'], 1024)

    def test_external_vless_actual_changes_invalidate_probe_and_survive_cleanup(self):
        probe_api(self.api)
        with patch.object(probe, 'arm'), patch.object(probe, 'retire'):
            p = self.payload('vless')
            req = dict(version=1, action='probe_begin', id='e'*32,
                       payload=json.dumps(dict(protocol='vless', resource='b'*32,
                           workspace='a'*32, spec=p['resources'][0], external=True)))
            self.assertEqual(self.store.request(req)['code'], 'ok')
            self.api.rows[0]['streamSettings']['sockopt']['tcpFastOpen'] = False
            foreign = dict(id='99999999-9999-4999-8999-999999999999', email='added', enable=True)
            self.api.rows[0]['settings']['clients'].append(foreign)
            self.assertEqual(probe.end(self.store, req['id']), dict(closed=True, stable=False))
            self.assertFalse(self.api.rows[0]['streamSettings']['sockopt']['tcpFastOpen'])
            self.assertIn(foreign, self.api.rows[0]['settings']['clients'])
            self.assertEqual(len(self.api.rows[0]['settings']['clients']), 2)

    def test_cleanup_preserves_concurrent_tt_user(self):
        with patch.object(probe,'arm'), patch.object(probe,'retire'):
            req=self.begin('tt');self.assertEqual(self.store.request(req)['code'],'ok')
            self.credentials+='\n[[client]]\nusername="added"\npassword="foreign-two"\n'
            end=self.store.request(dict(version=1,action='probe_end',id=req['id']))
            self.assertEqual(end['connectionProbe'],dict(closed=True,stable=False),end)
            self.assertIn('added',self.credentials);self.assertIn('foreign-two',self.credentials)

    def test_watchdog_must_be_armed_before_first_mutation(self):
        req=self.begin('tt');writes=self.writes;before=self.credentials
        with patch.object(probe,'arm',side_effect=OSError('systemd unavailable')):
            self.assertEqual(self.store.request(req)['code'],'probe_failed')
        self.assertEqual(self.writes,writes);self.assertEqual(self.credentials,before)
        self.assertEqual(probe.load(self.store,req['id'])['status'],'prepared')
        with patch.object(probe,'retire'):
            self.assertTrue(probe.end(self.store,req['id'])['closed'])

    def test_rpc_mutations_blocked_while_lease_active_and_replay_cannot_resurrect(self):
        with patch.object(probe,'arm'), patch.object(probe,'retire'):
            req=self.begin('tt');self.assertEqual(self.store.request(req)['code'],'ok')
            attempt=dict(version=1,action='submit',id='d'*32,kind='demo',count=1,interval=1)
            self.assertEqual(self.store.request(attempt)['code'],'probe_busy')
            probe.end(self.store,req['id'])
            self.assertEqual(self.store.request(req)['code'],'probe_changed')

    def test_cleanup_retries_unit_retirement_after_closed_record(self):
        with patch.object(probe,'arm'):
            req=self.begin('tt');self.assertEqual(self.store.request(req)['code'],'ok')
            with patch.object(probe,'retire',side_effect=OSError()):
                self.assertEqual(self.store.request(dict(version=1,action='probe_end',id=req['id']))['code'],'probe_failed')
            with patch.object(probe,'retire') as retired:
                self.assertTrue(probe.end(self.store,req['id'])['closed']);retired.assert_called_once()


class NativeVlessProbeTests(unittest.TestCase):
    def setUp(self):
        vless_fixture.VlessTests.setUp(self)
        patcher=patch.object(probe,'safe_file');patcher.start();self.patches.append(patcher)
    tearDown = vless_fixture.VlessTests.tearDown
    submit = vless_fixture.VlessTests.submit
    finish = vless_fixture.VlessTests.finish
    job = vless_fixture.VlessTests.job
    def test_native_vless_probe_accepts_list_fields_absent_from_readback(self):
        # 3x-ui 3.11 lists inbounds with fields /get/:id lacks; the saved
        # readback must still prove ownership, as for a VLESS apply.
        probe_api(self.api)
        p=vless_fixture.payload();p['resources']=p['resources'][:1]
        self.assertEqual(self.finish(self.submit(p))['status'],'succeeded')
        self.api.extra_list_field=True
        req=dict(version=1,action='probe_begin',id='e'*32,payload=json.dumps(dict(protocol='vless',resource=p['resources'][0]['id'],workspace=p['workspaceId'],spec=p['resources'][0])))
        with patch.object(probe,'arm'),patch.object(probe,'retire'):
            self.assertEqual(self.store.request(req)['code'],'ok')
            probe.end(self.store,req['id'])

    def test_native_vless_preserves_existing_and_concurrent_clients(self):
        probe_api(self.api)
        p=vless_fixture.payload();p['resources']=p['resources'][:1]
        self.assertEqual(self.finish(self.submit(p))['status'],'succeeded')
        req=dict(version=1,action='probe_begin',id='e'*32,payload=json.dumps(dict(protocol='vless',resource=p['resources'][0]['id'],workspace=p['workspaceId'],spec=p['resources'][0])))
        before=copy.deepcopy(self.api.rows)
        with patch.object(probe,'arm'),patch.object(probe,'retire'):
            response=self.store.request(req);self.assertEqual(response['code'],'ok',response)
            self.assertEqual(len(self.api.rows[0]['settings']['clients']),len(before[0]['settings']['clients'])+1)
            foreign=dict(id='99999999-9999-4999-8999-999999999999',email='foreign',enable=True)
            self.api.rows[0]['settings']['clients'].append(foreign)
            end=probe.end(self.store,req['id']);self.assertEqual(end,dict(closed=True,stable=False))
            self.assertEqual(self.api.rows[0]['settings']['clients'],before[0]['settings']['clients']+[foreign])


class TargetProbeTests(unittest.TestCase):
    """FR-SNI: a temporary REALITY inbound for one chosen target and SNI."""
    def setUp(self):
        vless_fixture.VlessTests.setUp(self)
        for target in (patch.object(probe, 'safe_file'), patch.object(probe, 'arm'), patch.object(probe, 'retire'),
                       patch.object(probe, 'reality_ready')):
            self.patches.append(target); target.start()
    tearDown = vless_fixture.VlessTests.tearDown
    submit = vless_fixture.VlessTests.submit
    finish = vless_fixture.VlessTests.finish
    job = vless_fixture.VlessTests.job

    def request(self, key='e' * 32, **changes):
        payload = dict(protocol='reality_target', panel='b' * 32, target='alpha.example:443', sni='alpha.example')
        payload.update(changes)
        return dict(version=1, action='probe_begin', id=key, payload=json.dumps(payload))

    def test_one_temporary_inbound_is_created_reused_and_removed(self):
        self.api.rows.append(dict(id=7, remark='Foreign', enable=True, port=443, protocol='vless', settings='{"clients": []}', streamSettings='{}'))
        foreign = copy.deepcopy(self.api.rows)
        result = self.store.request(self.request())
        self.assertEqual(result['code'], 'ok', result)
        access = result['connectionProbe']
        rows = [r for r in self.api.rows if r['remark'] == probe.TARGET_MARK + 'e' * 32]
        self.assertEqual(len(rows), 1)
        row = rows[0]
        self.assertTrue(probe.TARGET_PORTS[0] <= row['port'] < probe.TARGET_PORTS[1])
        self.assertNotEqual(row['port'], 443)
        reality = row['streamSettings']['realitySettings']
        self.assertEqual((reality['target'], reality['serverNames'], reality['minClientVer']), ('alpha.example:443', ['alpha.example'], '0.0.0'))
        client, = row['settings']['clients']
        self.assertEqual((client['email'], client['flow']), ('ar_probe_' + 'e' * 32, 'xtls-rprx-vision'))
        self.assertGreater(client['expiryTime'], 0)
        observation = access['observation']
        self.assertEqual(observation['spec']['externalPort'], row['port'])
        self.assertEqual(observation['clients'], [dict(id='e' * 32, uuid=client['id'], enabled=True)])
        self.assertEqual(observation['publicKey'], 'B' * 43)
        # A repeated begin returns the same access without a second inbound.
        self.assertEqual(self.store.request(self.request())['connectionProbe'], access)
        self.assertEqual(len([r for r in self.api.rows if r['remark'].startswith(probe.TARGET_MARK)]), 1)
        end = self.store.request(dict(version=1, action='probe_end', id='e' * 32))
        self.assertEqual(end['connectionProbe'], dict(closed=True, stable=True), end)
        self.assertEqual(self.api.rows, foreign)
        private = probe.load(self.store, 'e' * 32)
        self.assertEqual(private['status'], 'closed')
        self.assertNotIn('wanted', private); self.assertNotIn('observation', private)
        self.assertNotIn('ar_probe_' + 'e' * 32, [c['email'] for c in self.api.clients()])

    def test_invalid_requests_change_nothing(self):
        for changes in (dict(target='beta.example:443'), dict(target='alpha.example:0'), dict(target='alpha.example:0443'),
                        dict(sni='ALPHA.example', target='ALPHA.example:443'), dict(sni='*.alpha.example', target='*.alpha.example:443'),
                        dict(sni='alpha', target='alpha:443'), dict(panel='x'), dict(extra=1),
                        dict(port=0), dict(port=65536), dict(port='443'), dict(port=True), dict(port=443.0), dict(port=None)):
            with self.subTest(changes=changes):
                result = self.store.request(self.request(**changes))
                self.assertNotEqual(result['code'], 'ok', result)
        self.assertEqual(self.api.rows, [])

    def test_a_target_that_does_not_listen_fails_and_end_removes_it(self):
        probe.reality_ready.side_effect = probe.ProbeError('probe_failed')
        result = self.store.request(self.request())
        self.assertEqual(result['code'], 'probe_failed', result)
        self.assertEqual(len(self.api.rows), 1)
        end = probe.end(self.store, 'e' * 32)
        self.assertTrue(end['closed'])
        self.assertEqual(self.api.rows, [])

    def test_cleanup_finds_the_inbound_by_remark_after_a_lost_response(self):
        self.api.crash = True  # The add happens, its answer is lost.
        result = self.store.request(self.request())
        self.assertNotEqual(result['code'], 'ok', result)
        self.assertEqual(len(self.api.rows), 1)
        self.assertTrue(probe.end(self.store, 'e' * 32)['closed'])
        self.assertEqual(self.api.rows, [])

    def test_a_changed_temporary_inbound_is_reported_unstable(self):
        self.assertEqual(self.store.request(self.request())['code'], 'ok')
        self.api.rows[0]['port'] += 1
        self.assertEqual(probe.end(self.store, 'e' * 32), dict(closed=True, stable=False))
        self.assertEqual(self.api.rows, [])

    def test_the_form_port_is_used_when_free(self):
        with patch.object(probe, 'port_available', return_value=True) as available:
            result = self.store.request(self.request(port=8443))
        self.assertEqual(result['code'], 'ok', result)
        available.assert_called_once_with('0.0.0.0', 8443)
        row, = self.api.rows
        self.assertEqual(row['port'], 8443)
        self.assertEqual(result['connectionProbe']['observation']['spec']['port'], 8443)
        probe.reality_ready.assert_called_once_with(8443, 'alpha.example')
        self.assertTrue(probe.end(self.store, 'e' * 32)['closed'])
        self.assertEqual(self.api.rows, [])

    def test_a_form_port_in_use_falls_back_to_a_high_port(self):
        for key, taken_by_panel in (('e' * 32, True), ('f' * 32, False)):
            with self.subTest(panel=taken_by_panel):
                self.api.rows = [dict(id=7, remark='Foreign', enable=True, port=443, protocol='vless',
                                      settings='{"clients": []}', streamSettings='{}')] if taken_by_panel else []
                # Taken by a panel row, or by another listener on the socket.
                with patch.object(probe, 'port_available', return_value=taken_by_panel):
                    result = self.store.request(self.request(key, port=443))
                self.assertEqual(result['code'], 'ok', result)
                port = result['connectionProbe']['observation']['spec']['port']
                self.assertTrue(probe.TARGET_PORTS[0] <= port < probe.TARGET_PORTS[1])
                self.assertTrue(probe.end(self.store, key)['closed'])

    def managed(self):
        """One saved RAW inbound on 127.0.0.1; its port counts as taken."""
        p = vless_fixture.payload(); p['resources'] = p['resources'][:1]
        self.assertEqual(self.finish(self.submit(p))['status'], 'succeeded')
        return p, p['resources'][0]

    def lend(self, p, r, key='e' * 32, **changes):
        fields = dict(port=r['port'], resource=r['id'], workspace=p['workspaceId'],
                      stream=dict(transport='xhttp', path='/probe-path', host='', mode='auto'))
        fields.update(changes)
        with patch.object(probe, 'port_available', return_value=False):
            return self.store.request(self.request(key, **fields))

    def test_the_port_of_the_edited_inbound_is_lent_and_given_back(self):
        p, r = self.managed()
        before = copy.deepcopy(self.api.rows)
        result = self.lend(p, r)
        self.assertEqual(result['code'], 'ok', result)
        # No second inbound: the saved one carries the check.
        row, = self.api.rows
        self.assertEqual((row['id'], row['port'], row['listen']), (before[0]['id'], r['port'], '127.0.0.1'))
        stream = row['streamSettings']
        self.assertEqual((stream['network'], stream['xhttpSettings']['path']), ('xhttp', '/probe-path'))
        reality = stream['realitySettings']
        self.assertEqual((reality['target'], reality['serverNames']), ('alpha.example:443', ['alpha.example']))
        self.assertEqual(reality['privateKey'], before[0]['streamSettings']['realitySettings']['privateKey'])
        old = before[0]['settings']['clients']
        client, = [c for c in row['settings']['clients'] if c['email'] == 'ar_probe_' + 'e' * 32]
        self.assertCountEqual([c for c in row['settings']['clients'] if c is not client], old)
        self.assertEqual((client['email'], client.get('flow', '')), ('ar_probe_' + 'e' * 32, ''))
        observation = result['connectionProbe']['observation']
        self.assertEqual((observation['spec']['port'], observation['spec']['externalPort']), (r['port'], r['port']))
        self.assertEqual((observation['spec']['transport'], observation['spec']['path']), ('xhttp', '/probe-path'))
        self.assertEqual(observation['clients'], [dict(id='e' * 32, uuid=client['id'], enabled=True)])
        self.assertEqual(observation['publicKey'], 'B' * 43)
        probe.reality_ready.assert_called_once_with(r['port'], 'alpha.example', listen='127.0.0.1')
        # A lost device gives the inbound back soon, not after the usual TTL.
        self.assertLessEqual(probe.load(self.store, 'e' * 32)['expires'] - probe.time.time(), probe.SWAP_TTL)
        # A second check cannot lend it again meanwhile.
        self.assertEqual(self.lend(p, r, 'f' * 32)['code'], 'probe_busy')
        self.assertEqual(probe.end(self.store, 'e' * 32), dict(closed=True, stable=True))
        self.assertEqual([vless.normal(x) for x in self.api.rows], [vless.normal(x) for x in before])
        self.assertNotIn('ar_probe_' + 'e' * 32, [c['email'] for c in self.api.clients()])
        # The saved observation still proves ownership: the next apply plans.
        self.assertIn('fingerprint', vless.plan(self.store, dict(id=p['panelId'], payload=json.dumps(p))))

    def test_a_panel_listing_extra_fields_still_lends_and_restores(self):
        # 3x-ui 3.11 lists inbounds with fields /get/:id lacks.
        p, r = self.managed()
        before = copy.deepcopy(self.api.rows)
        self.api.extra_list_field = True
        self.assertEqual(self.lend(p, r)['code'], 'ok')
        self.assertEqual(probe.end(self.store, 'e' * 32), dict(closed=True, stable=True))
        self.assertEqual([vless.normal(x) for x in self.api.rows], [vless.normal(x) for x in before])

    def test_a_lent_inbound_is_given_back_after_a_failed_handshake(self):
        p, r = self.managed()
        before = copy.deepcopy(self.api.rows)
        probe.reality_ready.side_effect = probe.ProbeError('probe_failed')
        self.assertEqual(self.lend(p, r)['code'], 'probe_failed')
        self.assertTrue(probe.end(self.store, 'e' * 32)['closed'])
        self.assertEqual([vless.normal(x) for x in self.api.rows], [vless.normal(x) for x in before])

    def test_only_the_named_unchanged_inbound_is_lent(self):
        p, r = self.managed()
        # Another workspace or resource: the port is someone else's, a high one is used.
        for key, changes in (('e' * 32, dict(workspace='9' * 32)), ('f' * 32, dict(resource='9' * 32))):
            with self.subTest(changes=changes):
                result = self.lend(p, r, key, **changes)
                self.assertEqual(result['code'], 'ok', result)
                self.assertTrue(probe.TARGET_PORTS[0] <= result['connectionProbe']['observation']['spec']['port'] < probe.TARGET_PORTS[1])
                self.assertTrue(probe.end(self.store, key)['closed'])
        # A foreign edit since the last apply is not overwritten.
        self.api.rows[0]['remark'] += ''
        self.api.rows[0]['sniffing'] = {'enabled': False}
        before = copy.deepcopy(self.api.rows[0])
        self.assertEqual(self.lend(p, r, 'a' * 32)['code'], 'probe_changed')
        self.assertEqual(self.api.rows[0], before)

    def test_invalid_streams_and_resources_change_nothing(self):
        for changes in (dict(stream=dict(path='/x')), dict(stream=dict(transport='ws')), dict(stream=dict(transport='raw', extra=1)),
                        dict(stream=dict(transport='xhttp', path='/x', host='', mode='packet-up')), dict(stream='raw'),
                        dict(port=443, resource='a' * 32), dict(port=443, workspace='a' * 32),
                        dict(resource='a' * 32, workspace='a' * 32), dict(port=443, resource='x', workspace='a' * 32)):
            with self.subTest(changes=changes):
                self.assertEqual(self.store.request(self.request(**changes))['code'], 'probe_invalid')
        self.assertEqual(self.api.rows, [])

    def test_the_stream_of_the_form_shapes_the_temporary_inbound(self):
        with patch.object(probe, 'port_available', return_value=True):
            result = self.store.request(self.request(port=8443, stream=dict(transport='xhttp', path='/form', host='', mode='stream-one')))
        self.assertEqual(result['code'], 'ok', result)
        row, = self.api.rows
        self.assertEqual((row['streamSettings']['network'], row['streamSettings']['xhttpSettings']['mode']), ('xhttp', 'stream-one'))
        self.assertEqual(row['settings']['clients'][0].get('flow', ''), '')
        self.assertEqual(result['connectionProbe']['observation']['spec']['path'], '/form')
        self.assertTrue(probe.end(self.store, 'e' * 32)['closed'])

    def test_ports_in_use_are_skipped(self):
        rows = [dict(port=p) for p in range(*probe.TARGET_PORTS) if p % 2]
        port = probe.free_port(rows)
        self.assertEqual(port % 2, 0)


class TargetReadyTests(unittest.TestCase):
    def test_readiness_is_a_bounded_handshake_with_the_sni(self):
        with patch('upgrade_probe.tls_ready', return_value=1.5) as ready:
            probe.reality_ready(23456, 'alpha.example')
        host, port, sni, deadline = ready.call_args.args
        self.assertEqual((host, port, sni), ('127.0.0.1', 23456, 'alpha.example'))
        self.assertLessEqual(deadline - probe.time.monotonic(), probe.TARGET_READY)
        with patch('upgrade_probe.tls_ready', return_value=None):
            with self.assertRaises(probe.ProbeError) as error:
                probe.reality_ready(23456, 'alpha.example')
        self.assertEqual(error.exception.code, 'probe_failed')

class AwgSyncTests(unittest.TestCase):
    def test_a_lease_syncs_the_interface_without_awg_quick_fields(self):
        # It referred to a constant removed from managed_awg: every AWG lease failed.
        raw = '[Interface]\nPrivateKey = k\nAddress = 10.8.0.1/24\nListenPort = 51820\nPostUp = x\n[Peer]\nPublicKey = p\n'
        with patch.object(probe, 'command') as command:
            probe.sync_awg('a' * 32, raw)
        argv, = command.call_args.args
        self.assertEqual(argv[1:4], ['syncconf', awg.name_for('a' * 32), '/dev/stdin'])
        self.assertEqual(command.call_args.kwargs['input_data'],
                         b'[Interface]\nPrivateKey = k\nListenPort = 51820\n[Peer]\nPublicKey = p\n')
