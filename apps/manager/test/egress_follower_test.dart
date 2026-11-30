import 'dart:async';
import 'dart:convert';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/runner/runner_controller.dart';
import 'package:antirkn_manager/ssh/egress_follower.dart';
import 'package:flutter_test/flutter_test.dart';

import 'runner_support.dart';

const _uuid = '11111111-2222-4333-8444-555555555555';
const _old =
    'vless://$_uuid@203.0.113.7:443?type=tcp&security=tls&sni=one.example';
const _new =
    'vless://$_uuid@203.0.113.7:8443?type=tcp&security=tls&sni=two.example';
const _origin = {
  'server': 'source',
  'panelId': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  'inboundId': 5,
};

class _Settings implements SettingsStore {
  final values = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => values[key];
  @override
  Future<void> writeSetting(String key, String value) async =>
      values[key] = value;
}

/// The server with the inbound: answers the service client's link.
class _Source extends FakeRunnerTransport {
  _Source(super.store);
  String code = 'ok';
  String link = _new;
  String discoveryCode = 'ok';
  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'] as String;
    if (action == 'panel_discover' && discoveryCode != 'ok') {
      return RunnerResponse.fromJson({
        'version': 1,
        'code': discoveryCode,
        'alive': true,
        'jobs': <Object?>[],
      });
    }
    if (action.startsWith('egress_access_')) {
      requests.add(request);
      return RunnerResponse.fromJson({
        'version': 1,
        // Issuing again is refused here: the test only needs the attempt.
        'code': action == 'egress_access_link' ? code : 'egress_conflict',
        'alive': true,
        'jobs': <Object?>[],
        if (action == 'egress_access_link' && code == 'ok')
          'egress': {'uri': link},
      });
    }
    return super.request(request, cancellation, sudoPassword: sudoPassword);
  }
}

/// The exit server: its exit goes through the source's inbound.
class _Exit extends FakeRunnerTransport {
  _Exit(super.store);
  String applyStatus = 'succeeded';
  Map<String, Object?> state = {
    'enabled': true,
    'name': 'Source · exit',
    'uri': '$_old#Source%20%C2%B7%20exit',
    'origin': _origin,
    'observedHash': 'f' * 64,
  };
  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'] as String;
    if (action == 'submit' && request.json['kind'] == 'egress_apply') {
      final p = jsonDecode(request.json['payload'] as String) as Map;
      job = runnerJob(
        request.id!,
        kind: 'egress_apply',
        status: applyStatus,
        count: 3,
        interval: 1,
        events: applyStatus == 'failed'
            ? [
                {
                  'sequence': 1,
                  'timestamp': 1789340000,
                  'code': 'egress_probe_failed',
                  'progress': 0,
                  'total': 3,
                },
                {
                  'sequence': 2,
                  'timestamp': 1789340001,
                  'code': 'failed',
                  'progress': 0,
                  'total': 3,
                },
              ]
            : null,
      );
      if (applyStatus == 'succeeded') {
        state = {...state, 'uri': p['uri'], 'origin': p['origin']};
      }
    }
    if (action == 'egress_state' || action == 'egress_plan') {
      requests.add(request);
      return RunnerResponse.fromJson({
        'version': 1,
        'code': 'ok',
        'alive': true,
        'jobs': <Object?>[],
        'egress': action == 'egress_plan' ? {'fingerprint': 'e' * 64} : state,
      });
    }
    return super.request(request, cancellation, sudoPassword: sudoPassword);
  }
}

