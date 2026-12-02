import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter_test/flutter_test.dart';

const good = CoreTrafficCheck(
  status: CoreTrafficStatus.success,
  code: 'connected',
  tcp: true,
  udp: true,
  udpTested: true,
);
const bad = CoreTrafficCheck(
  status: CoreTrafficStatus.failed,
  code: 'udp_failed',
  tcp: true,
  udpTested: true,
);

extension on CoreTrafficCheck {
  CoreTrafficCheck copyFailure(String failure) => CoreTrafficCheck(
    status: status,
    code: code,
    tcp: tcp,
    udp: udp,
    udpTested: udpTested,
    failure: failure,
  );
}

class Network implements IpProbeTransport {
  int goodControls = 10, probes = 0;
  String identity = 'wifi-1';
  bool vpn = false;
  String direct = '';
  @override
  Future<ProbeNetwork> network() async => ProbeNetwork(
    identity,
    'wifi',
    vpn: vpn,
    directInterface: direct,
    directSource: direct.isEmpty ? '' : '192.168.0.146',
  );
  @override
  Future<void> cancel() async {}
  @override
  Future<IpProbeResult> probe(
    IpProbeTarget target,
    ProbeNetwork network,
    Duration timeout,
    CancellationToken cancellation,
  ) async {
    cancellation.check();
    return IpProbeResult(
      probes++ % 10 < goodControls
          ? IpProbeStatus.reachable
          : IpProbeStatus.timeout,
      1,
    );
  }
}

class Core implements CoreProbeTransport {
  Core(this.answers);
  final List<CoreTrafficCheck> answers;
  final calls = <bool>[];
  final downloads = <bool>[];
  final interfaces = <String>[];
  void Function()? after;
  @override
  Future<CoreTrafficCheck> probe(
    Map<String, Object?>? proxy,
    CancellationToken cancellation, {
    required bool udp,
    String directInterface = '',
    bool download = false,
  }) async {
    calls.add(proxy == null);
    downloads.add(download);
    interfaces.add(directInterface);
    after?.call();
    return answers.removeAt(0);
  }
}

