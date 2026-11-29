import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_profile_compiler/antirkn_profile_compiler.dart'
    show defaultClientFingerprint;
import 'package:antirkn_profile_compiler/src/adopted_proxy.dart';
import 'package:test/test.dart';

void main() {
  // The resource the proxy belongs to names it.
  final workspace = VpnWorkspace(
    id: 'a1111111111111111111111111111111',
    users: [
      VpnUser(
        id: 'b2222222222222222222222222222222',
        login: 'alice',
        name: 'Alice',
      ),
    ],
    ttEndpoints: [
      TrustTunnelEndpoint(
        serverId: 'server',
        spec: {
          'id': 'd4444444444444444444444444444444',
          'name': 'TT',
          'enabled': true,
          'deleted': false,
          'listen': '0.0.0.0',
          'port': 443,
          'endpoint': '203.0.113.1',
          'externalPort': 443,
          'domain': 'vpn.example.com',
          'certificateId': '07777777777777777777777777777777',
          'quic': false,
          'ipv6': false,
          'allowPrivate': false,
          'outbound': 'direct',
          'socksAddress': '127.0.0.1:1080',
          'rotation': 0,
        },
      ),
    ],
  );
  String? fingerprint(
    Map<String, Object?> proxy,
    Map<String, Object?> client,
  ) =>
      adoptedProxy(
            workspace,
            'b2222222222222222222222222222222',
            {
              'id': 'd4444444444444444444444444444444',
              'endpoint': '203.0.113.1',
              'externalPort': 443,
            },
            {'proxy': proxy},
            client,
            const {},
          ).fields['client-fingerprint']
          as String?;

  test('adopted TLS proxies speak with a browser ClientHello', () {
    const tt = {'username': 'alice', 'password': 'p'};
    const vless = {'uuid': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'};
    expect(
      fingerprint({
        'type': 'trusttunnel',
        'sni': 'vpn.example.com',
        'udp': true,
      }, tt),
      defaultClientFingerprint,
    );
    expect(
      fingerprint({
        'type': 'vless',
        'tls': true,
        'servername': 'vpn.example.com',
      }, vless),
      defaultClientFingerprint,
    );
    // The server's own choice (REALITY settings) is kept; no TLS, none.
    expect(
      fingerprint({
        'type': 'vless',
        'tls': true,
        'client-fingerprint': 'firefox',
        'servername': 'vpn.example.com',
      }, vless),
      'firefox',
    );
    expect(
      fingerprint({'type': 'vless', 'tls': false, 'servername': ''}, vless),
      isNull,
    );
  });
}
