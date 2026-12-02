"""Regression: with the client egress on, only relay service clients leave
this server directly. Every other inbound, client and future inbound takes
the egress, whatever the panel's routing rules and the order of changes.

The routing model below is independent of the runner's own analysis and
conservative: a rule condition it does not model may match any connection.
"""
import copy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import client_egress
import egress_config as c
import relay_inbound as relay

PANEL = 'a' * 32
EXIT = 'vless://11111111-2222-4333-8444-555555555555@exit.example:443?type=tcp&security=reality&pbk=' + 'a' * 43 + '&sid=abcd&flow=xtls-rprx-vision#Exit'
EXIT2 = EXIT.replace('exit.example', 'exit2.example')
RELAY_TAG, RELAY_KEY = 'inbound-2053', relay.key_for(PANEL, 7)
SERVICE = relay.email_for(RELAY_KEY)
DIRECT = {'freedom', 'dns', 'loopback'}
# What Xray carries: TCP and UDP. A rule may further narrow by these only.
NETWORKS = {'tcp', 'udp'}
MODELLED = {'type', 'inboundTag', 'user', 'network', 'outboundTag', 'balancerTag', 'ruleTag'}

# A 3x-ui template after typical owner edits: direct by domain, by inbound
# (a "direct node" the app did not mark), through other freedom/dns
# outbounds, a balancer, an unknown tag and blocks before and after them.
OWNER = dict(
    api=dict(tag='api', services=['HandlerService', 'LoggerService', 'StatsService']),
    inbounds=[dict(tag='api', listen='127.0.0.1', port=62789, protocol='dokodemo-door')],
    outbounds=[dict(tag='direct', protocol='freedom', settings=dict(domainStrategy='AsIs')),
               dict(tag='blocked', protocol='blackhole', settings={}),
               dict(tag='IPv4', protocol='freedom', settings=dict(domainStrategy='UseIPv4')),
               dict(tag='warp', protocol='wireguard', settings={}),
               dict(tag='dns-out', protocol='dns', settings={})],
    routing=dict(domainStrategy='AsIs', balancers=[dict(tag='auto', selector=['warp'], fallbackTag='direct'),
                                                   dict(tag='blk', selector=['blocked'])], rules=[
        dict(type='field', inboundTag=['api'], outboundTag='api'),
        dict(type='field', ip=['geoip:private'], outboundTag='blocked'),
        dict(type='field', domain=['geosite:category-ru'], outboundTag='direct'),
        dict(type='field', inboundTag=['inbound-8443'], outboundTag='direct'),
        dict(type='field', domain=['geosite:google'], outboundTag='IPv4'),
        dict(type='field', port='53', outboundTag='dns-out'),
        dict(type='field', protocol=['bittorrent'], outboundTag='blocked'),
        dict(type='field', domain=['geosite:openai'], outboundTag='warp'),
        dict(type='field', domain=['example.com'], balancerTag='auto'),
        dict(type='field', domain=['example.net'], outboundTag='missing'),
        # Xray takes the outboundTag when both are set.
        dict(type='field', domain=['example.org'], outboundTag='direct', balancerTag='blk'),
        dict(type='field', network='udp', outboundTag='direct'),
        dict(type='field', domain=['geosite:category-ads'], outboundTag='blocked'),
    ]))
BLOCKS = [r for r in OWNER['routing']['rules'] if r.get('outboundTag') == 'blocked']
CLIENT_INBOUNDS = ['inbound-443', 'inbound-8443', 'inbound-9999', c.SOCKS, c.TUN4, c.TUN6]
USERS = [None, 'catalog-user', SERVICE, relay.email_for(relay.key_for(PANEL, 8))]


def reachable(template, inbound, user):
    """Protocols of every outbound Xray may choose for a connection from
    ``inbound`` by ``user``."""
    protocols = {o['tag']: o['protocol'] for o in template['outbounds']}
    if template.get('api'): protocols.setdefault(template['api']['tag'], 'api')
    default = template['outbounds'][0]['protocol']  # Xray's fallback for an unknown tag.
    balancers = {b['tag']: b for b in template['routing'].get('balancers', [])}
    found = set()
    for rule in template['routing']['rules']:
        if 'inboundTag' in rule and inbound not in rule['inboundTag']: continue
        if 'user' in rule and user not in rule['user']: continue
        networks = set(rule['network'].split(',')) if 'network' in rule else NETWORKS
        if not networks & NETWORKS: continue
        if rule.get('outboundTag'):
            found.add(protocols.get(rule['outboundTag'], default))
        else:
            balancer = balancers[rule['balancerTag']]
            found |= {p for t, p in protocols.items() if any(t.startswith(s) for s in balancer['selector'])}
            if balancer.get('fallbackTag'): found.add(protocols.get(balancer['fallbackTag'], default))
        if set(rule) <= MODELLED and networks >= NETWORKS: return found
    return found | {default}


