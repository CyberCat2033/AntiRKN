import 'dart:async';
import 'dart:convert';

import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/l10n/app_localizations_en.dart';
import 'package:tunhub/network/network_controller.dart';
import 'package:tunhub/onboarding/onboarding_route.dart';
import 'package:tunhub/network/sample_inventory_reader.dart';
import 'package:tunhub/vpn/inbounds_panel.dart';
import 'package:tunhub/vpn/reality_search_controller.dart';
import 'package:tunhub/vpn/reality_target_page.dart';
import 'package:tunhub/vpn/server_check_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime.utc(2026, 11, 28);

class Settings implements SettingsStore {
  final values = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => values[key];
  @override
  Future<void> writeSetting(String key, String value) async =>
      values[key] = value;
}

TlsProbeResult observe(TlsScanTarget t) {
  if (t.ip.bytes.last != 10) {
    return TlsProbeResult(target: t, reach: TlsReach.refused);
  }
  return TlsProbeResult(
    target: t,
    reach: TlsReach.ok,
    handshake: TlsHandshake.ok,
    tls: const Duration(milliseconds: 35),
    version: '1.3',
    alpn: 'h2',
    group: 'X25519MLKEM768',
    dns: t.sni.isEmpty ? TlsDnsCheck.notChecked : TlsDnsCheck.match,
    certificate: TlsCertificateInfo(
      names: const ['alpha.example'],
      namesTotal: 1,
      commonName: 'alpha.example',
      issuer: '=HYPERLINK("x")',
      notBefore: DateTime.utc(2026),
      notAfter: DateTime.utc(2027, 6),
      check: t.sni.isEmpty
          ? TlsCertificateCheck.chainOnly
          : TlsCertificateCheck.valid,
    ),
  );
}

final class World implements TlsScanTransport {
  int probes = 0;
  int batches = 0;

  /// Called before each batch answers, e.g. to stop the search at batch N.
  void Function(int batch)? onBatch;
  @override
  Future<TlsScanBatch> scan(
    List<TlsScanTarget> targets,
    CancellationToken cancellation, {
    TlsScanLimits limits = const TlsScanLimits(),
    bool resolve = true,
    String directInterface = '',
  }) async {
    onBatch?.call(++batches);
    if (cancellation.isCancelled) {
      return TlsScanBatch(status: TlsScanStatus.cancelled, code: 'cancelled');
    }
    probes += targets.length;
    return TlsScanBatch(
      status: TlsScanStatus.scanned,
      code: 'scanned',
      probes: [for (final t in targets) observe(t)],
    );
  }
}

/// The controller's clock: a check later than the cooldown after a search
/// from this device is judged on its own.
var controllerNow = now;

RealitySearchController controller(
  World world,
  Settings settings, {
  ProbeNetwork network = const ProbeNetwork('wifi-1', 'wifi'),
  Future<Map<String, dynamic>?> Function(String, String)? fromServer,
  Future<ConnectionCheck> Function(
    RealityTargetChoice,
    CancellationToken,
    void Function(int, [int?]),
    RealityCheckInbound?,
  )?
  connect,
  ServerCheckLog? log,
}) => RealitySearchController(
  serverId: 'server-1',
  store: settings,
  checkFromServer: fromServer,
  checkConnection: connect,
  log: log,
  clock: () => controllerNow,
  search: RealityTargetSearch(
    transport: world,
    network: () async => network,
    paces: {
      for (final p in RealitySearchPace.values)
        p: const RealitySearchPacing(
          pause: Duration.zero,
          jitter: Duration.zero,
        ),
    },
    clock: () => now,
  ),
);

