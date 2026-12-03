import 'dart:async';
import 'dart:convert';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/vpn/connection_checks.dart';
import 'package:tunhub/vpn/connection_check_view.dart';
import 'package:tunhub/vpn/vpn_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'vpn_controller_test.dart' as f;
import 'adopt_resource_test.dart' as a;

class Net implements IpProbeTransport {
  @override
  Future<ProbeNetwork> network() async => const ProbeNetwork('wifi', 'wifi');
  @override
  Future<void> cancel() async {}
  @override
  Future<IpProbeResult> probe(
    IpProbeTarget target,
    ProbeNetwork network,
    Duration timeout,
    CancellationToken cancellation,
  ) async => const IpProbeResult(IpProbeStatus.reachable, 1);
}

class Probe implements CoreProbeTransport {
  final types = <String>[];
  final proxies = <Map<String, Object?>?>[];
  final downloads = <bool>[];
  Completer<void>? hold;
  @override
  Future<CoreTrafficCheck> probe(
    Map<String, Object?>? proxy,
    CancellationToken cancellation, {
    required bool udp,
    String directInterface = '',
    bool download = false,
  }) async {
    types.add(proxy?['type'] as String? ?? 'direct');
    proxies.add(proxy);
    downloads.add(download);
    if (hold != null) await cancellation.bind(hold!.future);
    cancellation.check();
    return const CoreTrafficCheck(
      status: CoreTrafficStatus.success,
      code: 'connected',
      tcp: true,
      udp: true,
      udpTested: true,
    );
  }
}

/// Answers proxied probes from [script] in turn (then success); the direct
/// control probe always works.
class ScriptedProbe extends Probe {
  ScriptedProbe(this.script);
  final List<CoreTrafficCheck> script;
  var proxied = 0;
  @override
  Future<CoreTrafficCheck> probe(
    Map<String, Object?>? proxy,
    CancellationToken cancellation, {
    required bool udp,
    String directInterface = '',
    bool download = false,
  }) async {
    final success = await super.probe(
      proxy,
      cancellation,
      udp: udp,
      directInterface: directInterface,
      download: download,
    );
    if (proxy == null) return success;
    final i = proxied++;
    return i < script.length ? script[i] : success;
  }
}

/// Takes a moment through the server and tells when it starts there.
class _SlowProbe extends Probe {
  void Function()? onProxied;
  @override
  Future<CoreTrafficCheck> probe(
    Map<String, Object?>? proxy,
    CancellationToken cancellation, {
    required bool udp,
    String directInterface = '',
    bool download = false,
  }) async {
    if (proxy != null) {
      onProxied?.call();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return super.probe(
      proxy,
      cancellation,
      udp: udp,
      directInterface: directInterface,
      download: download,
    );
  }
}

const _handshakeFailure = CoreTrafficCheck(
  status: CoreTrafficStatus.failed,
  code: 'connection_failed',
  failure: 'reality_auth',
  endpoint: 'reachable',
);
const _working = CoreTrafficCheck(
  status: CoreTrafficStatus.success,
  code: 'connected',
  tcp: true,
  udp: true,
  udpTested: true,
);

/// The handshake broke off for no reason the settings explain.
const _eofHandshake = CoreTrafficCheck(
  status: CoreTrafficStatus.failed,
  code: 'connection_failed',
  failure: 'eof',
  endpoint: 'reachable',
);

/// The address answers, the VPN handshake does not finish in time.
const _limitedHandshake = CoreTrafficCheck(
  status: CoreTrafficStatus.failed,
  code: 'connection_failed',
  failure: 'timeout',
  endpoint: 'reachable',
);

/// TCP and the transfer passed, UDP DNS through the server did not answer.
const _udpSilent = CoreTrafficCheck(
  status: CoreTrafficStatus.failed,
  code: 'connection_failed',
  tcp: true,
  udpTested: true,
  failure: 'udp',
);
const _blockedAddress = CoreTrafficCheck(
  status: CoreTrafficStatus.failed,
  code: 'connection_failed',
  failure: 'timeout',
  endpoint: 'timeout',
);

class DiagnosticRemote extends f.Remote {
  DiagnosticRemote(super.store, this.cleanup);
  final Map<String, Object?> cleanup;
  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken token, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'];
    if (action != 'probe_begin' && action != 'probe_end') {
      return super.request(request, token, sudoPassword: sudoPassword);
    }
    actions.add(action as String);
    if (action == 'probe_end') {
      return RunnerResponse.fromJson({
        ...response(),
        'connectionProbe': cleanup,
      });
    }
    final payload = jsonDecode(request.json['payload'] as String) as Map;
    return RunnerResponse.fromJson({
      ...response(),
      'connectionProbe': {
        'user': {
          'id': request.json['id'],
          'login': 'probe',
          'name': 'Probe',
          'enabled': true,
        },
        'observation': {
          'id': payload['resource'],
          'workspaceId': payload['workspace'],
          'spec': payload['spec'],
          'confirmed': true,
          'revision': 'fixture',
          'proxy': {
            'type': 'vless',
            'network': 'tcp',
            'tls': false,
            'udp': true,
            'servername': '',
          },
          'clients': [
            {
              'id': request.json['id'],
              'uuid': '22222222-2222-4222-8222-222222222222',
              'enabled': true,
            },
          ],
        },
      },
    });
  }
}

/// Loses the connection on the first lease end, as a dropped SSH session.
class _DroppingRemote extends DiagnosticRemote {
  _DroppingRemote(f.MemoryVpn store)
    : super(store, const {'closed': true, 'stable': true});
  void Function()? onDrop;
  var dropped = false;
  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken token, {
    String? sudoPassword,
  }) async {
    if (request.json['action'] == 'probe_end' && !dropped) {
      dropped = true;
      actions.add('probe_end');
      onDrop?.call();
      throw const SocketExceptionLike();
    }
    return super.request(request, token, sudoPassword: sudoPassword);
  }
}

final class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}

/// The runner side of a REALITY target check (connectivity_probe).
class TargetRemote extends f.Remote {
  TargetRemote(
    super.store, {
    this.begin = 'ok',
    this.cleanup = const {'closed': true, 'stable': true},
    this.port = 23456,
  });
  final String begin;