void main() {
  group('failed step', () {
    ConnectionCheck check(
      ConnectionCheckStatus status,
      String code, [
      CoreTrafficCheck? traffic,
    ]) => ConnectionCheck(
      status: status,
      code: code,
      at: DateTime.utc(2026),
      traffic: traffic,
    );
    CoreTrafficCheck failed({
      String code = 'connection_failed',
      String failure = '',
      String endpoint = '',
      bool tcp = false,
    }) => CoreTrafficCheck(
      status: CoreTrafficStatus.failed,
      code: code,
      failure: failure,
      endpoint: endpoint,
      tcp: tcp,
    );
    const f = ConnectionCheckStatus.failed;
    for (final (name, value, step) in [
      (
        'working',
        check(ConnectionCheckStatus.working, 'connected', good),
        null,
      ),
      ('cancelled', check(ConnectionCheckStatus.cancelled, 'cancelled'), null),
      (
        'no access',
        check(ConnectionCheckStatus.notTested, 'diagnostic_access'),
        null,
      ),
      (
        'controls',
        check(ConnectionCheckStatus.networkProblem, 'control_failed'),
        ConnectionCheckStep.controls,
      ),
      (
        'direct target down',
        check(
          ConnectionCheckStatus.networkProblem,
          'target_unavailable',
          failed(failure: 'tls'),
        ),
        ConnectionCheckStep.controls,
      ),
      (
        'blocked address',
        check(
          f,
          'endpoint_unreachable',
          failed(failure: 'timeout', endpoint: 'timeout'),
        ),
        ConnectionCheckStep.endpoint,
      ),
      (
        'closed port',
        check(
          f,
          'connection_failed',
          failed(failure: 'eof', endpoint: 'refused'),
        ),
        ConnectionCheckStep.endpoint,
      ),
      (
        'reality',
        check(
          f,
          'connection_failed',
          failed(failure: 'reality_auth', endpoint: 'reachable'),
        ),
        ConnectionCheckStep.handshake,
      ),
      (
        'transfer',
        check(
          f,
          'transfer_cut',
          failed(code: 'transfer_cut', failure: 'transfer', tcp: true),
        ),
        ConnectionCheckStep.transfer,
      ),
      (
        'udp',
        check(f, 'udp_failed', bad.copyFailure('udp')),
        ConnectionCheckStep.udp,
      ),
    ]) {
      test(name, () => expect(value.failedStep, step));
    }
  });

  late Network network;
  late Core core;
  late CancellationToken token;
  late ConnectionProbeEngine engine;
  var now = DateTime.utc(2026, 12, 2, 12);
  void setup(List<CoreTrafficCheck> results) {
    now = DateTime.utc(2026, 12, 2, 12);
    core = Core(results);
    network = Network();
    token = CancellationToken();
    engine = ConnectionProbeEngine(
      core: core,
      network: network,
      controls: [
        for (var i = 1; i <= 10; i++)
          IpControl('c$i', 'p$i', IpProbeTarget('192.0.2.$i', 443)),
      ],
      clock: () => now,
    );
  }

  Future<ConnectionCheck> check() => engine.check({'type': 'wireguard'}, token);
  test(
    '9 of 10 healthy controls allow success and no direct fallback',
    () async {
      setup([good]);
      network.goodControls = 9;
      expect((await check()).status, ConnectionCheckStatus.working);
      expect(core.calls, [false]);
    },
  );
  test('degraded network does not touch the connection', () async {
    setup([]);
    network.goodControls = 8;
    expect((await check()).code, 'control_failed');
    expect(core.calls, isEmpty);
  });
  test(
    'UDP regression needs healthy destinations and a repeated failure',
    () async {
      setup([bad, good, bad]);
      expect((await check()).status, ConnectionCheckStatus.failed);
      expect(core.calls, [false, true, false]);
      // Controls that just passed are not probed again in the same check.
      expect(network.probes, 10);
    },
  );
  test(
    'controls older than a minute are probed again after a failure',
    () async {
      setup([bad, good, bad]);
      core.after = () => now = now.add(ConnectionProbeEngine.healthyFor);
      expect((await check()).status, ConnectionCheckStatus.failed);
      expect(network.probes, 20);
    },
  );
  test('the repeated proxy probe keeps the transfer check', () async {
    setup([bad, good, bad]);
    final result = await engine.check({'type': 'vless'}, token, download: true);
    expect(result.status, ConnectionCheckStatus.failed);
    expect(core.calls, [false, true, false]);
    expect(core.downloads, [true, false, true]);
  });
  test('passed controls vouch for their network for a minute', () async {
    setup([good, good, good, good]);
    await check();
    expect(network.probes, 10);
    now = now.add(const Duration(seconds: 59));
    expect((await check()).status, ConnectionCheckStatus.working);
    expect(network.probes, 10);
    now = now.add(const Duration(seconds: 2));
    await check();
    expect(network.probes, 20);
    network.identity = 'mobile-2';
    await check();
    expect(network.probes, 30);
  });
  test('failed controls are never remembered', () async {
    setup([good]);
    network.goodControls = 8;
    expect((await check()).code, 'control_failed');
    network.goodControls = 10;
    expect((await check()).status, ConnectionCheckStatus.working);
    expect(network.probes, 20);
  });
  test(
    'an unreachable direct destination forgets the passed controls',
    () async {
      setup([bad, bad, good]);
      expect((await check()).code, 'target_unavailable');
      expect(network.probes, 10);
      expect((await check()).status, ConnectionCheckStatus.working);
      expect(network.probes, 20);
    },
  );
  test('direct control success never counts as proxy success', () async {
    setup([bad, good, bad]);
    expect((await check()).traffic?.udp, false);
  });
  test('failed direct destination control cannot blame server', () async {
    setup([bad, bad]);
    expect((await check()).status, ConnectionCheckStatus.networkProblem);
    expect(core.calls, [false, true]);
  });
  test('retry can recover a transient connection failure', () async {
    setup([bad, good, good]);
    expect((await check()).status, ConnectionCheckStatus.working);
  });
  test('changing networks invalidates a success', () async {
    setup([good]);
    core.after = () => network.identity = 'mobile-2';
    expect((await check()).code, 'network_changed');
  });
  test('active system VPN cannot produce a green check', () async {
    setup([]);
    network.vpn = true;
    expect((await check()).code, 'vpn_active');
    expect(core.calls, isEmpty);
  });
  test(
    'cancellation after native reply cannot produce a green check',
    () async {
      setup([good]);
      core.after = token.cancel;
      expect((await check()).status, ConnectionCheckStatus.cancelled);
    },
  );
  test('unsupported route has no retry or direct substitute', () async {
    setup([
      const CoreTrafficCheck(
        status: CoreTrafficStatus.notTested,
        code: 'unsupported_route',
      ),
    ]);
    expect((await check()).status, ConnectionCheckStatus.notTested);
    expect(core.calls, [false]);
  });
  test('a VPN with a proven direct route checks this network', () async {
    setup([good]);
    network
      ..vpn = true
      ..direct = 'wlp2s0';
    expect((await check()).status, ConnectionCheckStatus.working);
    expect(core.interfaces, ['wlp2s0']);
  });
  test('without a VPN the core is never bound to an interface', () async {
    setup([good]);
    network.direct = 'wlp2s0';
    await check();
    expect(core.interfaces, ['']);
  });
  CoreTrafficCheck failedAt(String endpoint) => CoreTrafficCheck(
    status: CoreTrafficStatus.failed,
    code: 'connection_failed',
    endpoint: endpoint,
  );
  test('silent server address on a healthy network is named', () async {
    setup([failedAt('timeout'), good, failedAt('timeout')]);
    final result = await check();
    expect(result.status, ConnectionCheckStatus.failed);
    expect(result.code, 'endpoint_unreachable');
  });
  test('an answering server address keeps the settings failure', () async {
    setup([failedAt('refused'), good, failedAt('refused')]);
    final result = await check();
    expect(result.status, ConnectionCheckStatus.failed);
    expect(result.code, 'connection_failed');
  });
}