/// Lets a search started from the page's start dialog run to its end: it
/// runs in the test's fake time, so time is pumped, not waited for.
Future<void> settle(WidgetTester tester, RealitySearchController c) async {
  await tester.pump();
  for (var i = 0; i < 1000 && c.running; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Widget app(
  Widget home, {
  Locale locale = const Locale('en'),
  AppSpotlightController? spotlight,
}) => MaterialApp(
  theme: AppTheme.create(Brightness.light),
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  // The guide's host above the navigator, as in the app.
  builder: spotlight == null
      ? null
      : (context, child) => AppSpotlight(
          controller: spotlight,
          motion: MotionPreference.off,
          child: child!,
        ),
  home: home,
);

void main() {
  setUp(() => controllerNow = now);
  group('controller', () {
    test('a finished search is saved and offered after a restart', () async {
      final settings = Settings(), world = World();
      final first = controller(world, settings);
      await first.ready;
      await first.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(first.state!.phase, RealitySearchPhase.done);
      expect(first.best!.target.key, '8.8.8.10|443|alpha.example');
      expect(realityChoice(first.best!), (
        target: 'alpha.example:443',
        sni: 'alpha.example',
      ));
      await Future<void>.delayed(Duration.zero);
      final again = controller(world, settings);
      await again.ready;
      expect(again.best!.target.key, first.best!.target.key);
      await again.checkNetwork();
      expect(again.otherNetwork, isFalse);
      final elsewhere = controller(
        world,
        settings,
        network: const ProbeNetwork('lte-2', 'cellular'),
      );
      await elsewhere.ready;
      await elsewhere.checkNetwork();
      expect(elsewhere.otherNetwork, isTrue);
      expect(elsewhere.resumable, isFalse);
    });

    test('an interrupted search continues at its pace without probing '
        'again', () async {
      final settings = Settings(), world = World();
      final first = controller(world, settings);
      world.onBatch = (n) {
        if (n == 4) first.stop();
      };
      await first.start(
        RealitySearchPlan.neighbors('8.8.8.37'),
        pace: RealitySearchPace.fast,
      );
      expect(first.state!.phase, RealitySearchPhase.cancelled);
      final done = first.state!.discoveries.length;
      expect(done, 3 * 8);
      world.onBatch = null;
      await Future<void>.delayed(Duration.zero);
      final probed = world.probes;
      final again = controller(world, settings);
      await again.ready;
      expect(again.resumable, isTrue);
      expect(again.pace, RealitySearchPace.fast);
      await again.resume();
      expect(again.state!.phase, RealitySearchPhase.done);
      expect(world.probes - probed, 253 - done + 1 + 1);
    });

    test('exports carry observations and keep spreadsheets inert', () async {
      final c = controller(World(), Settings());
      await c.start(RealitySearchPlan.explicit(['8.8.8.10']));
      final csv = c.exportCsv();
      expect(csv, contains('"8.8.8.10","443","alpha.example","criteria"'));
      expect(csv, contains('"\'=HYPERLINK(""x"")"'));
      final json = jsonDecode(c.exportJson()) as Map<String, dynamic>;
      expect((json['candidates'] as List).single['level'], 'criteria');
      expect(json.keys, isNot(contains('checkpoint')));
    });
  });

  group('server check', () {
    test('the best pairs are checked by the server after a search', () async {
      final settings = Settings(), calls = <(String, String)>[];
      final c = controller(
        World(),
        settings,
        fromServer: (target, sni) async {
          calls.add((target, sni));
          return {'feasible': true, 'latencyMs': 18};
        },
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(calls, [('alpha.example:443', 'alpha.example')]);
      expect(c.best!.level, RealityLevel.serverChecked);
      expect(c.best!.fromServer!.latency, const Duration(milliseconds: 18));
      expect(c.serverUnavailable, isFalse);
      expect(c.exportCsv(), contains('"18"'));
      await Future<void>.delayed(Duration.zero);
      final again = controller(World(), settings);
      await again.ready;
      expect(again.best!.level, RealityLevel.serverChecked);
    });

    test('an unreachable panel is stated and nothing is recorded', () async {
      var calls = 0;
      final c = controller(
        World(),
        Settings(),
        fromServer: (_, _) async {
          calls++;
          return null;
        },
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(calls, 1);
      expect(c.serverUnavailable, isTrue);
      expect(c.best!.level, RealityLevel.criteria);
    });

    // RU 2026-12-01: the finalist checks kept the runner busy while the
    // chosen target was saved; on a clean server the inbound never left.
    const three = ['8.8.8.10', '8.8.9.10', '8.8.10.10'];
    test(
      'a chosen target ends the finalist checks after the one in flight',
      () async {
        final calls = <String>[];
        final gate = Completer<Map<String, dynamic>?>();
        final c = controller(
          World(),
          Settings(),
          fromServer: (target, _) {
            calls.add(target);
            return calls.length == 1 ? gate.future : Future.value(null);
          },
        );
        final search = c.start(RealitySearchPlan.explicit(three));
        while (calls.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(c.recommended, hasLength(3));
        c.cancelFinalists();
        // The runner was taken by the form's check: no answer, but that says
        // nothing about the server.
        gate.complete(null);
        await search;
        expect(calls, hasLength(1));
        expect(c.serverUnavailable, isFalse);
        expect(c.checking, isEmpty);
      },
    );

    test('an answer that comes after the cancel is kept', () async {
      final gate = Completer<Map<String, dynamic>?>();
      var calls = 0;
      final c = controller(
        World(),
        Settings(),
        fromServer: (_, _) {
          calls++;
          return gate.future;
        },
      );
      final search = c.start(RealitySearchPlan.explicit(three));
      while (calls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      c.cancelFinalists();
      gate.complete({'feasible': true, 'latencyMs': 20});
      await search;
      expect(calls, 1);
      expect(c.best!.level, RealityLevel.serverChecked);
      // A check the person asks for still runs.
      await c.checkOnServer(c.recommended[1]);
      expect(calls, 2);
    });

    test(
      'a search that ends after the page closed checks no finalists',
      () async {
        var calls = 0;
        final world = World();
        final c = controller(
          world,
          Settings(),
          fromServer: (_, _) async {
            calls++;
            return {'feasible': true};
          },
        );
        world.onBatch = (n) {
          if (n == 2) c.cancelFinalists();
        };
        await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
        expect(c.state!.phase, RealitySearchPhase.done);
        expect(calls, 0);
        // A new search is the person's own again.
        world.onBatch = null;
        await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
        expect(calls, 1);
      },
    );

    test(
      'a page opened again during the search checks its finalists',
      () async {
        var calls = 0;
        final world = World();
        final c = controller(
          world,
          Settings(),
          fromServer: (_, _) async {
            calls++;
            return {'feasible': true};
          },
        );
        world.onBatch = (n) {
          if (n == 2) c.cancelFinalists();
          if (n == 3) c.allowFinalists();
        };
        await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
        expect(calls, 1);
      },
    );

    test('a resumed search checks its finalists', () async {
      var calls = 0;
      final world = World();
      final c = controller(
        world,
        Settings(),
        fromServer: (_, _) async {
          calls++;
          return {'feasible': true};
        },
      );
      world.onBatch = (n) {
        if (n == 4) {
          c.cancelFinalists();
          c.stop();
        }
      };
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(c.resumable, isTrue);
      world.onBatch = null;
      await c.resume();
      expect(c.state!.phase, RealitySearchPhase.done);
      expect(calls, 1);
    });

    test('a pair the server rejects is no longer recommended', () async {
      final c = controller(
        World(),
        Settings(),
        fromServer: (_, _) async => {'feasible': false, 'latencyMs': 30},
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(c.best, isNull);
      expect(
        c.candidates.single.reasons,
        contains(RealityReason.serverRejected),
      );
    });
  });

  group('connection check', () {
    ConnectionCheck check(ConnectionCheckStatus status, String code) =>
        ConnectionCheck(
          status: status,
          code: code,
          at: now,
          networkIdentity: 'wifi-1',
        );

    test('a working connection is the highest level and is saved', () async {
      final settings = Settings(), asked = <RealityTargetChoice>[];
      final c = controller(
        World(),
        settings,
        connect: (choice, _, _, _) async {
          asked.add(choice);
          return check(ConnectionCheckStatus.working, 'connected');
        },
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(asked, isEmpty, reason: 'only on request');
      await c.checkWithMihomo(c.best!);
      expect(asked, [(target: 'alpha.example:443', sni: 'alpha.example')]);
      expect(c.best!.level, RealityLevel.mihomoChecked);
      expect(c.best!.reasons, contains(RealityReason.mihomoWorking));
      await Future<void>.delayed(Duration.zero);
      final again = controller(World(), settings);
      await again.ready;
      expect(again.best!.level, RealityLevel.mihomoChecked);
    });

    for (final (status, code, recommended) in [
      (ConnectionCheckStatus.failed, 'connection_failed', false),
      (ConnectionCheckStatus.networkProblem, 'control_failed', true),
    ]) {
      test(
        '$code keeps the candidate ${recommended ? 'recommended' : 'out'}',
        () async {
          final c = controller(
            World(),
            Settings(),
            connect: (_, _, _, _) async => check(status, code),
          );
          await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
          controllerNow = now.add(realitySearchCooldown);
          await c.checkWithMihomo(c.best!);
          expect(c.best != null, recommended);
          expect(c.candidates.single.fromMihomo!.code, code);
        },
      );
    }

    test('a high port keeps the transport and names no port or inbound', () {
      const stream = {'transport': 'xhttp', 'path': '/p'};
      const inbound = RealityCheckInbound(
        port: 443,
        stream: stream,
        resource: 'r',
        lends: true,
      );
      final high = inbound.at(RealityCheckPort.high);
      expect(
        (high.port, high.resource, high.lends, high.stream),
        (null, '', false, stream),
      );
      expect(identical(inbound.at(RealityCheckPort.inbound), inbound), isTrue);
      // Without a port the inbound's place is a high one too.
      const portless = RealityCheckInbound(stream: stream, resource: 'r');
      expect(portless.at(RealityCheckPort.inbound).resource, '');
    });

    test('the form port goes to the check; ports and step are saved', () async {
      final settings = Settings(), ports = <int?>[];
      final c = controller(
        World(),
        settings,
        connect: (_, _, onStage, inbound) async {
          ports.add(inbound?.port);
          onStage(0);
          onStage(1, 34567);
          onStage(2);
          return ConnectionCheck(
            status: ConnectionCheckStatus.failed,
            code: 'connection_failed',
            at: now,
            traffic: const CoreTrafficCheck(
              status: CoreTrafficStatus.failed,
              code: 'connection_failed',
              failure: 'reality_auth',
              endpoint: 'reachable',
            ),
          );
        },
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      controllerNow = now.add(realitySearchCooldown);
      final key = c.best!.target.key;
      await c.checkWithMihomo(
        c.best!,
        inbound: const RealityCheckInbound(port: 443),
      );
      expect(ports, [443]);
      await Future<void>.delayed(Duration.zero);
      final again = controller(World(), settings);
      await again.ready;
      final saved = again.candidates
          .firstWhere((x) => x.target.key == key)
          .fromMihomo!;
      expect(saved.status, RealityMihomoStatus.failed);
      expect(saved.step, ConnectionCheckStep.handshake);
      expect(saved.failure, 'reality_auth');
      expect((saved.port, saved.formPort), (34567, 443));
    });

    test('a failure right after a search from here is a likely limit, '
        'not a rejection', () async {
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, _, _) async =>
            check(ConnectionCheckStatus.failed, 'connection_failed'),
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(c.cooldownUntil, now.add(realitySearchCooldown));
      final key = c.best!.target.key;
      await c.checkWithMihomo(c.best!);
      expect(c.outcomes[key], RealityConnectOutcome.blocked);
      expect(c.best, isNotNull);
      expect(c.candidates.first.fromMihomo!.code, realityCooldownCode);
    });

    /// A failed check from [network] that reached the traffic step.
    ConnectionCheck failed(String failure, {String network = 'wifi-1'}) =>
        ConnectionCheck(
          status: ConnectionCheckStatus.failed,
          code: 'connection_failed',
          at: now,
          networkIdentity: network,
          traffic: CoreTrafficCheck(
            status: CoreTrafficStatus.failed,
            code: 'connection_failed',
            failure: failure,
            endpoint: 'reachable',
          ),
        );

    /// A log on the controller's clock; [connect] below notes its checks
    /// there, as ConnectionChecks does for the app.
    ServerCheckLog log() => ServerCheckLog(null, clock: () => controllerNow);

    for (final (name, earlier, last, expected) in [
      (
        'a failure after one other check from here is a rejection',
        1,
        failed('eof'),
        RealityConnectOutcome.fails,
      ),
      (
        'a failure as the third check within minutes is a likely limit',
        2,
        failed('eof'),
        RealityConnectOutcome.blocked,
      ),
      (
        'such a series from another network does not count',
        2,
        failed('eof', network: 'lte-2'),
        RealityConnectOutcome.fails,
      ),
      (
        'a REALITY authentication failure is a rejection in it too',
        2,
        failed('reality_auth'),
        RealityConnectOutcome.fails,
      ),
    ]) {
      test(name, () async {
        final checks = log();
        final results = [
          for (var i = 0; i < earlier; i++)
            check(ConnectionCheckStatus.working, 'connected'),
          last,
        ];
        final c = controller(
          World(),
          Settings(),
          log: checks,
          connect: (_, _, onStage, _) async {
            onStage(1, 34567);
            onStage(2);
            final result = results.removeAt(0);
            checks.note(
              'server-1',
              result.networkIdentity,
              limited: result.looksLimited,
            );
            return result;
          },
        );
        await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
        // The search's own cooldown is over.
        controllerNow = now.add(realitySearchCooldown);
        final key = c.best!.target.key;
        for (var i = 0; i < earlier; i++) {
          await c.checkWithMihomo(c.candidates.first);
          expect(c.outcomes[key], RealityConnectOutcome.works);
          // One working check opens no window.
          expect(checks.windowUntil('server-1', 'wifi-1'), isNull);
          controllerNow = controllerNow.add(RealitySearchController.checkPause);
        }
        await c.checkWithMihomo(c.candidates.first);
        expect(c.outcomes[key], expected);
      });
    }

    test('the next check waits for the pause after the last one', () async {
      final checks = log();
      var asked = 0;
      final c = controller(
        World(),
        Settings(),
        log: checks,
        connect: (_, _, onStage, _) async {
          asked++;
          onStage(1, 34567);
          onStage(2);
          checks.note('server-1', 'wifi-1');
          return check(ConnectionCheckStatus.working, 'connected');
        },
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(c.nextCheckAt, isNull);
      await c.checkWithMihomo(c.best!);
      expect(asked, 1);
      expect(
        c.nextCheckAt,
        controllerNow.add(RealitySearchController.checkPause),
      );
      controllerNow = controllerNow.add(const Duration(seconds: 59));
      await c.checkWithMihomo(c.best!);
      expect(asked, 1, reason: 'not before the pause is over');
      controllerNow = controllerNow.add(const Duration(seconds: 1));
      expect(c.nextCheckAt, isNull);
      await c.checkWithMihomo(c.best!);
      expect(asked, 2);
    });

    test('UDP alone silent right after a search is a working pair with a '
        'warning, not a limit', () async {
      final settings = Settings();
      final c = controller(
        World(),
        settings,
        connect: (_, _, onStage, _) async {
          onStage(1, 34567);
          onStage(2);
          return ConnectionCheck(
            status: ConnectionCheckStatus.failed,
            code: 'connection_failed',
            at: now,
            networkIdentity: 'wifi-1',
            traffic: const CoreTrafficCheck(
              status: CoreTrafficStatus.failed,
              code: 'connection_failed',
              tcp: true,
              udpTested: true,
              failure: 'udp',
            ),
          );
        },
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      expect(c.cooldownUntil, isNotNull);
      final key = c.best!.target.key;
      await c.checkWithMihomo(c.best!);
      expect(c.outcomes[key], RealityConnectOutcome.works);
      await Future<void>.delayed(Duration.zero);
      final again = controller(World(), settings);
      await again.ready;
      final saved = again.candidates
          .firstWhere((x) => x.target.key == key)
          .fromMihomo!;
      expect(saved.status, RealityMihomoStatus.working);
      expect(saved.step, ConnectionCheckStep.udp);
      expect(saved.failure, 'udp');
    });

    test('a first check that fails like a limit is not a rejection', () async {
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, _, _) async => failed('timeout'),
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      controllerNow = now.add(realitySearchCooldown);
      final key = c.best!.target.key;
      await c.checkWithMihomo(c.best!);
      expect(c.outcomes[key], RealityConnectOutcome.blocked);
      expect(c.best, isNotNull);
    });

    test('an unconfirmed cleanup is shown, not saved as a result', () async {
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, _, _) async =>
            check(ConnectionCheckStatus.notTested, 'cleanup_pending'),
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      final key = c.best!.target.key;
      await c.checkWithMihomo(c.best!);
      expect(c.best!.fromMihomo, isNull);
      expect(c.outcomes[key], RealityConnectOutcome.cleanupPending);
    });

    test('a cancelled check records nothing', () async {
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, _, _) async =>
            check(ConnectionCheckStatus.cancelled, 'cancelled'),
      );
      await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
      await c.checkWithMihomo(c.best!);
      expect(c.best!.fromMihomo, isNull);
    });
  });

  group('page', () {
    RealityTargetChoice? chosen;
    Future<void> open(
      WidgetTester tester,
      RealitySearchController c, {
      String server = '8.8.8.37',
      Locale locale = const Locale('en'),
      RealityCheckInbound? inbound,
      AppSpotlightController? spotlight,
    }) async {
      chosen = null;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => chosen = await showRealityTargetSearch(
                  context,
                  controller: c,
                  serverAddress: server,
                  motion: MotionPreference.off,
                  inbound: inbound,
                ),
                child: const Text('open'),
              ),
            ),
          ),
          locale: locale,
          spotlight: spotlight,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('the guide sees the How to search dialog over the page', (
      tester,
    ) async {
      final spotlight = AppSpotlightController();
      addTearDown(spotlight.dispose);
      final c = controller(World(), Settings());
      await open(tester, c, spotlight: spotlight);
      final start = find.byKey(const ValueKey('reality-search-start'));
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      expect(spotlight.shows(GuideTargets.realityStart), isTrue);
      await tester.tap(start);
      await tester.pumpAndSettle();
      // The page under the dialog is not on the current route.
      expect(spotlight.shows(GuideTargets.realityStart), isFalse);
      expect(spotlight.shows(GuideTargets.realityHow), isTrue);
      expect(spotlight.shows(GuideTargets.realityHowStart), isTrue);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(spotlight.shows(GuideTargets.realityHowStart), isFalse);
      expect(spotlight.shows(GuideTargets.realityStart), isTrue);
      expect(c.running, isFalse);
    });

    for (final width in [390.0, 700.0, 1000.0, 1400.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('finds and uses a target at $width dp, text ×$scale', (
          tester,
        ) async {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final c = controller(World(), Settings());
          await open(tester, c);
          expect(find.text('Server neighbours'), findsOneWidget);
          expect(find.textContaining('61 addresses'), findsOneWidget);
          final list = find.byType(Scrollable).first;
          final start = find.byKey(const ValueKey('reality-search-start'));
          await tester.scrollUntilVisible(start, 100, scrollable: list);
          await tester.ensureVisible(start);
          await tester.pumpAndSettle();
          await tester.tap(start);
          await tester.pumpAndSettle();
          // The pace is asked for; gently is chosen already.
          final go = find.byKey(const ValueKey('reality-pace-start'));
          await tester.ensureVisible(go);
          await tester.pumpAndSettle();
          // The search starts after the dialog, in the test's fake time.
          await tester.tap(go);
          await settle(tester, c);
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Search finished'),
            100,
            scrollable: list,
          );
          expect(find.text('Search finished'), findsOneWidget);
          // Details of the best candidate sit beside the list when wide.
          expect(
            find.text('Why'),
            width >= AppLayout.expanded ? findsOneWidget : findsNothing,
          );
          final use = find.byKey(
            const ValueKey('reality-use-8.8.8.10|443|alpha.example'),
          );
          await tester.scrollUntilVisible(use, 100, scrollable: list);
          expect(find.text('Recommended'), findsOneWidget);
          await tester.pumpAndSettle();
          await tester.tap(use);
          await tester.pumpAndSettle();
          expect(find.byType(RealityTargetPage), findsNothing);
          expect(chosen, (target: 'alpha.example:443', sni: 'alpha.example'));
        });
      }
    }

    testWidgets('neighbours start at the /26 and offer only the /24 besides', (
      tester,
    ) async {
      final c = controller(World(), Settings());
      await open(tester, c, server: '8.8.8.100');
      expect(find.textContaining('8.8.8.64/26'), findsOneWidget);
      expect(find.textContaining('61 addresses'), findsOneWidget);
      await tester.tap(find.text('Change'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('/26, up to 62 addresses'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/22'), findsNothing);
      expect(find.textContaining('/23'), findsNothing);
      expect(find.textContaining('/25'), findsNothing);
      await tester.tap(find.text('/24, up to 254 addresses'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.textContaining('8.8.8.0/24'), findsOneWidget);
      expect(find.textContaining('253 addresses'), findsOneWidget);
    });

    testWidgets('a search asks for its pace until the choice is remembered', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = Settings();
      final c = controller(World(), settings);
      await open(tester, c, server: '8.8.8.100');
      final en = AppLocalizationsEn();
      final start = find.byKey(const ValueKey('reality-search-start'));
      Future<void> run(Finder tap) async {
        await tester.tap(tap);
        await settle(tester, c);
      }

      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(find.text(en.realitySearchPace), findsOneWidget);
      expect(find.text(en.realitySearchFastCaution), findsOneWidget);
      // Each pace shows its own time (the test paces have no pauses).
      expect(find.textContaining(RegExp(r'^about \d+ s$')), findsNWidgets(2));
      // Cancelled, the dialog starts nothing.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.state, isNull);

      await tester.tap(start);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reality-pace-fast')));
      await tester.tap(find.byKey(const ValueKey('reality-pace-remember')));
      await tester.pumpAndSettle();
      await run(find.byKey(const ValueKey('reality-pace-start')));
      await tester.pumpAndSettle();
      expect(c.pace, RealitySearchPace.fast);
      expect(c.rememberedPace, RealitySearchPace.fast);
      expect(c.state!.phase, RealitySearchPhase.done);
      // The source card names the remembered pace.
      expect(find.textContaining(' · Fast · about '), findsOneWidget);

      // Remembered: the next search starts at once.
      await run(start);
      await tester.pumpAndSettle();
      expect(find.text(en.realitySearchPace), findsNothing);
      expect(c.state!.phase, RealitySearchPhase.done);

      // Where to search changes it back to asking, also after a restart.
      await tester.tap(find.text('Change'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reality-search-pace')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.realitySearchPaceAsk));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(c.rememberedPace, isNull);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      final again = controller(World(), settings);
      await tester.runAsync(() => again.ready);
      expect(again.rememberedPace, isNull);
    });

    test('a remembered pace holds for every server of the device', () async {
      final settings = Settings();
      final c = controller(World(), settings);
      await c.ready;
      await c.rememberPace(RealitySearchPace.gentle);
      final other = RealitySearchController(
        serverId: 'server-2',
        store: settings,
        search: c.search,
      );
      await other.ready;
      expect(other.rememberedPace, RealitySearchPace.gentle);
    });

    testWidgets('closing the page ends the finalist checks', (tester) async {
      final calls = <String>[];
      final gate = Completer<Map<String, dynamic>?>();
      final c = controller(
        World(),
        Settings(),
        fromServer: (target, _) {
          calls.add(target);
          return gate.future;
        },
      );
      await open(tester, c);
      late Future<void> search;
      await tester.runAsync(() async {
        search = c.start(
          RealitySearchPlan.explicit(['8.8.8.10', '8.8.9.10', '8.8.10.10']),
        );
        while (calls.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(RealityTargetPage), findsNothing);
      expect(chosen, isNull);
      await tester.runAsync(() async {
        gate.complete(null);
        await search;
      });
      expect(calls, hasLength(1));
      expect(c.serverUnavailable, isFalse);
    });

    testWidgets('using a target ends the finalist checks', (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final calls = <String>[];
      final gate = Completer<Map<String, dynamic>?>();
      final c = controller(
        World(),
        Settings(),
        fromServer: (target, _) {
          calls.add(target);
          return gate.future;
        },
      );
      await open(tester, c);
      late Future<void> search;
      await tester.runAsync(() async {
        search = c.start(
          RealitySearchPlan.explicit(['8.8.8.10', '8.8.9.10', '8.8.10.10']),
        );
        while (calls.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await tester.pump();
      final key = c.recommended.last.target.key;
      final use = find.byKey(ValueKey('reality-use-$key'));
      await tester.scrollUntilVisible(
        use,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.tap(use);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(chosen, isNotNull);
      await tester.runAsync(() async {
        gate.complete(null);
        await search;
      });
      expect(calls, hasLength(1));
      expect(c.serverUnavailable, isFalse);
    });

    testWidgets('a phone opens candidate details in a sheet', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = controller(World(), Settings());
      await tester.runAsync(() async {
        await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
        controllerNow = now.add(realitySearchCooldown);
        await open(tester, c);
      });
      await tester.tap(find.text('alpha.example').first);
      await tester.pumpAndSettle();
      expect(find.text('Why'), findsOneWidget);
      expect(find.text('alpha.example:443'), findsOneWidget);
      expect(find.text('TLS 1.3'), findsOneWidget);
      expect(find.text('8.8.8.10:443'), findsNothing);
      final more = find.text('More details');
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.text('8.8.8.10:443'), findsOneWidget);
      // The last line stays clear of the block's rounded clip.
      final tile = find.ancestor(
        of: more,
        matching: find.byType(AppExpansionTile),
      );
      final texts = find.descendant(of: tile, matching: find.byType(RichText));
      final bottom = [
        for (var i = 0; i < texts.evaluate().length; i++)
          tester.getRect(texts.at(i)).bottom,
      ].reduce((a, b) => a > b ? a : b);
      expect(tester.getBottomLeft(tile).dy - bottom, greaterThanOrEqualTo(16));
    });

    testWidgets('a server-checked pair shows its time; others can be checked', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const answer = <String, dynamic>{'feasible': true, 'latencyMs': 18};
      Map<String, dynamic>? reply;
      final c = controller(
        World(),
        Settings(),
        fromServer: (_, _) async => reply,
      );
      await tester.runAsync(
        () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
      );
      controllerNow = now.add(realitySearchCooldown);
      expect(c.serverUnavailable, isTrue);
      await open(tester, c);
      expect(
        find.textContaining('server check is unavailable'),
        findsOneWidget,
      );
      reply = answer;
      final check = find.byKey(
        const ValueKey('reality-server-8.8.8.10|443|alpha.example'),
      );
      await tester.scrollUntilVisible(
        check,
        100,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(find.text('From the server: 18 ms'), findsOneWidget);
      expect(find.textContaining('server check is unavailable'), findsNothing);
    });

    testWidgets('the connection is checked from the details', (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, _, _) async => ConnectionCheck(
          status: ConnectionCheckStatus.working,
          code: 'connected',
          at: now,
        ),
      );
      await tester.runAsync(
        () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
      );
      controllerNow = now.add(realitySearchCooldown);
      await open(tester, c);
      final connect = find.byKey(
        const ValueKey('reality-connect-8.8.8.10|443|alpha.example'),
      );
      await tester.scrollUntilVisible(
        connect,
        100,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.textContaining('temporary inbound'), findsOneWidget);
      await tester.tap(connect);
      await tester.pumpAndSettle();
      expect(find.text('Connection works'), findsOneWidget);
    });

    for (final width in [390.0, 1000.0]) {
      testWidgets('the next check waits out its pause with a countdown, '
          'width $width', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final checks = ServerCheckLog(null, clock: () => controllerNow);
        final c = controller(
          World(),
          Settings(),
          log: checks,
          connect: (_, _, _, _) async {
            checks.note('server-1', 'wifi-1');
            return ConnectionCheck(
              status: ConnectionCheckStatus.working,
              code: 'connected',
              at: now,
            );
          },
        );
        await tester.runAsync(
          () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
        );
        controllerNow = now.add(realitySearchCooldown);
        await open(tester, c);
        const key = '8.8.8.10|443|alpha.example';
        if (width < 600) {
          // A narrow page shows the pair's details in a sheet.
          await tester.tap(find.text('alpha.example').first);
          await tester.pumpAndSettle();
        }
        final connect = find.byKey(const ValueKey('reality-connect-$key'));
        await tester.scrollUntilVisible(
          connect,
          100,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(connect);
        await tester.pump();
        await tester.pump();
        final l = AppLocalizationsEn();
        final again = find.widgetWithText(
          OutlinedButton,
          l.realityConnectAgain,
        );
        expect(tester.widget<OutlinedButton>(again).onPressed, isNull);
        expect(find.text(l.realitySearchConnectWait(60)), findsOneWidget);
        controllerNow = controllerNow.add(const Duration(seconds: 20));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(l.realitySearchConnectWait(40)), findsOneWidget);
        controllerNow = controllerNow.add(const Duration(seconds: 40));
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.byKey(const ValueKey('reality-connect-wait-$key')),
          findsNothing,
        );
        expect(tester.widget<OutlinedButton>(again).onPressed, isNotNull);
      });
    }

    for (final (probed, place, text) in [
      (
        34567,
        RealityCheckPort.inbound,
        'Checked on port 34567: port 443 is taken',
      ),
      (
        443,
        RealityCheckPort.inbound,
        'Checked on port 443, the port of this inbound.',
      ),
      (34567, RealityCheckPort.high, 'Checked on high port 34567.'),
    ]) {
      testWidgets('the details say where the check ran: $probed $place', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final c = controller(
          World(),
          Settings(),
          connect: (_, _, onStage, _) async {
            onStage(1, probed);
            onStage(2);
            return ConnectionCheck(
              status: ConnectionCheckStatus.failed,
              code: 'endpoint_unreachable',
              at: now,
              traffic: const CoreTrafficCheck(
                status: CoreTrafficStatus.failed,
                code: 'connection_failed',
                failure: 'timeout',
                endpoint: 'timeout',
              ),
            );
          },
        );
        await tester.runAsync(
          () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
        );
        controllerNow = now.add(realitySearchCooldown);
        await open(tester, c, inbound: const RealityCheckInbound(port: 443));
        await tester.tap(find.text('alpha.example').first);
        await tester.pumpAndSettle();
        final connect = find.byKey(
          const ValueKey('reality-connect-8.8.8.10|443|alpha.example'),
        );
        await tester.ensureVisible(connect);
        await tester.tap(connect);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey('app-choice-$place')));
        await tester.pumpAndSettle();
        expect(find.textContaining(text), findsOneWidget);
        expect(
          find.textContaining('Stopped at the server address'),
          findsOneWidget,
        );
      });
    }

    for (final lends in [false, true]) {
      testWidgets('the person chooses where to check, lends: $lends', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final asked = <RealityCheckInbound?>[];
        final c = controller(
          World(),
          Settings(),
          connect: (_, _, onStage, inbound) async {
            asked.add(inbound);
            return ConnectionCheck(
              status: ConnectionCheckStatus.working,
              code: 'connected',
              at: now,
            );
          },
        );
        await tester.runAsync(
          () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
        );
        controllerNow = now.add(realitySearchCooldown);
        const stream = {
          'transport': 'xhttp',
          'path': '/p',
          'host': '',
          'mode': 'auto',
        };
        await open(
          tester,
          c,
          inbound: RealityCheckInbound(
            port: 443,
            stream: stream,
            resource: 'a' * 32,
            lends: lends,
          ),
        );
        await tester.tap(find.text('alpha.example').first);
        await tester.pumpAndSettle();
        final connect = find.byKey(
          const ValueKey('reality-connect-8.8.8.10|443|alpha.example'),
        );
        await tester.ensureVisible(connect);
        await tester.tap(connect);
        await tester.pumpAndSettle();
        expect(find.text('Where to check the connection'), findsOneWidget);
        expect(find.text("On the inbound's port (443)"), findsOneWidget);
        expect(
          find.textContaining('drop for about half a minute'),
          lends ? findsOneWidget : findsNothing,
        );
        // Dismissed: nothing runs.
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(asked, isEmpty);
        await tester.tap(connect);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('app-choice-RealityCheckPort.inbound')),
        );
        await tester.pumpAndSettle();
        expect(
          (asked.last?.port, asked.last?.resource, asked.last?.stream),
          (443, 'a' * 32, stream),
        );
        expect(c.place, RealityCheckPort.inbound);
      });
    }

    testWidgets('the sheet shows the steps and keeps the result in place', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final traffic = Completer<void>();
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, onStage, _) async {
          onStage(0);
          onStage(1);
          await traffic.future;
          onStage(2);
          return ConnectionCheck(
            status: ConnectionCheckStatus.working,
            code: 'connected',
            at: now,
          );
        },
      );
      await tester.runAsync(
        () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
      );
      controllerNow = now.add(realitySearchCooldown);
      await open(tester, c);
      await tester.tap(find.text('alpha.example').first);
      await tester.pumpAndSettle();
      final connect = find.byKey(
        const ValueKey('reality-connect-8.8.8.10|443|alpha.example'),
      );
      await tester.ensureVisible(connect);
      await tester.tap(connect);
      await tester.pump();
      expect(find.text('Temporary connection created'), findsOneWidget);
      expect(find.text('Downloading 100 KB…'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      traffic.complete();
      await tester.pumpAndSettle();
      // Still the sheet: the result replaced the button where it was pressed.
      expect(find.text('Why'), findsOneWidget);
      expect(find.text('The connection works'), findsOneWidget);
      expect(find.text('Check again'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a cancel stops the check and says the inbound is gone', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = controller(
        World(),
        Settings(),
        connect: (_, token, onStage, _) async {
          onStage(0);
          onStage(1);
          try {
            await token.bind(Completer<void>().future);
          } catch (_) {
            // Cancelled: the lease is still ended below.
          }
          onStage(2);
          return ConnectionCheck(
            status: ConnectionCheckStatus.cancelled,
            code: 'cancelled',
            at: now,
          );
        },
      );
      await tester.runAsync(
        () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
      );
      controllerNow = now.add(realitySearchCooldown);
      await open(tester, c);
      final connect = find.byKey(
        const ValueKey('reality-connect-8.8.8.10|443|alpha.example'),
      );
      await tester.scrollUntilVisible(
        connect,
        100,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(connect);
      await tester.pump();
      // The grown block scrolls itself into view.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(
        find.byKey(
          const ValueKey('reality-connect-cancel-8.8.8.10|443|alpha.example'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Check cancelled'), findsOneWidget);
      expect(c.best!.fromMihomo, isNull);
    });

    testWidgets('a failed connection is marked and can still be used', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, _, _) async => ConnectionCheck(
          status: ConnectionCheckStatus.failed,
          code: 'connection_failed',
          at: now,
        ),
      );
      await tester.runAsync(() async {
        await c.start(RealitySearchPlan.neighbors('8.8.8.37'));
        controllerNow = now.add(realitySearchCooldown);
        await c.checkWithMihomo(c.best!);
      });
      await open(tester, c);
      await tester.tap(find.text('alpha.example').first);
      await tester.pumpAndSettle();
      expect(find.text('Does not work'), findsOneWidget);
      expect(find.text('The connection does not work'), findsOneWidget);
      final anyway = find.widgetWithText(FilledButton, 'Use anyway');
      await tester.scrollUntilVisible(
        anyway,
        100,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(anyway);
      await tester.pumpAndSettle();
      await tester.tap(anyway);
      await tester.pumpAndSettle();
      expect(chosen, (target: 'alpha.example:443', sni: 'alpha.example'));
    });

    testWidgets('a check that ends after the sheet closed is announced', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final traffic = Completer<void>();
      final c = controller(
        World(),
        Settings(),
        connect: (_, _, onStage, _) async {
          onStage(1);
          await traffic.future;
          return ConnectionCheck(
            status: ConnectionCheckStatus.working,
            code: 'connected',
            at: now,
          );
        },
      );
      await tester.runAsync(
        () => c.start(RealitySearchPlan.neighbors('8.8.8.37')),
      );
      controllerNow = now.add(realitySearchCooldown);
      await open(tester, c);
      await tester.tap(find.text('alpha.example').first);
      await tester.pumpAndSettle();
      final connect = find.byKey(
        const ValueKey('reality-connect-8.8.8.10|443|alpha.example'),
      );
      await tester.ensureVisible(connect);
      await tester.tap(connect);
      await tester.pump();
      // Back closes the sheet; the check goes on.
      await tester.binding.handlePopRoute();
      // The running check keeps its indicator moving: no settle here.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Why'), findsNothing);
      traffic.complete();
      await tester.pumpAndSettle();
      expect(find.text('alpha.example: the connection works'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Use'), findsOneWidget);
    });

    testWidgets('before the name check the count to check is shown, not 0', (
      tester,
    ) async {
      final c = controller(World(), Settings());
      final plan = RealitySearchPlan.neighbors('8.8.8.37');
      final s = RealitySearchState(plan, 'net', now)
        ..phase = RealitySearchPhase.cancelled;
      for (final ip in plan.addresses) {
        final p = observe(TlsScanTarget(ip.canonical, 443));
        s.discoveries[p.target.ip] = p;
      }
      c.state = s;
      await open(tester, c);
      expect(find.text('TLS found: 1, to check by name: 1'), findsOneWidget);
      expect(find.textContaining('suitable: 0'), findsNothing);
    });

    testWidgets('without a server address only own addresses are offered', (
      tester,
    ) async {
      final c = controller(World(), Settings());
      await tester.runAsync(() => open(tester, c, server: ''));
      expect(find.textContaining('public IPv4 is unknown'), findsOneWidget);
      expect(find.text('Own addresses'), findsOneWidget);
      final start = tester.widget<FilledButton>(
        find.byKey(const ValueKey('reality-search-start')),
      );
      expect(start.onPressed, isNull);
    });

    testWidgets('a VPN that could not be bypassed is stated', (tester) async {
      final c = controller(
        World(),
        Settings(),
        network: const ProbeNetwork('wifi-1', 'wifi', vpn: true),
      );
      await tester.runAsync(() async {
        await c.start(RealitySearchPlan.explicit(['8.8.8.10']));
        controllerNow = now.add(realitySearchCooldown);
        await open(tester, c, locale: const Locale('ru'));
      });
      expect(find.textContaining('включён VPN'), findsOneWidget);
    });
  });

  test('generated XHTTP paths look like site resources and differ', () {
    final paths = {for (var i = 0; i < 50; i++) newXhttpPath()};
    expect(paths.length, 50);
    for (final p in paths) {
      expect(p, matches(RegExp(r'^/[a-z0-9]+/[a-z0-9]{10}$')));
    }
    expect(isDefaultXhttpPath('/'), isTrue);
    expect(isDefaultXhttpPath(' '), isTrue);
    expect(isDefaultXhttpPath('/mine'), isFalse);
  });

  testWidgets('a chosen pair fills the form and is checked at once', (
    tester,
  ) async {
    final scanned = <(String, String)>[];
    final network = NetworkController(reader: const SampleInventoryReader());
    await tester.pumpWidget(
      app(
        Scaffold(
          body: InboundForm(
            serverId: 'server-1',
            network: network,
            motion: MotionPreference.off,
            findTarget: (_, _) async =>
                (target: 'beta.example:443', sni: 'beta.example'),
            scanReality: (target, sni) async {
              scanned.add((target, sni));
              return {'feasible': true, 'tlsVersion': '1.3'};
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    TextField field(String key) => tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey('vpn-inbound-$key')),
        matching: find.byType(TextField),
        matchRoot: true,
      ),
    );
    final findButton = find.byKey(const ValueKey('vpn-reality-find'));
    await tester.ensureVisible(findButton);
    await tester.tap(findButton);
    await tester.pumpAndSettle();
    expect(field('target').controller!.text, 'beta.example:443');
    expect(field('sni').controller!.text, 'beta.example');
    expect(scanned, [('beta.example:443', 'beta.example')]);
    expect(find.text('Check'), findsOneWidget);
  });

  testWidgets('saving waits for the check of a chosen target', (tester) async {
    // RU 2026-12-01: "Save" during the check sent the inbound while the
    // runner was busy; on a clean server it was never sent.
    final gate = Completer<Map<String, dynamic>?>();
    final network = NetworkController(reader: const SampleInventoryReader());
    VlessInbound? saved;
    var closed = false;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                saved = await showDialog<VlessInbound>(
                  context: context,
                  builder: (_) => InboundForm(
                    serverId: 'server-1',
                    network: network,
                    motion: MotionPreference.off,
                    inbound: VlessInbound(
                      serverId: 'server-1',
                      spec: {
                        ...VlessInbound.defaults(),
                        'id': '1' * 32,
                        'endpoint': '203.0.113.1',
                        'sni': 'alpha.example',
                        'target': 'alpha.example:443',
                      },
                    ),
                    findTarget: (_, _) async =>
                        (target: 'beta.example:443', sni: 'beta.example'),
                    scanReality: (_, _) => gate.future,
                  ),
                );
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final findButton = find.byKey(const ValueKey('vpn-reality-find'));
    await tester.ensureVisible(findButton);
    await tester.tap(findButton);
    await tester.pump();
    final save = find.byKey(const ValueKey('vpn-inbound-save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pump();
    expect(closed, isFalse);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    // Its confirmation would be the route the waiting save closes.
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.descendant(
              of: find.byKey(const ValueKey('vpn-inbound-delete')),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
              matchRoot: true,
            ),
          )
          .onPressed,
      isNull,
    );
    expect(
      find.descendant(of: save, matching: find.byType(AppProgressRing)),
      findsOneWidget,
    );
    gate.complete({'feasible': true});
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(saved!.spec['target'], 'beta.example:443');
    expect(saved!.spec['sni'], 'beta.example');
  });

  testWidgets('REALITY comes before the transport', (tester) async {
    final network = NetworkController(reader: const SampleInventoryReader());
    await tester.pumpWidget(
      app(
        Scaffold(
          body: InboundForm(
            serverId: 'server-1',
            network: network,
            motion: MotionPreference.off,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final reality = tester.getTopLeft(find.text('REALITY').first).dy;
    final transport = tester
        .getTopLeft(find.byKey(const ValueKey('transport-xhttp')))
        .dy;
    expect(reality, lessThan(transport));
  });

  for (final (path, generated) in [('/', true), ('/mine', false)]) {
    testWidgets('checking an XHTTP target with path $path', (tester) async {
      final network = NetworkController(reader: const SampleInventoryReader());
      await tester.pumpWidget(
        app(
          Scaffold(
            body: InboundForm(
              serverId: 'server-1',
              network: network,
              motion: MotionPreference.off,
              scanReality: (target, sni) async => {'feasible': true},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder input(String key) => find.descendant(
        of: find.byKey(ValueKey('vpn-inbound-$key')),
        matching: find.byType(EditableText),
        matchRoot: true,
      );
      await tester.enterText(input('target'), 'alpha.example:443');
      await tester.enterText(input('path'), path);
      await tester.pumpAndSettle();
      final scan = find.byKey(const ValueKey('vpn-reality-scan'));
      await tester.ensureVisible(scan);
      await tester.tap(scan);
      await tester.pumpAndSettle();
      final value = tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('vpn-inbound-path')),
              matching: find.byType(TextField),
              matchRoot: true,
            ),
          )
          .controller!
          .text;
      if (generated) {
        expect(value, matches(RegExp(r'^/[a-z0-9]+/[a-z0-9]{10}$')));
      } else {
        expect(value, '/mine');
      }
    });
  }

  testWidgets('choosing a target for an XHTTP inbound generates its path', (
    tester,
  ) async {
    final network = NetworkController(reader: const SampleInventoryReader());
    await tester.pumpWidget(
      app(
        Scaffold(
          body: InboundForm(
            serverId: 'server-1',
            network: network,
            motion: MotionPreference.off,
            findTarget: (_, _) async =>
                (target: 'alpha.example:443', sni: 'alpha.example'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pathInput = find.descendant(
      of: find.byKey(const ValueKey('vpn-inbound-path')),
      matching: find.byType(EditableText),
      matchRoot: true,
    );
    await tester.ensureVisible(pathInput);
    await tester.enterText(pathInput, '/');
    await tester.pumpAndSettle();
    final findButton = find.byKey(const ValueKey('vpn-reality-find'));
    await tester.ensureVisible(findButton);
    await tester.tap(findButton);
    await tester.pumpAndSettle();
    final path = tester
        .widget<TextField>(
          find.descendant(
            of: find.byKey(const ValueKey('vpn-inbound-path')),
            matching: find.byType(TextField),
            matchRoot: true,
          ),
        )
        .controller!
        .text;
    expect(path, matches(RegExp(r'^/[a-z0-9]+/[a-z0-9]{10}$')));
  });

  for (final existing in [false, true]) {
    testWidgets(
      existing
          ? 'switching a RAW inbound to XHTTP generates the path, it stays'
          : 'a new inbound is XHTTP with a generated path, it stays',
      (tester) async {
        final network = NetworkController(
          reader: const SampleInventoryReader(),
        );
        await tester.pumpWidget(
          app(
            Scaffold(
              body: InboundForm(
                serverId: 'server-1',
                network: network,
                motion: MotionPreference.off,
                inbound: existing
                    ? VlessInbound(
                        serverId: 'server-1',
                        spec: {
                          ...VlessInbound.defaults(),
                          'id': '1' * 32,
                          'transport': 'raw',
                          'endpoint': '203.0.113.1',
                          'sni': 'alpha.example',
                          'target': 'alpha.example:443',
                        },
                      )
                    : null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        String path() => tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(const ValueKey('vpn-inbound-path')),
                matching: find.byType(TextField),
                matchRoot: true,
              ),
            )
            .controller!
            .text;
        Future<void> transport(String from, String to) async {
          await tester.ensureVisible(find.byKey(ValueKey('transport-$from')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(ValueKey('transport-$from')));
          await tester.pumpAndSettle();
          await tester.tap(find.text(to).last);
          await tester.pumpAndSettle();
        }

        if (existing) {
          expect(find.byKey(const ValueKey('vpn-inbound-path')), findsNothing);
          await transport('raw', 'XHTTP');
        }
        final generated = path();
        expect(generated, matches(RegExp(r'^/[a-z0-9]+/[a-z0-9]{10}$')));
        await transport('xhttp', 'RAW/TCP · Vision');
        await transport('raw', 'XHTTP');
        expect(path(), generated);
      },
    );
  }
}