def ordered(*steps):
    """The panel template after enabling egress and relay in the given order."""
    template, owned = copy.deepcopy(OWNER), None
    for step in steps:
        if step == 'relay': template = relay.configure(template, RELAY_KEY, add=RELAY_TAG)
        elif step == 'relay-off': template = relay.configure(template, RELAY_KEY, remove=RELAY_TAG, last=True)
        else:
            link = dict(egress=EXIT, egress2=EXIT2, off=None)[step]
            template, owned = c.configure(template, link and c.parse_link(link), 1080, 1081, owned)
    return template, owned


class NoDirectExitTests(unittest.TestCase):
    SEQUENCES = [('egress',), ('egress', 'relay'), ('relay', 'egress'), ('relay', 'egress', 'egress2'),
                 ('egress', 'relay', 'egress2'), ('relay', 'egress', 'relay-off'), ('egress', 'relay', 'relay-off', 'relay')]

    def assert_no_direct(self, template, relayed):
        for inbound in CLIENT_INBOUNDS + [RELAY_TAG]:
            for user in USERS:
                found = reachable(template, inbound, user)
                with self.subTest(inbound=inbound, user=user):
                    if relayed and (inbound, user) == (RELAY_TAG, SERVICE):
                        self.assertIn('freedom', found)
                        self.assertNotIn('vless', found)
                    else:
                        self.assertFalse(found & DIRECT, found)
                        self.assertIn('vless', found)
        self.assertEqual(reachable(template, 'api', None), {'api'})  # The panel's statistics keep working.
        self.assertEqual(c.direct_rules(template), [])

    def assert_blocks_first(self, template):
        rules = template['routing']['rules']
        egress = next(i for i, r in enumerate(rules) if r.get('outboundTag') == c.TAG)
        ahead = [{k: v for k, v in r.items() if k != 'ruleTag'} for r in rules[:egress]]
        for block in BLOCKS: self.assertIn(block, ahead)

    def test_every_order_of_changes_leaves_only_the_relay_client_direct(self):
        for steps in self.SEQUENCES:
            with self.subTest(steps=steps):
                template, _ = ordered(*steps)
                self.assert_no_direct(template, relayed=steps.count('relay') > steps.count('relay-off'))
                self.assert_blocks_first(template)

    def test_disabling_egress_restores_the_panel_rules_as_they_were(self):
        template, _ = ordered('egress', 'egress2', 'off')
        self.assertEqual(template, OWNER)
        template, _ = ordered('relay', 'egress', 'off', 'relay-off')
        self.assertEqual(template, OWNER)
        # The relay route returns last: the panel's rules act on it again.
        relayed, _ = ordered('relay')
        for steps in (('relay', 'egress', 'off'), ('egress', 'relay', 'off'), ('relay', 'egress', 'egress2', 'off')):
            with self.subTest(steps=steps): self.assertEqual(ordered(*steps)[0], relayed)

    def test_applying_again_changes_nothing(self):
        for steps in self.SEQUENCES:
            template, owned = ordered(*steps)
            again, _ = c.configure(template, c.parse_link(EXIT2 if 'egress2' in steps else EXIT), 1080, 1081, owned,
                                   {RELAY_TAG: SERVICE})
            # What check compares: the routing rules (the panel may reorder outbounds).
            with self.subTest(steps=steps): self.assertEqual(again['routing'], template['routing'])

    def test_a_deleted_relay_inbound_does_not_open_its_tag_to_a_new_inbound(self):
        # Removed in the panel past the app: our rule stays, and a new
        # catalog inbound on the same port receives the same tag.
        template, _ = ordered('egress', 'relay')
        for user in ('catalog-user', None):
            self.assertFalse(reachable(template, RELAY_TAG, user) & DIRECT)

    def test_a_relay_rule_of_runner_v105_is_stale_and_replaced_on_apply(self):
        template, _ = ordered('egress', 'relay')
        rules = template['routing']['rules']
        rules[rules.index(relay.rule(RELAY_TAG, RELAY_KEY))] = c.relay_rule(RELAY_TAG)
        self.assertTrue(reachable(template, RELAY_TAG, 'catalog-user') & DIRECT)  # Why v106 changes it.
        again = relay.configure(template, RELAY_KEY, [RELAY_TAG], RELAY_TAG)
        self.assert_no_direct(again, relayed=True)
        # Applying the exit gives a recorded relay's old route the user.
        legacy = relay.configure(OWNER, RELAY_KEY, add=RELAY_TAG)
        legacy['routing']['rules'][-1] = c.relay_rule(RELAY_TAG)
        egressed, _ = c.configure(legacy, c.parse_link(EXIT), 1080, 1081, relays={RELAY_TAG: SERVICE})
        self.assertEqual(egressed, ordered('relay', 'egress')[0])
        self.assert_no_direct(egressed, relayed=True)
        # An old route of an inbound not recorded as relay stays behind the exit.
        foreign, _ = c.configure(legacy, c.parse_link(EXIT), 1080, 1081)
        for user in USERS: self.assertFalse(reachable(foreign, RELAY_TAG, user) & DIRECT)

    def test_check_reports_a_direct_rule_added_in_the_panel_later(self):
        template, owned = ordered('egress', 'relay')
        info = dict(enabled=True, panelId=PANEL, phase='applied', owned=owned, socksPort=1080, transparentPort=1081, uri=EXIT)
        current = {}
        with patch.object(client_egress, 'load', lambda: copy.deepcopy(info)), \
                patch.object(client_egress, 'save', lambda value: None), \
                patch.object(client_egress, 'panel_for', lambda *a: object()), \
                patch.object(client_egress, 'read_template', lambda api: (copy.deepcopy(current['t']), '')), \
                patch.object(client_egress, 'verify_clients', lambda *a: None), \
                patch.object(client_egress, 'relay_routes', lambda api, panel_id: {RELAY_TAG: SERVICE}), \
                patch.object(client_egress.probe, 'check', lambda port: dict(tcp=True, udp=True)):
            current['t'] = template
            self.assertTrue(client_egress.check(None, PANEL)['enabled'])
            stale = copy.deepcopy(template)  # The owner edited a blocking rule we copied.
            stale['routing']['rules'][-1]['domain'] = ['geosite:category-ads-all']
            for rule in (dict(type='field', domain=['geosite:category-ru'], outboundTag='direct'),
                         dict(type='field', inboundTag=['inbound-443'], outboundTag=relay.TAG),
                         dict(type='field', network='tcp', outboundTag='missing'),
                         dict(type='field', domain=['example.com'], balancerTag='auto'),
                         dict(type='field', domain=['example.org'], outboundTag='direct', balancerTag='blk'),
                         dict(type='field', domain=['geosite:openai'], outboundTag='warp'),
                         # A relay route of runner v105: applying again gives it the user.
                         c.relay_rule(RELAY_TAG), None):
                edited = copy.deepcopy(template if rule else stale)
                if rule: edited['routing']['rules'].insert(1, rule)
                current['t'] = edited
                with self.subTest(rule=rule), self.assertRaises(c.EgressError) as error:
                    client_egress.check(None, PANEL)
                self.assertEqual(error.exception.code, 'egress_conflict')
            # A blocking rule ahead is fine, and so is any rule behind the exit.
            for index, rule in ((1, dict(type='field', domain=['x.example'], outboundTag='blocked')),
                                (-1, dict(type='field', domain=['y.example'], outboundTag='direct'))):
                edited = copy.deepcopy(template)
                edited['routing']['rules'].insert(index, rule)
                current['t'] = edited
                self.assertTrue(client_egress.check(None, PANEL)['enabled'])

    def test_reapplying_the_exit_moves_it_ahead_of_a_later_direct_rule(self):
        template, owned = ordered('egress', 'relay')
        template['routing']['rules'].insert(0, dict(type='field', domain=['geosite:category-ru'], outboundTag='direct'))
        self.assertTrue(c.direct_rules(template))
        again, _ = c.configure(template, c.parse_link(EXIT), 1080, 1081, owned)
        self.assert_no_direct(again, relayed=True)

    def test_copies_retagged_by_the_panel_still_leave_with_the_exit(self):
        template = copy.deepcopy(OWNER)
        template['routing']['rules'].append(dict(type='field', inboundTag=['inbound-443'], protocol=['bittorrent'],
                                                 outboundTag='blocked'))
        egressed, owned = c.configure(template, c.parse_link(EXIT), 1080, 1081)
        for item in egressed['routing']['rules']:  # The inbound's port changed in the panel.
            if 'inbound-443' in item.get('inboundTag', []): item['inboundTag'] = ['inbound-444']
        disabled, _ = c.configure(egressed, None, 1080, 1081, owned)
        self.assertEqual(disabled['routing']['rules'][:-1], OWNER['routing']['rules'])
        self.assertEqual(disabled['routing']['rules'][-1]['inboundTag'], ['inbound-444'])

    def test_a_foreign_rule_carrying_our_block_tag_is_a_conflict(self):
        template = copy.deepcopy(OWNER)
        template['routing']['rules'].append(dict(type='field', domain=['x.example'], outboundTag='blocked', ruleTag=c.COPY + '1'))
        with self.assertRaises(c.EgressError): c.configure(template, c.parse_link(EXIT), 1080, 1081)


if __name__ == '__main__': unittest.main()
