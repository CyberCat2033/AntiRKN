import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:test/test.dart';

const workspaceId = 'a1111111111111111111111111111111';
const panelId = 'd4444444444444444444444444444444';
const serverId = 'server';

/// Not in id order, with a disabled and a deleted client: only the deleted
/// one is left out, and the others are listed by id.
List<VpnUser> get users => [
  VpnUser(id: 'c' * 32, login: 'carol', name: 'Carol'),
  VpnUser(id: 'a' * 32, login: 'alice', name: 'Alice', enabled: false),
  VpnUser(
    id: 'e' * 32,
    login: 'erin',
    name: 'Erin',
    enabled: false,
    deletion: {'version': 1, 'id': 'f' * 32, 'targets': <String, Object?>{}},
  ),
  VpnUser(id: 'b' * 32, login: 'bob', name: 'Bob'),
];

VpnWorkspace get workspace => VpnWorkspace(
  id: workspaceId,
  users: users,
  inbounds: [
    VlessInbound(
      serverId: serverId,
      spec: {
        ...VlessInbound.defaults(),
        'id': '1' * 32,
        'name': 'VLESS',
        'transport': 'raw',
        'endpoint': '203.0.113.1',
        'sni': 'example.com',
        'target': 'example.com:443',
      },
    ),
  ],
  awgInterfaces: [
    AwgInterface(
      serverId: serverId,
      spec: {
        'id': '2' * 32,
        'name': 'AWG',
        'enabled': true,
        'deleted': false,
        'endpoint': '203.0.113.1',
        'port': 51820,
        'externalPort': 51820,
        'pool': '10.10.0.0/20',
        'pool6': '',
        'mtu': 1280,
        'keepalive': 25,
        'options': {
          for (final entry in awgOptionRules.entries)
            entry.key as String: entry.value['default'],
        },
      },
    ),
  ],
  ttEndpoints: [
    TrustTunnelEndpoint(
      serverId: serverId,
      spec: {
        'id': '3' * 32,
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

/// Captured from the build before the three branches shared their code.
const expectedVless =
    r'''{"panelId":"d4444444444444444444444444444444","resources":[{"certificate":"","certificateKey":"","deleted":false,"enabled":true,"endpoint":"203.0.113.1","externalPort":443,"host":"","id":"11111111111111111111111111111111","listen":"0.0.0.0","mode":"auto","name":"VLESS","path":"/","port":443,"region":"","security":"reality","sni":"example.com","target":"example.com:443","transport":"raw"}],"users":[{"enabled":false,"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},{"enabled":true,"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},{"enabled":true,"id":"cccccccccccccccccccccccccccccccc"}],"version":1,"workspaceId":"a1111111111111111111111111111111"}''';
const expectedAwg =
    r'''{"panelId":"a1111111111111111111111111111111","protocol":"awg","resources":[{"deleted":false,"enabled":true,"endpoint":"203.0.113.1","externalPort":51820,"id":"22222222222222222222222222222222","keepalive":25,"mtu":1280,"name":"AWG","options":{"disable-cookies":true,"i1":"<r 2><b 0x858000010001000000000669636c6f756403636f6d0000010001c00c000100010000105a00044d583737>","jc":4,"jmax":50,"jmin":10,"keepalive-timeout":"5-15","max-handshake-attempts":"15-20","random-trailers":true,"reject-after-time":"150-180","rekey-after-time":"100-120","rekey-timeout":"3-7","s1":12,"s2":12,"s3":12,"s4":12},"pool":"10.10.0.0/20","pool6":"","port":51820}],"users":[{"enabled":false,"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},{"enabled":true,"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},{"enabled":true,"id":"cccccccccccccccccccccccccccccccc"}],"version":1,"workspaceId":"a1111111111111111111111111111111"}''';
const expectedTt =
    r'''{"panelId":"a1111111111111111111111111111111","protocol":"tt","resources":[{"allowPrivate":false,"certificateId":"07777777777777777777777777777777","deleted":false,"domain":"vpn.example.com","enabled":true,"endpoint":"203.0.113.1","externalPort":443,"id":"33333333333333333333333333333333","ipv6":false,"listen":"0.0.0.0","name":"TT","outbound":"direct","port":443,"quic":false,"rotation":0,"socksAddress":"127.0.0.1:1080"}],"users":[{"enabled":false,"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","login":"alice"},{"enabled":true,"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","login":"bob"},{"enabled":true,"id":"cccccccccccccccccccccccccccccccc","login":"carol"}],"version":1,"workspaceId":"a1111111111111111111111111111111"}''';

void main() {
  test('desired payloads of a mixed workspace are canonical and stable', () {
    final w = workspace;
    expect(canonicalJson(w.desired(serverId, panelId)), expectedVless);
    expect(canonicalJson(w.desired(awgTarget(serverId), panelId)), expectedAwg);
    expect(canonicalJson(w.desired(ttTarget(serverId), panelId)), expectedTt);
  });
}
