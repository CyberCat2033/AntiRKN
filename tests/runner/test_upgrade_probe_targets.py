"""Which address and client the server's own upgrade probe uses (upgrade_probe)."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
import upgrade_probe


def inbound(listen, clients, port=443, security='reality'):
    return dict(protocol='vless', listen=listen, port=port, tag='inbound-%s' % port,
                settings=dict(clients=clients),
                streamSettings=dict(network='xhttp', security=security, xhttpSettings=dict(path='/p', mode='auto'),
                                    realitySettings=dict(serverNames=['sni.example'], shortIds=['ab'],
                                                         settings=dict(publicKey='P' * 43, fingerprint='chrome'))))


REAL = dict(id='11111111-2222-4333-8444-555555555555', email='alice', enable=True)
PROBE = dict(id='66666666-2222-4333-8444-555555555555', email='ar_probe_' + 'a' * 32, enable=True)


class TargetTests(unittest.TestCase):
    def targets(self, *inbounds):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'config.json'
            path.write_text(json.dumps(dict(inbounds=list(inbounds))))
            return upgrade_probe.vless_targets(path)

    def test_an_inbound_bound_to_one_address_is_probed_there(self):
        # RU 2026-11-28: listen=<public IP>, the probe went to 127.0.0.1 and
        # failed already before the upgrade, so nothing was compared.
        found = self.targets(inbound('203.0.113.5', [REAL]))
        self.assertEqual(list(found), ['vless:203.0.113.5:443'])
        self.assertEqual(found['vless:203.0.113.5:443']['address'], '203.0.113.5')

    def test_a_wildcard_listen_is_probed_on_loopback(self):
        for listen in ('', '0.0.0.0', '::', None):
            found = self.targets(inbound(listen, [REAL]))
            self.assertEqual(found['vless:443']['address'], '127.0.0.1')

    def test_a_socket_path_is_not_probed(self):
        self.assertEqual(self.targets(inbound('/run/xray.sock', [REAL]), inbound('@abstract', [REAL], 444)), {})

    def test_a_leased_diagnostic_client_is_used_instead_of_a_real_user(self):
        self.assertEqual(self.targets(inbound('', [REAL, PROBE]))['vless:443']['user'], PROBE)
        self.assertEqual(self.targets(inbound('', [REAL]))['vless:443']['user'], REAL)

    def test_the_client_connects_to_the_inbound_address(self):
        target = dict(address='203.0.113.5', port=443, user=dict(id='u'), stream={})
        seen = {}

        def popen(argv, **kwargs):
            seen.update(json.loads(Path(argv[-1]).read_text()))
            raise OSError('stop')

        with patch.object(upgrade_probe, 'vless_targets', return_value={'vless:203.0.113.5:443': target}), \
                patch.object(upgrade_probe, '_wait_port') as waited, \
                patch.object(upgrade_probe.subprocess, 'Popen', side_effect=popen):
            with self.assertRaises(OSError):
                upgrade_probe.probe_vless(binary=Path('/bin/true'))
        self.assertEqual(waited.call_args.args[2], '203.0.113.5')
        self.assertEqual(seen['outbounds'][0]['settings']['vnext'][0]['address'], '203.0.113.5')


if __name__ == '__main__':
    unittest.main()