  /// The port the server gives the temporary inbound.
  final int port;
  final Map<String, Object?> cleanup;
  Map? payload;
  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken token, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'];
    if (action != 'probe_begin' && action != 'probe_end') {
      return super.request(request, token, sudoPassword: sudoPassword);
    }
    actions.add(action as String);
    if (action == 'probe_end') {
      return RunnerResponse.fromJson({
        ...response(),
        'connectionProbe': cleanup,
      });
    }
    payload = jsonDecode(request.json['payload'] as String) as Map;
    if (begin != 'ok') {
      return RunnerResponse.fromJson({...response(), 'code': begin});
    }
    final key = request.json['id'];
    return RunnerResponse.fromJson({
      ...response(),
      'connectionProbe': {
        'id': key,
        'expires': 1,
        'user': {
          'id': key,
          'login': 'probe-$key',
          'name': 'Probe',
          'enabled': true,
        },
        'observation': {
          'id': key,
          'workspaceId': 'probe',
          'confirmed': true,
          'revision': 'fixture',
          'publicKey': 'B' * 43,
          'shortId': '0123456789abcdef',
          'spec': {
            'id': key,
            'enabled': true,
            'listen': '',
            'port': port,
            'transport': 'raw',
            'security': 'reality',
            'target': 'alpha.example:443',
            'sni': 'alpha.example',
            'fingerprint': 'chrome',
            'endpoint': '',
            'externalPort': port,
          },
          'clients': [
            {
              'id': key,
              'uuid': '33333333-3333-4333-8333-333333333333',
              'enabled': true,
            },
          ],
        },
      },
    });
  }
}

VpnController create(
  f.MemoryVpn store,
  f.Remote remote,
  Probe probe,
  String target,
) => VpnController(
  repository: store,
  remote: (id) =>
      VpnRemote(transport: remote, panelId: f.panel, identity: 'identity-$id'),
  template: () => f.template,
  connectionProbe: ConnectionProbeEngine(
    core: probe,
    network: Net(),
    controls: [
      for (var i = 1; i <= 10; i++)
        IpControl('c$i', 'p$i', IpProbeTarget('192.0.2.$i', 443)),
    ],
  ),
  timer: (d, f) => Timer(Duration.zero, () {}),
);
Future<void> idle(VpnController c) async {
  for (var i = 0; i < 80; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
    if (!c.busy) return;
  }
  throw StateError('did not finish');
}

class _CountingListenable implements Listenable {
  final listeners = <VoidCallback>[];
  @override
  void addListener(VoidCallback listener) => listeners.add(listener);
  @override
  void removeListener(VoidCallback listener) => listeners.remove(listener);
}

class _Settings implements SettingsStore {
  final values = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => values[key];
  @override
  Future<void> writeSetting(String key, String value) async =>
      values[key] = value;
}

/// A device network that changes when the test says so.
class _MovingNet extends Net {
  var identity = 'wifi';
  @override
  Future<ProbeNetwork> network() async => ProbeNetwork(identity, 'wifi');
}