void main() {
  late _Source source;
  late _Exit exit;
  late RunnerController sourceRunner, exitRunner;
  late _Settings settings;
  late EgressFollower follower;
  late List<String> connected;
  var reachable = <String>{};

  RunnerController runner(String id, FakeRunnerTransport remote) =>
      RunnerController(
        serverId: id,
        transport: () => remote,
        identity: () => '$id|key',
        password: () => null,
        accessFailure: (_) {},
        store: remote.store,
      );

  Future<void> ready(RunnerController c, FakeRunnerTransport remote) async {
    await c.prepareInstall();
    await c.applyInstall();
    remote
      ..recoveredAccess = {
        'id': 'a' * 32,
        'port': 2053,
        'basePath': '/',
        'username': 'antirkn',
        'password': 'A' * 43,
        'panelVersion': '3.7.0',
        'xrayVersion': '26.7.28',
      }
      ..discovery = {
        'panels': [
          {
            'source': 'systemd',
            'port': 2053,
            'inbounds': [
              {
                'id': 5,
                'name': 'exit',
                'enabled': true,
                'protocol': 'vless',
                'listen': '',
                'port': 8443,
              },
            ],
          },
        ],
        'failed': false,
        'cliAvailable': false,
      };
    await c.discoverPanel();
  }

  setUp(() async {
    source = _Source(MemoryRunnerJournal());
    exit = _Exit(MemoryRunnerJournal());
    sourceRunner = runner('source', source);
    exitRunner = runner('exit', exit);
    await ready(sourceRunner, source);
    await ready(exitRunner, exit);
    source.requests.clear();
    exit.requests.clear();
    settings = _Settings();
    connected = [];
    reachable = {'source', 'exit'};
    follower = EgressFollower(
      servers: () => const ['source', 'exit'],
      connect: (id) async {
        connected.add(id);
        if (!reachable.contains(id)) return null;
        return id == 'source' ? sourceRunner : exitRunner;
      },
      cachedEgress: (id) async =>
          (id == 'source' ? sourceRunner : exitRunner).egress,
      destination: (id, row) => (host: '203.0.113.7', port: row['port'] as int),
      store: settings,
      pollDelay: Duration.zero,
      pollAttempts: 3,
    );
  });
  tearDown(() {
    follower.dispose();
    sourceRunner.dispose();
    exitRunner.dispose();
  });

  Map<String, dynamic> payload(RunnerRequest r) =>
      jsonDecode(r.json['payload'] as String) as Map<String, dynamic>;
  Iterable<RunnerRequest> links() =>
      source.requests.where((r) => r.json['action'] == 'egress_access_link');
  Iterable<RunnerRequest> plans() =>
      exit.requests.where((r) => r.json['action'] == 'egress_plan');

  test(
    'a failed panel read is not taken for a panel without inbounds',
    () async {
      expect(await sourceRunner.rediscoverPanel(), isTrue);
      expect(sourceRunner.panelInbounds.map((r) => r['id']), [5]);
      source.discoveryCode = 'failed';
      expect(await sourceRunner.rediscoverPanel(), isFalse);
      expect(sourceRunner.panelInbounds, isEmpty);
    },
  );

  test('an edit of the inbound moves the exit to its new link', () async {
    await follower.inboundsChanged('source');
    final read = links().single;
    expect(payload(read), {
      'panelId': 'a' * 32,
      'source': 'exit',
      'inboundId': 5,
      'endpoint': '203.0.113.7',
      'externalPort': 8443,
    });
    final plan = payload(plans().single);
    // The new settings keep the exit's name and where it came from.
    expect(plan['uri'], namedShareLink(_new, 'Source · exit'));
    expect(plan['origin'], _origin);
    expect(plan['enabled'], isTrue);
    expect(follower.stale, isEmpty);
    // Read back, not assumed.
    expect(exitRunner.egress!['uri'], namedShareLink(_new, 'Source · exit'));
  });

  test('an exit that refuses the new settings stays marked', () async {
    exit.applyStatus = 'failed';
    await follower.inboundsChanged('source');
    expect(plans(), hasLength(1));
    expect(follower.stale, {'exit': 'egress_probe_failed'});
    expect(follower.behindOn('source'), ['exit']);
  });

  test('an edit during a running pass gets its own pass', () async {
    final gate = Completer<void>();
    exit.submitGate = gate;
    final first = follower.inboundsChanged('source');
    await pumpEventQueue();
    while (plans().isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    // The second edit lands while the first link is being applied.
    const third =
        'vless://$_uuid@203.0.113.7:9443?type=tcp&security=tls&sni=three.example';
    source.link = third;
    await follower.inboundsChanged('source');
    exit.submitGate = null;
    gate.complete();
    await first;
    expect(plans().map((r) => payload(r)['uri']), [
      namedShareLink(_new, 'Source · exit'),
      namedShareLink(third, 'Source · exit'),
    ]);
    expect(follower.stale, isEmpty);
  });

  test('the same link in another letter case is not an update', () async {
    exit.state = {
      ...exit.state,
      'uri': 'vless://$_uuid@exit.example:443?type=tcp&security=tls#Exit',
    };
    await exitRunner.refreshEgress();
    source.link = 'vless://$_uuid@Exit.Example:443?type=tcp&security=tls';
    await follower.inboundsChanged('source');
    expect(links(), hasLength(1));
    expect(plans(), isEmpty);
    expect(follower.stale, isEmpty);
  });

  test('a failed panel read is not a gone inbound', () async {
    source.discovery = {
      'panels': <Object?>[],
      'failed': true,
      'cliAvailable': false,
    };
    await follower.inboundsChanged('source');
    expect(links(), isEmpty);
    expect(follower.stale, {'exit': 'egress_follow_unreachable'});
  });

  test('a client-only edit leaves the exit server alone', () async {
    source.link = _old;
    await follower.inboundsChanged('source');
    expect(links(), hasLength(1));
    expect(connected, ['source']);
    expect(plans(), isEmpty);
    expect(follower.stale, isEmpty);
  });

  test('an exit set from a pasted link is not followed', () async {
    exit.state = {...exit.state}..remove('origin');
    await exitRunner.refreshEgress();
    await follower.inboundsChanged('source');
    expect(connected, isEmpty);
    expect(links(), isEmpty);
  });

  test('an unreachable exit is marked until an update succeeds', () async {
    reachable = {'source'};
    await follower.inboundsChanged('source');
    expect(plans(), isEmpty);
    expect(follower.stale, {'exit': 'egress_follow_unreachable'});
    expect(jsonDecode(settings.values['egressFollowStale']!), {
      'exit': {'code': 'egress_follow_unreachable', 'server': 'source'},
    });
    // The server with the inbound knows whose exit is behind it.
    expect(follower.behindOn('source'), ['exit']);
    expect(follower.behindOn('exit'), isEmpty);
    // A later run of the app still knows.
    final restored = EgressFollower(
      servers: () => const ['source', 'exit'],
      connect: (_) async => null,
      cachedEgress: (_) async => null,
      destination: (_, _) => (host: '', port: 0),
      store: settings,
    );
    await restored.load();
    expect(restored.stale, {'exit': 'egress_follow_unreachable'});
    expect(restored.behindOn('source'), ['exit']);
    restored.dispose();

    reachable = {'source', 'exit'};
    var asked = 0;
    expect(
      await follower.follow(
        'exit',
        login: (_) async {
          asked++;
          return true;
        },
      ),
      isTrue,
    );
    expect(asked, 0); // Both panels were already logged in.
    expect(
      payload(plans().single)['uri'],
      namedShareLink(_new, 'Source · exit'),
    );
    expect(follower.stale, isEmpty);
    expect(follower.behindOn('source'), isEmpty);
    expect(jsonDecode(settings.values['egressFollowStale']!), isEmpty);
  });

  test('a gone inbound or service client is reported, not guessed', () async {
    source.code = 'missing';
    await follower.inboundsChanged('source');
    // Issuing again restarts Xray on the source: never in the background.
    expect(
      source.requests.map((r) => r.json['action']),
      isNot(contains('egress_access_plan')),
    );
    expect(follower.stale, {'exit': 'egress_follow_missing'});
    // The user's update issues it; this fixture refuses that plan.
    await follower.follow('exit', login: (_) async => true);
    expect(
      source.requests.map((r) => r.json['action']),
      contains('egress_access_plan'),
    );
    expect(plans(), isEmpty);
    expect(follower.stale, {'exit': 'egress_conflict'});

    source.code = 'ok';
    exit.state = {
      ...exit.state,
      'origin': {..._origin, 'inboundId': 6},
    };
    await exitRunner.refreshEgress();
    await follower.inboundsChanged('source');
    expect(follower.stale, {'exit': 'egress_follow_missing'});
    expect(plans(), isEmpty);
  });
}
