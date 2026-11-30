import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter_test/flutter_test.dart';

ServerSoftwareInventory _software(
  List<(SocketProtocol, IpFamily, String, int)> sockets,
) => ServerSoftwareInventory(
  observedAt: DateTime.utc(2026),
  facts: const {},
  components: const [],
  sockets: [
    for (final protocol in SocketProtocol.values)
      for (final family in IpFamily.values)
        SocketInventory(
          protocol: protocol,
          family: family,
          result: InventoryValue.ok([
            for (final s in sockets)
              if (s.$1 == protocol && s.$2 == family)
                ServerSocketObservation(
                  protocol: protocol,
                  family: family,
                  address: s.$3,
                  port: s.$4,
                ),
          ]),
        ),
  ],
);

void main() {
  test('listen addresses overlap as the kernel binds them', () {
    for (final (held, wanted, overlap) in [
      ('*', '203.0.113.5', true),
      ('*', '2001:db8::5', true),
      ('0.0.0.0', '203.0.113.5', true),
      ('203.0.113.5', '0.0.0.0', true),
      ('203.0.113.5', '::', true),
      ('203.0.113.5', '203.0.113.5', true),
      ('203.0.113.5', '203.0.113.6', false),
      ('0.0.0.0', '2001:db8::5', false),
      // `[::]` in `ss` is an IPv6-only socket.
      ('::', '0.0.0.0', false),
      ('::', '203.0.113.5', false),
      ('::', '2001:db8::5', true),
      ('2001:db8::5', '2001:DB8:0::5', true),
      ('fe80::1%eth0', 'fe80::1', true),
      ('2001:db8::5', '2001:db8::6', false),
      ('127.0.0.1', '0.0.0.0', true),
    ]) {
      expect(
        listenAddressesOverlap(held, wanted),
        overlap,
        reason: '$held $wanted',
      );
    }
  });

  test('443 first, then 8443, then nothing', () {
    expect(freeListenPort('0.0.0.0', const []), 443);
    const wildcard443 = [(address: '0.0.0.0', port: 443)];
    expect(freeListenPort('203.0.113.5', wildcard443), 8443);
    expect(freeListenPort('2001:db8::5', wildcard443), 443);
    const specific443 = [(address: '203.0.113.5', port: 443)];
    expect(freeListenPort('203.0.113.6', specific443), 443);
    expect(freeListenPort('0.0.0.0', specific443), 8443);
    const both = [
      (address: '203.0.113.5', port: 443),
      (address: '*', port: 8443),
    ];
    expect(freeListenPort('203.0.113.5', both), isNull);
    expect(freeListenPort('203.0.113.6', both), 443);
    expect(listenPortBusy('203.0.113.6', 8443, both), isTrue);
    expect(listenPortBusy('203.0.113.6', 9443, both), isFalse);
  });

  test('held ports join TCP listeners and saved resources', () {
    final software = _software([
      (SocketProtocol.tcp, IpFamily.ipv4, '0.0.0.0', 22),
      (SocketProtocol.tcp, IpFamily.ipv6, '*', 443),
      (SocketProtocol.udp, IpFamily.ipv4, '0.0.0.0', 8443),
    ]);
    final held = heldTcpPorts(
      software: software,
      resources: [
        {
          'id': 'a',
          'enabled': true,
          'deleted': false,
          'listen': '::',
          'port': 2053,
        },
        {
          'id': 'b',
          'enabled': false,
          'deleted': false,
          'listen': '0.0.0.0',
          'port': 2083,
        },
        {
          'id': 'c',
          'enabled': true,
          'deleted': true,
          'listen': '0.0.0.0',
          'port': 2087,
        },
        {
          'id': 'd',
          'enabled': true,
          'deleted': false,
          'listen': '203.0.113.5',
          'port': 8443,
        },
        {
          'id': 'e',
          'enabled': true,
          'deleted': false,
          'adoption': <String, Object?>{},
        },
      ],
    );
    expect(held, [
      (address: '0.0.0.0', port: 22),
      (address: '*', port: 443),
      (address: '*', port: 2053),
      (address: '203.0.113.5', port: 8443),
    ]);
    expect(freeListenPort('203.0.113.5', held), isNull);
    expect(freeListenPort('203.0.113.6', held), 8443);
  });

  test('the edited resource does not hold its own port', () {
    final own = <String, Object?>{
      'id': 'd',
      'enabled': true,
      'deleted': false,
      'listen': '::',
      'port': 443,
    };
    final held = heldTcpPorts(
      software: _software([
        (SocketProtocol.tcp, IpFamily.ipv6, '*', 443),
        (SocketProtocol.tcp, IpFamily.ipv4, '0.0.0.0', 8443),
      ]),
      resources: [own],
      own: own,
    );
    expect(held, [(address: '0.0.0.0', port: 8443)]);
  });
}