void main() {
  test('what looks like a provider limit', () {
    bool limited(CoreTrafficCheck traffic) => ConnectionCheck(
      status: ConnectionCheckStatus.failed,
      code: traffic.code,
      at: DateTime.utc(2026, 12, 3),
      traffic: traffic,
    ).looksLimited;
    expect(limited(_limitedHandshake), isTrue);
    expect(
      limited(
        const CoreTrafficCheck(
          status: CoreTrafficStatus.failed,
          code: 'connection_failed',
          tcp: true,
          failure: 'udp',
          endpoint: '',
        ),
      ),
      isFalse,
      reason: 'TCP passed, UDP did not: a warning about the server network',
    );
    expect(limited(_handshakeFailure), isFalse, reason: 'wrong keys or SNI');
    expect(limited(_blockedAddress), isFalse, reason: 'the address is silent');
  });

  test('a closed session lets its runner go', () async {
    final c = create(
      f.MemoryVpn(),
      f.Remote(f.MemoryVpn()),
      Probe(),
      'reality',
    );
    addTearDown(c.dispose);
    final runner = _CountingListenable();
    c.bindRunner('s1', runner, () => false);
    expect(runner.listeners, hasLength(1));
    // Before, only dispose of the whole controller removed it: a deleted
    // server kept its disposed runner (and SSH session) until exit.
    c.unbindRunner('s1', deleted: true);
    expect(runner.listeners, isEmpty);
    c.unbindRunner('s1');
    final next = _CountingListenable();
    c.bindRunner('s1', next, () => false);
    expect(next.listeners, hasLength(1));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  group('REALITY target check', () {
    Future<(ConnectionCheck, TargetRemote, Probe)> run(
      TargetRemote Function(f.MemoryVpn) remote,
    ) async {
      final store = f.MemoryVpn(), probe = Probe(), r = remote(store);
      final c = create(store, r, probe, 'one');
      addTearDown(c.dispose);
      await c.load();
      final check = await c.connections.checkRealityTarget(
        serverId: 'one',
        panelId: f.panel,
        endpoint: '203.0.113.10',
        target: 'alpha.example:443',
        sni: 'alpha.example',
      );
      return (check, r, probe);
    }

    test('traffic and 100 KB go through the temporary inbound', () async {
      final (check, remote, probe) = await run(TargetRemote.new);
      expect(check.status, ConnectionCheckStatus.working, reason: check.code);
      expect(remote.actions, ['probe_begin', 'probe_end']);
      expect(remote.payload, {
        'protocol': 'reality_target',
        'panel': f.panel,
        'target': 'alpha.example:443',
        'sni': 'alpha.example',
      });
      final index = probe.proxies.indexWhere((p) => p != null);
      final proxy = probe.proxies[index]!;
      expect(proxy['server'], '203.0.113.10');
      expect(proxy['port'], 23456);
      expect(proxy['servername'], 'alpha.example');
      expect(proxy['flow'], 'xtls-rprx-vision');
      expect((proxy['reality-opts'] as Map)['short-id'], '0123456789abcdef');
      expect(probe.downloads[index], isTrue);
    });

    test('a refused lease is reported and still ended', () async {
      final (check, remote, probe) = await run(
        (s) => TargetRemote(s, begin: 'probe_failed'),
      );
      expect(
        (check.status, check.code),
        (ConnectionCheckStatus.notTested, 'probe_failed'),
      );
      expect(remote.actions, ['probe_begin', 'probe_end']);
      expect(probe.proxies.whereType<Map>(), isEmpty);
    });

    test(
      'the form port is asked for; traffic reports the port given',
      () async {
        final store = f.MemoryVpn(), probe = Probe(), r = TargetRemote(store);
        final c = create(store, r, probe, 'one');
        addTearDown(c.dispose);
        await c.load();
        final stages = <(int, int?)>[];
        final check = await c.connections.checkRealityTarget(
          serverId: 'one',
          panelId: f.panel,
          endpoint: '203.0.113.10',
          target: 'alpha.example:443',
          sni: 'alpha.example',
          port: 443,
          onStage: (stage, [port]) => stages.add((stage, port)),
        );
        expect(check.status, ConnectionCheckStatus.working, reason: check.code);
        expect(r.payload?['port'], 443);
        // The fixture server had the port taken and chose another one.
        expect(stages, [(0, null), (1, 23456), (2, null)]);
      },
    );

    test('the transport always goes, the inbound only with its port', () async {
      const stream = {
        'transport': 'xhttp',
        'path': '/p',
        'host': '',
        'mode': 'auto',
      };
      for (final port in [443, null]) {
        final store = f.MemoryVpn(), r = TargetRemote(store);
        final c = create(store, r, Probe(), 'one');
        addTearDown(c.dispose);
        await c.load();
        await c.connections.checkRealityTarget(
          serverId: 'one',
          panelId: f.panel,
          endpoint: '203.0.113.10',
          target: 'alpha.example:443',
          sni: 'alpha.example',
          port: port,
          stream: stream,
          resource: 'a' * 32,
          workspace: 'b' * 32,
        );
        expect(r.payload?['stream'], stream);
        expect((
          r.payload?['port'],
          r.payload?['resource'],
          r.payload?['workspace'],
        ), port == null ? (null, null, null) : (443, 'a' * 32, 'b' * 32));
      }
    });

    test('an invalid form port is not sent', () async {
      final store = f.MemoryVpn(), r = TargetRemote(store);
      final c = create(store, r, Probe(), 'one');
      addTearDown(c.dispose);
      await c.load();
      await c.connections.checkRealityTarget(
        serverId: 'one',
        panelId: f.panel,
        endpoint: '203.0.113.10',
        target: 'alpha.example:443',
        sni: 'alpha.example',
        port: 70000,
      );
      expect(r.payload?.containsKey('port'), isFalse);
    });

    test('an unfinished cleanup replaces a working result', () async {
      final (check, _, _) = await run(
        (s) =>
            TargetRemote(s, cleanup: const {'closed': false, 'stable': false}),
      );
      expect(
        (check.status, check.code),
        (ConnectionCheckStatus.notTested, 'cleanup_pending'),
      );
    });
  });

  group('first check after a change', () {
    late DateTime now;
    setUp(() {
      now = DateTime.utc(2026, 12, 2, 12);
      ConnectionChecks.postChangeRetry = const Duration(milliseconds: 30);
      ConnectionChecks.limitRetry = const Duration(milliseconds: 30);
    });
    tearDown(() {
      ConnectionChecks.postChangeRetry = const Duration(seconds: 20);
      ConnectionChecks.limitRetry = const Duration(minutes: 5);
    });

    /// [candidatePort]: [candidates] SNI search checks, a minute apart, sent
    /// their traffic to this port of the server [sinceCandidates] before the
    /// change (they take the first entries of [script]).
    /// The controller [applied] made last uses this store and transport.
    late f.MemoryVpn store;
    late f.Remote transport;

    VpnController controllerOf(
      CoreProbeTransport probe, {
      SettingsStore? settings,
      IpProbeTransport? net,
    }) {
      final c = VpnController(
        repository: store,
        remote: (id) => VpnRemote(
          transport: transport,
          panelId: f.panel,
          identity: 'identity-$id',
        ),
        template: () => f.template,
        connectionProbe: ConnectionProbeEngine(
          core: probe,
          network: net ?? Net(),
          controls: [
            for (var i = 1; i <= 10; i++)
              IpControl('c$i', 'p$i', IpProbeTarget('192.0.2.$i', 443)),
          ],
        ),
        probeStore: settings,
        timer: (d, f) => Timer(Duration.zero, () {}),
        clock: () => now,
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<(VpnController, ScriptedProbe, ConnectionTarget)> applied(
      List<CoreTrafficCheck> script, {
      int? candidatePort,
      int candidates = 1,
      Duration sinceCandidates = Duration.zero,
      SettingsStore? settings,
      IpProbeTransport? net,
      List<String> jobEvents = const [],
    }) async {
      final probe = ScriptedProbe(script);
      store = f.MemoryVpn();
      transport = candidatePort == null
          ? f.Remote(store)
          : TargetRemote(store, port: candidatePort);
      transport.jobEvents = jobEvents;
      final c = controllerOf(probe, settings: settings, net: net);
      await c.load();
      if (candidatePort != null) {
        for (var i = 0; i < candidates; i++) {
          if (i > 0) now = now.add(const Duration(minutes: 1));
          final check = await c.connections.checkRealityTarget(
            serverId: 'one',
            panelId: f.panel,
            endpoint: '203.0.113.1',
            target: 'alpha.example:443',
            sni: 'alpha.example',
            port: 443,
          );
          expect(check.status, ConnectionCheckStatus.working);
        }
        now = now.add(sinceCandidates);
      }
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      await c.saveInbound(f.inbound('one', '1' * 32));
      await c.prepare();
      await c.apply();
      await idle(c);
      return (c, probe, (target: 'one', resource: '1' * 32));
    }

    Future<void> settle(VpnController c) async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await idle(c);
    }

    for (final (later, expected) in [
      (<CoreTrafficCheck>[], ConnectionCheckStatus.working),
      ([_handshakeFailure], ConnectionCheckStatus.failed),
    ]) {
      test(
        'a failure is repeated once after the pause: ${expected.name}',
        () async {
          final (c, probe, key) = await applied([_handshakeFailure, ...later]);
          final first = c.connections.result(key);
          expect(first?.code, 'connection_failed');
          expect(first?.failedStep, ConnectionCheckStep.handshake);
          expect(c.connections.retrying(key), isTrue);
          expect(
            probe.proxied,
            1,
            reason: 'one failure through the server is the answer',
          );
          // The timer ran, but by the clock the pause is not over yet.
          await settle(c);
          expect(probe.proxied, 1);
          now = now.add(const Duration(seconds: 21));
          c.notifyListeners();
          await settle(c);
          expect(probe.proxied, 2);
          expect(c.connections.result(key)?.status, expected);
          expect(c.connections.retrying(key), isFalse);
          // One repeat, not a series.
          now = now.add(const Duration(minutes: 1));
          c.notifyListeners();
          await settle(c);
          expect(probe.proxied, 2);
        },
      );
    }

    test('an address silent from this network is not asked again', () async {
      final (c, probe, key) = await applied([_blockedAddress]);
      final result = c.connections.result(key)!;
      expect(result.code, 'endpoint_unreachable');
      expect(result.failedStep, ConnectionCheckStep.endpoint);
      expect(c.connections.retrying(key), isFalse);
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 1);
    });

    test('after a series of SNI search checks, a silent address is asked '
        'once more, then named a possible limit', () async {
      final (c, probe, key) = await applied(
        [
          for (var i = 0; i < 2; i++) _working,
          for (var i = 0; i < 2; i++) _blockedAddress,
        ],
        candidatePort: 443,
        candidates: 2,
      );
      expect(probe.proxied, 3);
      expect(c.connections.result(key)?.code, 'endpoint_unreachable');
      expect(c.connections.retrying(key), isTrue);
      expect(c.connections.viewState(key).maybeBlocked, isFalse);
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 4);
      expect(c.connections.result(key)?.code, 'endpoint_unreachable');
      expect(c.connections.retrying(key), isFalse);
      expect(c.connections.viewState(key).limit, LimitCause.checks);
      // One more check once such a limit usually passed (the script is
      // over: it works), then no series.
      now = now.add(ConnectionChecks.limitRetry);
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 5);
      expect(c.connections.viewState(key).maybeBlocked, isFalse);
      now = now.add(const Duration(minutes: 10));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 5);
    });

    test('a single SNI search check just before opens no window', () async {
      final (c, probe, key) = await applied([
        _working,
        for (var i = 0; i < 2; i++) _blockedAddress,
      ], candidatePort: 443);
      expect(c.connections.result(key)?.code, 'endpoint_unreachable');
      expect(c.connections.retrying(key), isFalse);
      expect(c.connections.viewState(key).maybeBlocked, isFalse);
      expect(c.connections.limitWindowUntil(key), isNull);
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 2);
    });

    test(
      'a handshake failure there is a possible block after the repeat',
      () async {
        final (c, probe, key) = await applied(
          [
            for (var i = 0; i < 2; i++) _working,
            for (var i = 0; i < 2; i++) _eofHandshake,
          ],
          candidatePort: 443,
          candidates: 2,
        );
        expect(c.connections.retrying(key), isTrue);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 4);
        expect(c.connections.result(key)?.code, 'connection_failed');
        expect(c.connections.viewState(key).maybeBlocked, isTrue);
      },
    );

    test('SNI search checks on another port of the server count too', () async {
      final (c, probe, key) = await applied(
        [
          for (var i = 0; i < 2; i++) _working,
          for (var i = 0; i < 2; i++) _blockedAddress,
        ],
        candidatePort: 23456,
        candidates: 2,
      );
      expect(c.connections.retrying(key), isTrue);
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 4);
      final state = c.connections.viewState(key);
      expect(state.maybeBlocked, isTrue);
      expect(state.limit, LimitCause.checks);
    });

    test('a series that ended minutes ago opens no window', () async {
      final (c, probe, key) = await applied(
        [
          for (var i = 0; i < 2; i++) _working,
          for (var i = 0; i < 2; i++) _blockedAddress,
        ],
        candidatePort: 443,
        candidates: 2,
        sinceCandidates: const Duration(minutes: 3),
      );
      expect(probe.proxied, 3);
      expect(c.connections.retrying(key), isFalse);
      expect(c.connections.viewState(key).maybeBlocked, isFalse);
    });

    for (final (later, expected) in [
      (<CoreTrafficCheck>[], ConnectionCheckStatus.working),
      ([_limitedHandshake], ConnectionCheckStatus.failed),
    ]) {
      test('a reachable address with a handshake timeout is a possible limit, '
          'checked once more minutes later: ${expected.name}', () async {
        final (c, probe, key) = await applied([
          for (var i = 0; i < 2; i++) _limitedHandshake,
          ...later,
        ]);
        // A server restarting the inbound looks the same: the short repeat
        // comes first.
        expect(c.connections.retrying(key), isTrue);
        expect(c.connections.viewState(key).maybeBlocked, isFalse);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 2);
        var state = c.connections.viewState(key);
        expect(state.maybeBlocked, isTrue);
        expect(state.limit, LimitCause.handshake);
        expect(c.connections.retrying(key), isFalse);
        expect(
          c.connections.limitRetryAt(key),
          now.add(ConnectionChecks.limitRetry),
        );
        // Not before the limit could pass.
        await settle(c);
        expect(probe.proxied, 2);
        now = now.add(const Duration(minutes: 5));
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 3);
        state = c.connections.viewState(key);
        expect(state.result?.status, expected);
        expect(state.maybeBlocked, later.isNotEmpty);
        expect(c.connections.limitRetryAt(key), isNull);
        // One repeat, not a series.
        now = now.add(const Duration(minutes: 10));
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 3);
      });
    }

    test(
      'a repeat after a likely limit keeps its time over a restart',
      () async {
        final settings = _Settings();
        final (c, probe, key) = await applied([
          for (var i = 0; i < 2; i++) _limitedHandshake,
        ], settings: settings);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        final at = c.connections.limitRetryAt(key)!;
        expect(probe.proxied, 2);
        // The app closes before the repeat.
        c.connections.setForeground(false);
        await settle(c);
        final later = ScriptedProbe([]);
        final again = controllerOf(later, settings: settings);
        await again.load();
        await settle(again);
        expect(again.connections.limitRetryAt(key), at);
        expect(later.proxied, 0, reason: 'not at once after the restart');
        // The window of the limit is remembered too.
        expect(again.connections.limitWindowUntil(key), isNotNull);
        now = at;
        again.notifyListeners();
        await settle(again);
        expect(later.proxied, 1);
        expect(
          again.connections.result(key)?.status,
          ConnectionCheckStatus.working,
        );
        expect(again.connections.limitRetryAt(key), isNull);
      },
    );

    test(
      'on another network a repeat after a likely limit waits no more',
      () async {
        ConnectionChecks.limitRetry = const Duration(minutes: 5);
        final net = _MovingNet();
        final (c, probe, key) = await applied([
          for (var i = 0; i < 2; i++) _limitedHandshake,
        ], net: net);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        expect(c.connections.limitRetryAt(key), isNotNull);
        expect(probe.proxied, 2);
        // Same network: the repeat waits for its time.
        now = now.add(ConnectionChecks.networkPoll);
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 2);
        net.identity = 'lte';
        now = now.add(ConnectionChecks.networkPoll);
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 3);
        expect(
          c.connections.result(key)?.status,
          ConnectionCheckStatus.working,
        );
        expect(c.connections.limitRetryAt(key), isNull);
        // The window is the other network's.
        expect(c.connections.limitWindowUntil(key), isNull);
      },
    );

    test('a failure the settings explain is no possible limit in an open '
        'window either', () async {
      final (c, probe, key) = await applied(
        [
          for (var i = 0; i < 2; i++) _working,
          for (var i = 0; i < 2; i++) _handshakeFailure,
        ],
        candidatePort: 443,
        candidates: 2,
      );
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 4);
      expect(c.connections.limitWindowUntil(key), isNotNull);
      final state = c.connections.viewState(key);
      expect(state.result?.settingsRejected, isTrue);
      expect(state.limit, isNull);
      expect(state.maybeBlocked, isFalse);
      expect(c.connections.limitRetryAt(key), isNull);
    });

    for (final (events, name) in [
      (['inbound_ready', 'vless_checking', 'succeeded'], 'answers'),
      (<String>[], 'says nothing (runner before v112)'),
      (['inbound_not_ready', 'vless_checking', 'succeeded'], 'may start'),
    ]) {
      final repeated = events.isEmpty || events.first == 'inbound_not_ready';
      test('a failure after the server ${name.split(' (').first} is '
          '${repeated ? '' : 'not '}repeated: $name', () async {
        final (c, probe, key) = await applied([
          _handshakeFailure,
        ], jobEvents: events);
        final job = RunnerJob.fromJson(
          Map<String, dynamic>.from(c.workspace.servers['one']!['job'] as Map),
        );
        expect(job.inboundsReady, events.isEmpty ? isNull : !repeated);
        expect(c.connections.result(key)?.status, ConnectionCheckStatus.failed);
        expect(c.connections.retrying(key), repeated);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, repeated ? 2 : 1);
      });
    }

    test('in an open window, a failure after the server said the inbound '
        'answers is a likely limit at once', () async {
      final (c, probe, key) = await applied(
        [for (var i = 0; i < 2; i++) _working, _blockedAddress],
        candidatePort: 443,
        candidates: 2,
        jobEvents: ['inbound_ready', 'vless_checking', 'succeeded'],
      );
      expect(probe.proxied, 3);
      expect(c.connections.retrying(key), isFalse);
      expect(c.connections.viewState(key).limit, LimitCause.checks);
      expect(
        c.connections.limitRetryAt(key),
        now.add(ConnectionChecks.limitRetry),
      );
    });

    test('a failure the settings explain is no possible limit', () async {
      final (c, probe, key) = await applied([
        for (var i = 0; i < 2; i++) _handshakeFailure,
      ]);
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(probe.proxied, 2);
      expect(c.connections.viewState(key).maybeBlocked, isFalse);
      expect(c.connections.limitRetryAt(key), isNull);
    });

    for (final (name, port, since) in [
      ('after the window', 443, const Duration(minutes: 16)),
    ]) {
      test('SNI search checks $name change nothing', () async {
        final (c, probe, key) = await applied(
          [_working, _blockedAddress],
          candidatePort: port,
          sinceCandidates: since,
        );
        expect(c.connections.result(key)?.code, 'endpoint_unreachable');
        expect(c.connections.retrying(key), isFalse);
        expect(c.connections.viewState(key).maybeBlocked, isFalse);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        expect(probe.proxied, 2);
      });
    }

    test('a working repeat is not a possible block', () async {
      final (c, _, key) = await applied(
        [_working, _working, _blockedAddress],
        candidatePort: 443,
        candidates: 2,
      );
      now = now.add(const Duration(seconds: 21));
      c.notifyListeners();
      await settle(c);
      expect(c.connections.result(key)?.status, ConnectionCheckStatus.working);
      expect(c.connections.viewState(key).maybeBlocked, isFalse);
    });

    for (final candidatePort in [null, 443]) {
      test('UDP alone silent is neither repeated nor a possible limit, '
          'candidates: $candidatePort', () async {
        final (c, probe, key) = await applied([
          if (candidatePort != null) _working,
          _udpSilent,
        ], candidatePort: candidatePort);
        final proxied = probe.proxied;
        final state = c.connections.viewState(key);
        expect(state.result?.failedStep, ConnectionCheckStep.udp);
        expect(state.result?.onlyUdpFailed, isTrue);
        expect(state.maybeBlocked, isFalse);
        expect(c.connections.retrying(key), isFalse);
        expect(c.connections.limitRetryAt(key), isNull);
        for (final pause in [
          const Duration(seconds: 21),
          ConnectionChecks.limitRetry,
          const Duration(minutes: 16),
        ]) {
          now = now.add(pause);
          c.notifyListeners();
          await settle(c);
        }
        expect(probe.proxied, proxied, reason: 'no repeat by this code');
      });
    }

    testWidgets('the tile warns about UDP and offers no reconfiguring', (
      tester,
    ) async {
      late VpnController c;
      late ConnectionTarget key;
      await tester.runAsync(() async {
        (c, _, key) = await applied([_udpSilent]);
        c.connections.setForeground(false);
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      final l = await AppLocalizations.delegate.load(const Locale('ru'));
      expect(find.text(l.connectionUdpOnly), findsOneWidget);
      expect(
        find.text('${l.connectionStepUdp}\n${l.technicalCode('udp')}'),
        findsOneWidget,
      );
      expect(find.text(l.connectionFailed), findsNothing);
      expect(find.text(l.connectionMaybeLimited), findsNothing);
      expect(find.text(l.connectionRetrySoon), findsNothing);
      expect(find.text(l.connectionReconfigure), findsNothing);
    });

    testWidgets('the tile names a possible block', (tester) async {
      late VpnController c;
      late ConnectionTarget key;
      await tester.runAsync(() async {
        (c, _, key) = await applied(
          [
            for (var i = 0; i < 2; i++) _working,
            for (var i = 0; i < 2; i++) _blockedAddress,
          ],
          candidatePort: 443,
          candidates: 2,
        );
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        c.connections.setForeground(false);
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      final l = await AppLocalizations.delegate.load(const Locale('ru'));
      expect(find.text(l.connectionMaybeLimitedAfterChecks), findsOneWidget);
      expect(find.text(l.connectionEndpointUnreachable), findsNothing);
      expect(find.text(l.connectionRetrySoon), findsNothing);
      // A manual check is allowed, with the advice to wait.
      final until = c.connections.limitWindowUntil(key)!;
      final time = MaterialLocalizations.of(
        tester.element(find.byType(ConnectionCheckView)),
      ).formatTimeOfDay(TimeOfDay.fromDateTime(until.toLocal()));
      expect(find.text(l.connectionLimitWindowWait(time)), findsOneWidget);
      final button = find.byKey(
        ValueKey('connection-check-${key.target}-${key.resource}'),
      );
      await tester.pump();
      expect(tester.widget<TextButton>(button).onPressed, isNotNull);
    });

    testWidgets('in an open window the tile offers reconfiguring after a '
        'failure the settings explain', (tester) async {
      late VpnController c;
      late ConnectionTarget key;
      await tester.runAsync(() async {
        (c, _, key) = await applied(
          [
            for (var i = 0; i < 2; i++) _working,
            for (var i = 0; i < 2; i++) _handshakeFailure,
          ],
          candidatePort: 443,
          candidates: 2,
        );
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        c.connections.setForeground(false);
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      final l = await AppLocalizations.delegate.load(const Locale('ru'));
      expect(c.connections.limitWindowUntil(key), isNotNull);
      expect(find.text(l.connectionMaybeLimitedAfterChecks), findsNothing);
      expect(find.text(l.connectionReconfigure), findsOneWidget);
    });

    testWidgets('the tile names a likely limit and when it is checked again', (
      tester,
    ) async {
      late VpnController c;
      late ConnectionTarget key;
      await tester.runAsync(() async {
        (c, _, key) = await applied([
          for (var i = 0; i < 2; i++) _limitedHandshake,
        ]);
        now = now.add(const Duration(seconds: 21));
        c.notifyListeners();
        await settle(c);
        c.connections.setForeground(false);
      });
      final at = c.connections.limitRetryAt(key)!;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      final l = await AppLocalizations.delegate.load(const Locale('ru'));
      final time = MaterialLocalizations.of(
        tester.element(find.byType(ConnectionCheckView)),
      ).formatTimeOfDay(TimeOfDay.fromDateTime(at.toLocal()));
      expect(find.text(l.connectionMaybeLimited), findsOneWidget);
      expect(find.text(l.connectionLimitRetryAt(time)), findsOneWidget);
      expect(find.text(l.connectionRetrySoon), findsNothing);
      expect(find.text(l.connectionReconfigure), findsNothing);
    });

    testWidgets('the tile shows the step and the coming repeat', (
      tester,
    ) async {
      late VpnController c;
      late ConnectionTarget key;
      await tester.runAsync(() async {
        (c, _, key) = await applied([_handshakeFailure]);
        c.connections.setForeground(false);
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      final l = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        find.text(
          '${l.connectionStepHandshake}\n${l.technicalCode('reality_auth')}'
          '\n${l.connectionCheckEndpoint('reachable')}',
        ),
        findsOneWidget,
      );
      expect(find.text(l.connectionRetrySoon), findsOneWidget);
    });
  });

  for (final (cleanup, expected) in [
    ({'closed': true, 'stable': true}, 'connected'),
    ({'closed': true, 'stable': false}, 'changed'),
    ({'closed': false, 'stable': false}, 'cleanup_pending'),
  ]) {
    test('external VLESS reports $expected after diagnostic cleanup', () async {
      final store = f.MemoryVpn(), probe = Probe();
      final remote = DiagnosticRemote(store, cleanup);
      final c = create(store, remote, probe, 'one');
      addTearDown(c.dispose);
      await c.load();
      final key = c.connections.registerExternal(
        'one',
        a.spec('vless'),
        'identity-one',
      );
      await c.connections.check(key);
      expect(
        probe.types,
        ['vless'],
        reason: '${remote.actions}: ${c.connections.result(key)?.code}',
      );
      expect(remote.actions, ['probe_begin', 'probe_end']);
      expect(c.connections.result(key)?.code, expected);
      expect(c.workspace.users, isEmpty);
      expect(c.workspace.inbounds, isEmpty);
    });
  }
  test('checking all checks every target, one at a time', () async {
    final store = f.MemoryVpn(), probe = _SlowProbe();
    final remote = DiagnosticRemote(store, const {
      'closed': true,
      'stable': true,
    });
    final c = create(store, remote, probe, 'one');
    addTearDown(c.dispose);
    await c.load();
    final keys = [
      for (final id in ['1' * 32, '2' * 32])
        for (final server in ['one', 'two'])
          c.connections.registerExternal(server, {
            ...a.spec('vless'),
            'id': id,
          }, 'identity-$server'),
    ];
    // No parallel connections to a server (owner, 2026-12-03); until then
    // the parallel workers' checks were refused while one ran, and only the
    // first target got a result.
    final running = <List<ConnectionTarget>>[];
    probe.onProxied = () =>
        running.add(keys.where(c.connections.isTargetRunning).toList());
    await c.connections.checkAll(keys);
    expect(running, [
      for (final key in keys) [key],
    ]);
    for (final key in keys) {
      expect(c.connections.result(key)?.code, 'connected');
    }
    expect(c.connections.skipped, isEmpty);
  });

  test(
    'a lease whose end met a lost connection is ended after reconnecting',
    () async {
      final store = f.MemoryVpn(), probe = Probe();
      final remote = _DroppingRemote(store);
      var connected = true, reconnects = 0;
      final c = VpnController(
        repository: store,
        remote: (id) => connected
            ? VpnRemote(
                transport: remote,
                panelId: f.panel,
                identity: 'identity-$id',
              )
            : null,
        connectForAction: (id) async {
          reconnects++;
          connected = true;
          return true;
        },
        template: () => f.template,
        connectionProbe: ConnectionProbeEngine(
          core: probe,
          network: Net(),
          controls: [
            for (var i = 1; i <= 10; i++)
              IpControl('c$i', 'p$i', IpProbeTarget('192.0.2.$i', 443)),
          ],
        ),
        timer: (d, f) => Timer(Duration.zero, () {}),
      );
      addTearDown(c.dispose);
      await c.load();
      remote.onDrop = () => connected = false;
      final key = c.connections.registerExternal(
        'one',
        a.spec('vless'),
        'identity-one',
      );
      await c.connections.check(key);
      // The test client is not left on the server until its lease expires.
      expect(remote.actions, ['probe_begin', 'probe_end', 'probe_end']);
      expect(reconnects, 1);
      expect(c.connections.result(key)?.code, 'connected');
    },
  );

  test(
    'local auto-check waits for successful readback; reload alone does not probe',
    () async {
      final store = f.MemoryVpn(),
          remote = f.Remote(f.MemoryVpn()),
          probe = Probe();
      final realRemote = f.Remote(store);
      final c = create(store, realRemote, probe, 'one');
      addTearDown(c.dispose);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      await c.saveInbound(f.inbound('one', '1' * 32));
      await idle(c);
      expect(probe.types, isEmpty);
      await c.prepare();
      await c.apply();
      await idle(c);
      expect(probe.types, ['vless']);
      final bytes = store.raw;
      expect(
        c.connections.result((target: 'one', resource: '1' * 32))?.status,
        ConnectionCheckStatus.working,
      );
      await c.connections.check((target: 'one', resource: '1' * 32));
      expect(store.raw, bytes);
      final freshProbe = Probe(),
          fresh = create(store, realRemote, freshProbe, 'one');
      addTearDown(fresh.dispose);
      await fresh.load();
      await idle(fresh);
      expect(freshProbe.types, isEmpty);
      expect(remote.actions, isEmpty);
    },
  );
  for (final protocol in ['vless', 'awg', 'tt']) {
    test(
      'manual check uses compiled $protocol outbound and discards a stale result',
      () async {
        final store = f.MemoryVpn(), probe = Probe();
        final remote = a.AdoptionRemote(store, protocol);
        final target = protocol == 'awg'
            ? awgTarget('one')
            : protocol == 'tt'
            ? ttTarget('one')
            : 'one';
        final c = create(store, remote, probe, target);
        addTearDown(c.dispose);
        c.connections.setForeground(false);
        await c.load();
        await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
        await c.adoptResource(
          target: target,
          expectedIdentity: 'identity-$target',
          spec: a.spec(protocol),
        );
        expect(c.error, isNull);
        // Adoption is already read back; no local save queue was involved.
        c.connections.setForeground(true);
        await idle(c);
        final key = (target: target, resource: 'd' * 32);
        await c.connections.check(key);
        expect(
          probe.types.last,
          protocol == 'awg'
              ? 'wireguard'
              : protocol == 'tt'
              ? 'trusttunnel'
              : 'vless',
        );
        expect(
          c.connections.result(key)?.status,
          ConnectionCheckStatus.working,
        );
        c.workspace = c.workspace.copy(
          servers: {
            ...c.workspace.servers,
            target: {...c.workspace.servers[target]!, 'identity': 'changed'},
          },
        );
        expect(c.connections.result(key), isNull);
      },
    );
  }
  for (final locale in ['ru', 'en']) {
    testWidgets('connection buttons fit 390px at text scale 2: $locale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = f.MemoryVpn(),
          probe = Probe(),
          remote = f.Remote(f.MemoryVpn());
      final c = create(store, remote, probe, 'one');
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: Column(
              children: [
                ConnectionCheckAll(controller: c, targets: const []),
                ConnectionCheckView(
                  controller: c,
                  target: (target: 'one', resource: '1' * 32),
                  onEdit: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  test('a test client left in the resource is named as the reason', () async {
    final c = create(f.MemoryVpn(), f.Remote(f.MemoryVpn()), Probe(), 'one');
    addTearDown(c.dispose);
    await c.load();
    final inboundId = '1' * 32;
    final inbound = f.inbound('one', inboundId);
    c.workspace = c.workspace.copy(inbounds: [inbound]);
    c.workspace = c.workspace.copy(
      servers: {
        'one': {
          'identity': 'identity-one',
          'observed': [
            {
              'id': inboundId,
              'workspaceId': c.workspace.resourceWorkspaceId('one'),
              'spec': inbound.spec,
              'confirmed': false,
              'reason': 'probe_client',
            },
          ],
          'pending': null,
          'error': null,
        },
      },
    );
    final key = (target: 'one', resource: inboundId);
    expect(c.connections.unavailableReasonCode(key), 'vpn_pending_probe');
  });

  testWidgets(
    'ConnectionCheckView shows unavailable reason when resource unconfirmed',
    (tester) async {
      final store = f.MemoryVpn(),
          probe = Probe(),
          remote = f.Remote(f.MemoryVpn());
      final c = create(store, remote, probe, 'one');
      addTearDown(c.dispose);
      await c.load();
      final inboundId = '1' * 32;
      c.workspace = c.workspace.copy(
        inbounds: [f.inbound('one', inboundId)],
        servers: {
          'one': {
            'identity': 'identity-one',
            'observed': <dynamic>[],
            'pending': null,
            // Sent while the server was away: awaiting its readback.
            'authorizedPayload': '{}',
            'error': null,
          },
        },
      );
      final key = (target: 'one', resource: inboundId);
      expect(c.connections.available(key), isFalse);
      expect(c.connections.unavailableReasonCode(key), 'vpn_pending_readback');

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Сервер ещё не подтвердил этот ресурс.'),
        findsOneWidget,
      );

      c.workspace = c.workspace.copy(
        servers: {
          'one': {
            'identity': 'identity-one',
            'observed': <dynamic>[],
            'pending': null,
            'error': 'vless_conflict',
          },
        },
      );
      expect(c.connections.unavailableReasonCode(key), 'vless_conflict');
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Конфигурация сервера изменилась. Обновите сведения и разберите конфликт перед повторным применением.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('connectionCheckMessage formats busy and timeout explicitly', (
    tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final l = AppLocalizations.of(ctx);
    final now = DateTime.now().toUtc();
    expect(
      connectionCheckMessage(
        l,
        ConnectionCheck(
          status: ConnectionCheckStatus.notTested,
          code: 'busy',
          at: now,
        ),
      ),
      'Сервер или служба проверки заняты. Повторите попытку через несколько секунд.',
    );
    expect(
      connectionCheckMessage(
        l,
        ConnectionCheck(
          status: ConnectionCheckStatus.notTested,
          code: 'timeout',
          at: now,
        ),
      ),
      'Время ожидания ответа сервера истекло. Проверьте доступность порта и сервера.',
    );
  });

  testWidgets('ConnectionCheckView disables button when another check is busy', (
    tester,
  ) async {
    final store = f.MemoryVpn(),
        probe = Probe(),
        remote = f.Remote(f.MemoryVpn());
    final c = create(store, remote, probe, 'one');
    addTearDown(c.dispose);
    await c.load();
    final inboundId = '1' * 32;
    c.workspace = c.workspace.copy(
      inbounds: [f.inbound('one', inboundId)],
      servers: {
        'one': {
          'identity': 'identity-one',
          'workspaceId': c.workspace.resourceWorkspaceId('one'),
          'observed': [
            {
              'id': inboundId,
              'workspaceId': c.workspace.resourceWorkspaceId('one'),
              'spec': f.inbound('one', inboundId).spec,
              'confirmed': true,
              'revision': '1',
            },
          ],
          'pending': null,
          'error': null,
        },
      },
    );
    final target1 = (target: 'one', resource: inboundId);
    final target2 = (target: 'one', resource: '2' * 32);
    expect(c.connections.available(target1), isTrue);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ConnectionCheckView(
            controller: c,
            target: target1,
            onEdit: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final buttonFinder = find.byKey(
      ValueKey('connection-check-one-$inboundId'),
    );
    expect(tester.widget<TextButton>(buttonFinder).onPressed, isNotNull);

    // Simulate another check in progress (target2 is running, so c.connections.busy is true)
    c.connections.current = target2;
    c.notifyListeners();
    await tester.pump();
    expect(c.connections.busy, isTrue);
    // Button for target1 must now be disabled because c.busy is true
    expect(tester.widget<TextButton>(buttonFinder).onPressed, isNull);

    // When check completes, button becomes enabled again
    c.connections.current = null;
    c.notifyListeners();
    await tester.pump();
    expect(tester.widget<TextButton>(buttonFinder).onPressed, isNotNull);
  });

  test(
    'transient busy does not discard target from pending and expires after 15s',
    () async {
      final store = f.MemoryVpn(), probe = Probe();
      final realRemote = DiagnosticRemote(store, {
        'closed': true,
        'stable': true,
      });
      final c = VpnController(
        repository: store,
        remote: (id) => VpnRemote(
          transport: realRemote,
          panelId: f.panel,
          identity: 'identity-$id',
        ),
        template: () => f.template,
        enterConnectionTraffic: () async => false, // Always busy
        connectionProbe: ConnectionProbeEngine(
          core: probe,
          network: Net(),
          controls: [
            for (var i = 1; i <= 10; i++)
              IpControl('c$i', 'p$i', IpProbeTarget('192.0.2.$i', 443)),
          ],
        ),
        timer: (d, f) => Timer(Duration.zero, () {}),
      );
      addTearDown(c.dispose);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      final inbound = f.inbound('one', '1' * 32);
      await c.saveInbound(inbound);
      c.workspace = c.workspace.copy(
        servers: {
          'one': {
            'identity': 'identity-one',
            'workspaceId': c.workspace.resourceWorkspaceId('one'),
            'observed': [
              {
                'id': inbound.id,
                'workspaceId': c.workspace.resourceWorkspaceId('one'),
                'spec': inbound.spec,
                'confirmed': true,
                'revision': '1',
              },
            ],
            'pending': null,
            'error': null,
          },
        },
      );
      final key = (target: 'one', resource: inbound.id);
      expect(c.connections.available(key), isTrue);

      // Running check will encounter enterConnectionTraffic == false
      final result = await c.connections.check(key);
      expect(result?.code, 'busy');
      expect(c.connections.result(key)?.code, 'busy');
    },
  );

  test(
    'failed prepare sets prepareError and avoids false vpn_conflict',
    () async {
      final store = f.MemoryVpn();
      final remote = _PlanCodeRemote(store);
      final c = create(store, remote, Probe(), 'one');
      addTearDown(c.dispose);
      final original = f.inbound('one', '1' * 32);
      final key = (target: 'one', resource: original.id);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      await c.saveInbound(original);
      await c.prepareAndApply(serverIds: {'one'});
      expect(
        c.connections.evaluateReadiness(key).state,
        InboundReadinessState.ready,
      );

      // Edit inbound locally and fail vless_plan with vless_port_busy.
      remote.planErrorCode = 'vless_port_busy';
      final edited = VlessInbound(
        serverId: 'one',
        spec: {...original.spec, 'transport': 'raw'},
      );
      await c.saveInbound(edited);
      await c.prepareAndApply(serverIds: {'one'});
      expect(c.error, 'vless_port_busy');

      final busyReadiness = c.connections.evaluateReadiness(key);
      expect(busyReadiness.state, InboundReadinessState.connectivityFailed);
      expect(busyReadiness.diagnosticReason, 'vless_port_busy');

      // Genuine conflict from prepare (vless_conflict) stays vpn_conflict.
      remote.planErrorCode = 'vless_conflict';
      await c.prepareAndApply(serverIds: {'one'});
      final conflictReadiness = c.connections.evaluateReadiness(key);
      expect(
        conflictReadiness.state,
        InboundReadinessState.unconfirmedReadback,
      );
      expect(conflictReadiness.diagnosticReason, 'vpn_conflict');

      // Refresh clears prepareError; remaining drift still reports vpn_conflict.
      await c.refreshServer('one');
      final driftReadiness = c.connections.evaluateReadiness(key);
      expect(driftReadiness.state, InboundReadinessState.unconfirmedReadback);
      expect(driftReadiness.diagnosticReason, 'vpn_conflict');
    },
  );

  testWidgets(
    'ConnectionCheckView renders prepare error instead of false vpn_conflict',
    (tester) async {
      late VpnController c;
      final original = f.inbound('one', '1' * 32);
      final key = (target: 'one', resource: original.id);
      await tester.runAsync(() async {
        final store = f.MemoryVpn();
        final remote = _PlanCodeRemote(store);
        c = create(store, remote, Probe(), 'one');
        addTearDown(c.dispose);
        c.connections.setForeground(false);
        await c.load();
        await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
        await c.saveInbound(original);
        await c.prepareAndApply(serverIds: {'one'});
        remote.planErrorCode = 'vless_port_busy';
        await c.saveInbound(
          VlessInbound(
            serverId: 'one',
            spec: {...original.spec, 'transport': 'raw'},
          ),
        );
        await c.prepareAndApply(serverIds: {'one'});
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ConnectionCheckView(
              controller: c,
              target: key,
              onEdit: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Адрес или порт прослушивания недоступен либо конфликтует с другим inbound.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Конфигурация сервера изменилась. Обновите сведения и разберите конфликт перед повторным применением.',
        ),
        findsNothing,
      );
    },
  );
}

class _PlanCodeRemote extends DiagnosticRemote {
  _PlanCodeRemote(f.MemoryVpn store)
    : super(store, const {'closed': true, 'stable': true});
  String? planErrorCode;
  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken token, {
    String? sudoPassword,
  }) async {
    if (request.json['action'] == 'vless_plan' && planErrorCode != null) {
      return RunnerResponse.fromJson({...response(), 'code': planErrorCode});
    }
    return super.request(request, token, sudoPassword: sudoPassword);
  }
}
