import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/vpn/connection_check_view.dart';
import 'package:antirkn_manager/vpn/missing_on_server_notice.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'runner_support.dart';
import 'vpn_controller_test.dart' as v;

/// The first resource of a fresh server, saved while the server could not be
/// reached, was never sent: it must say so, offer the send and go to the
/// server by itself once it can, instead of "awaiting confirmation" forever.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final inboundId = '1' * 32;
  final key = (target: 'one', resource: inboundId);
  late v.MemoryVpn store;
  late Map<String, v.Remote> remotes;
  late VpnController c;
  String? observationKey;
  String? remoteIssue;
  late DateTime now;

  setUp(() async {
    now = DateTime.utc(2026, 12, 2);
    store = v.MemoryVpn();
    remotes = {};
    observationKey = 'host|key';
    remoteIssue = null;
    c = VpnController(
      repository: store,
      template: () => v.template,
      serverIds: () => ['one'],
      remote: (id) => remotes[id] == null
          ? null
          : VpnRemote(
              transport: remotes[id]!,
              panelId: v.panel,
              identity: 'host|key',
              observationKey: observationKey,
            ),
      remoteIssue: (id) => remotes[id] == null ? remoteIssue : null,
      timer: (d, f) => Timer(Duration.zero, () {}),
      clock: () => now,
    );
    await c.load();
    await c.saveUser(VpnUser(id: v.alice, login: 'alice', name: 'Alice'));
    await c.saveInbound(v.inbound('one', inboundId));
  });

  tearDown(() => c.dispose());

  Iterable<String> actions(String action) =>
      remotes['one']!.actions.where((a) => a == action);

  Widget app(Widget child) => MaterialApp(
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  test('a resource on a target with no record is not sent yet', () {
    expect(c.workspace.servers['one'], isNull);
    expect(c.neverSent('one'), isTrue);
    expect(c.connections.unavailableReasonCode(key), 'vpn_not_sent');
    expect(c.missingOnServer('one'), 1);
  });

  testWidgets('the never-sent resource says so and offers the send', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        Column(
          children: [
            MissingOnServerNotice(
              controller: c,
              target: 'one',
              authorize: () async {
                remotes['one'] = v.Remote(store);
                return true;
              },
            ),
            ConnectionCheckView(controller: c, target: key, onEdit: () {}),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ещё не отправлено на сервер.'), findsOneWidget);
    expect(find.text('Сервер ещё не подтвердил этот ресурс.'), findsNothing);
    expect(find.byKey(const ValueKey('vpn-missing-one')), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('vpn-send-one')));
      for (var i = 0; i < 100; i++) {
        if (remotes['one']?.submissions.isNotEmpty == true && !c.busy) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(remotes['one']!.submissions, hasLength(1));
    expect(c.missingOnServer('one'), 0);
    expect(find.byKey(const ValueKey('vpn-missing-one')), findsNothing);
    expect(find.text('Ещё не отправлено на сервер.'), findsNothing);
  });

  test('it is sent by itself once the server can be reached', () async {
    await c.reconcile();
    expect(c.workspace.servers['one'], isNull);
    remotes['one'] = v.Remote(store);
    await c.reconcile();
    expect(c.error, isNull);
    expect(remotes['one']!.submissions, hasLength(1));
    final sent = remotes['one']!.submissions.values.single;
    expect((sent['resources'] as List).map((r) => (r as Map)['id']), [
      inboundId,
    ]);
    expect(c.neverSent('one'), isFalse);
    expect(c.missingOnServer('one'), 0);
    await c.reconcile();
    expect(remotes['one']!.submissions, hasLength(1), reason: 'sent once');
  });

  test('a server that cannot take the send yet says why', () async {
    remoteIssue = 'vpn_runner_busy';
    await c.reconcile();
    expect(c.sendIssue('one'), 'vpn_runner_busy');
    remoteIssue = 'vpn_panel_login';
    await c.reconcile();
    expect(c.sendIssue('one'), 'vpn_panel_login');
    remoteIssue = null;
    await c.reconcile();
    expect(c.sendIssue('one'), 'vpn_connection', reason: 'no session');

    remotes['one'] = v.Remote(store);
    await c.reconcile();
    expect(remotes['one']!.submissions, hasLength(1));
    expect(c.sendIssue('one'), isNull);
    expect(c.missingOnServer('one'), 0);
  });

  test('a failed send to a never-sent target explains the notice', () async {
    // Planning fails before the target has a record: only the person's
    // [VpnController.error] knew why, far below the notice.
    await c.prepareAndApply(serverIds: {'one'});
    expect(c.error, 'vpn_panel_required');
    expect(c.workspace.servers['one'], isNull);
    expect(c.neverSent('one'), isTrue);
    expect(c.sendIssue('one'), 'vpn_panel_required');
    // Once the automatic pass knows the current reason, that one is shown.
    remoteIssue = 'vpn_runner_busy';
    await c.reconcile();
    expect(c.sendIssue('one'), 'vpn_runner_busy');
  });

  test('the person\'s latest failed send replaces an older issue', () async {
    observationKey = null;
    remotes['one'] = v.Remote(store)..failState = true;
    await c.reconcile();
    expect(c.sendIssue('one'), 'vpn_connection');
    // The read is not retried at once; the person sends while the
    // connection is gone, and that refusal is the one shown.
    remotes.remove('one');
    await c.prepareAndApply(serverIds: {'one'});
    expect(c.sendIssue('one'), 'vpn_panel_required');
  });

  testWidgets('the notice shows why the send did not happen', (tester) async {
    await tester.runAsync(() => c.prepareAndApply(serverIds: {'one'}));
    await tester.pumpWidget(
      app(MissingOnServerNotice(controller: c, target: 'one')),
    );
    await tester.pumpAndSettle();
    final l = lookupAppLocalizations(const Locale('ru'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('vpn-missing-one')),
        matching: find.textContaining(l.vpnPanelRequired),
      ),
      findsOneWidget,
    );
    remoteIssue = 'vpn_panel_login';
    await tester.runAsync(c.reconcile);
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('vpn-missing-one')),
        matching: find.textContaining(l.vpnPanelLogin),
      ),
      findsOneWidget,
    );
  });

  test('a runner change sends what was never sent', () async {
    final events = ValueNotifier(0);
    addTearDown(events.dispose);
    c.bindRunner('one', events, () => false);
    remoteIssue = 'vpn_runner_busy';
    events.value++;
    await pumpEventQueue();
    expect(c.sendIssue('one'), 'vpn_runner_busy');
    expect(c.workspace.servers['one'], isNull);

    // The runner is free: its change alone starts the send, no timer.
    remotes['one'] = v.Remote(store);
    events.value++;
    for (var i = 0; i < 100; i++) {
      if (remotes['one']!.submissions.isNotEmpty && !c.busy) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(remotes['one']!.submissions, hasLength(1));
    expect(c.sendIssue('one'), isNull);
    expect(c.missingOnServer('one'), 0);
    c.unbindRunner('one');
  });

  test('the server is read before the automatic send', () async {
    // Without a connection key the reconnect read does not run: the
    // automatic send reads the target itself.
    observationKey = null;
    remotes['one'] = v.Remote(store)..failState = true;
    await c.reconcile();
    expect(actions('vless_plan'), isEmpty, reason: 'nothing is sent blind');
    expect(c.neverSent('one'), isTrue);
    expect(c.missingOnServer('one'), 1);
    expect(c.sendIssue('one'), 'vpn_connection');
    final reads = actions('vless_state').length;
    expect(reads, greaterThan(0));
    await c.reconcile();
    expect(
      actions('vless_state'),
      hasLength(reads),
      reason: 'a failed read is not repeated at once',
    );

    remotes['one']!.failState = false;
    remotes['one']!.actions.clear();
    await c.prepareAndApply(serverIds: {'one'});
    expect(remotes['one']!.submissions, hasLength(1));
    expect(c.missingOnServer('one'), 0);
  });

  test('an unread target is read and sent by the automatic pass', () async {
    observationKey = null;
    remotes['one'] = v.Remote(store);
    await c.reconcile();
    expect(
      remotes['one']!.actions,
      containsAllInOrder(['vless_state', 'vless_plan']),
    );
    expect(remotes['one']!.submissions, hasLength(1));
    expect(c.sendIssue('one'), isNull);
    expect(c.missingOnServer('one'), 0);
  });

  test('a resource the server already has is not sent again', () async {
    // A pulled snapshot: the resource is here, its observation is not.
    observationKey = null;
    remotes['one'] = v.Remote(store)
      ..customState = [
        {
          'id': inboundId,
          'workspaceId': c.workspace.resourceWorkspaceId('one'),
          'spec': c.workspace.inbounds.single.spec,
          'confirmed': true,
        },
      ];
    await c.reconcile();
    expect(actions('vless_plan'), isEmpty);
    expect(c.missingOnServer('one'), 0);
    expect(c.neverSent('one'), isFalse);
  });

  test('a send the person stopped is offered, not repeated', () async {
    observationKey = null;
    remotes['one'] = v.Remote(store);
    c.workspace = c.workspace.copy(
      servers: {
        'one': {'identity': 'host|key', 'paused': true},
      },
    );
    await c.reconcile();
    expect(remotes['one']!.actions, isEmpty);
    expect(c.connections.unavailableReasonCode(key), 'vpn_not_sent');
    expect(c.missingOnServer('one'), 1);
    // No pause of the automatic retries brings it back.
    now = now.add(const Duration(hours: 1));
    await c.reconcile();
    expect(remotes['one']!.actions, isEmpty);
    await c.prepareAndApply(serverIds: {'one'});
    expect(remotes['one']!.submissions, hasLength(1));
  });

  /// Reads of `vless_state` after [wait] more, as of the next pass.
  Future<int> readsAfter(Duration wait) async {
    now = now.add(wait);
    await c.reconcile();
    return actions('vless_state').length;
  }

  test(
    'a busy or limited server is read again after a growing pause',
    () async {
      // Each server-side scan holds the runner and logs in to 3x-ui again:
      // three refusals in a row must not stop the send for good.
      observationKey = null;
      remotes['one'] = v.Remote(store)..stateCode = 'probe_busy';
      expect(await readsAfter(Duration.zero), 1);
      expect(c.sendIssue('one'), 'vpn_probe_busy');
      expect(await readsAfter(Duration.zero), 1, reason: 'not at once');
      expect(await readsAfter(const Duration(seconds: 14)), 1);
      expect(await readsAfter(const Duration(seconds: 1)), 2);
      remotes['one']!.stateCode = 'panel_login_limited';
      expect(await readsAfter(const Duration(seconds: 29)), 2);
      expect(await readsAfter(const Duration(seconds: 1)), 3);
      expect(c.sendIssue('one'), 'vpn_panel_login_limited');
      for (final (wait, reads) in [(60, 4), (120, 5), (240, 6), (300, 7)]) {
        expect(await readsAfter(Duration(seconds: wait - 1)), reads - 1);
        expect(await readsAfter(const Duration(seconds: 1)), reads);
      }
      expect(
        await readsAfter(const Duration(seconds: 299)),
        7,
        reason: 'the pause stops growing at 5 minutes',
      );
      remotes['one']!.stateCode = null;
      // The eighth read finds it free; the send reads its result back.
      expect(await readsAfter(const Duration(seconds: 1)), greaterThan(7));
      expect(remotes['one']!.submissions, hasLength(1));
      expect(c.sendIssue('one'), isNull);
      expect(c.missingOnServer('one'), 0);
    },
  );

  test('a lasting refusal is tried three times, then waits', () async {
    observationKey = null;
    remotes['one'] = v.Remote(store)..stateCode = 'incompatible';
    expect(await readsAfter(Duration.zero), 1);
    expect(c.sendIssue('one'), 'vpn_incompatible');
    expect(await readsAfter(const Duration(seconds: 44)), 1);
    expect(await readsAfter(const Duration(seconds: 1)), 2);
    expect(await readsAfter(const Duration(seconds: 45)), 3);
    expect(await readsAfter(const Duration(hours: 1)), 3);
    expect(c.sendIssue('one'), 'vpn_incompatible');
    expect(c.missingOnServer('one'), 1);
  });

  test(
    'a send refused by a lost connection is retried after a pause',
    () async {
      // The target is read; the send itself fails.
      observationKey = null;
      remotes['one'] = v.Remote(store)..failPlan = true;
      Future<int> plansAfter(Duration wait) async {
        now = now.add(wait);
        await c.reconcile();
        return actions('vless_plan').length;
      }

      expect(await plansAfter(Duration.zero), 1);
      expect(c.sendIssue('one'), 'vpn_connection');
      for (final (wait, plans) in [(15, 2), (30, 3), (60, 4)]) {
        expect(await plansAfter(Duration(seconds: wait - 1)), plans - 1);
        expect(await plansAfter(const Duration(seconds: 1)), plans);
      }
      remotes['one']!.failPlan = false;
      expect(await plansAfter(const Duration(seconds: 120)), 5);
      expect(remotes['one']!.submissions, hasLength(1));
      expect(c.sendIssue('one'), isNull);
    },
  );

  test('a failed reconnect read waits out the same pause', () async {
    // The connection key is set, as in the app: reconcile's reconnect read
    // goes first; the automatic send must not read a second time, and the
    // read must not run again on every 5 s pass (each one logs in again).
    remotes['one'] = v.Remote(store)..stateCode = 'panel_login_limited';
    expect(await readsAfter(Duration.zero), 1, reason: 'one read per pass');
    expect(c.sendIssue('one'), 'vpn_panel_login_limited');
    expect(await readsAfter(const Duration(seconds: 5)), 1);
    expect(await readsAfter(const Duration(seconds: 10)), 2);
    expect(await readsAfter(const Duration(seconds: 29)), 2);
    expect(await readsAfter(const Duration(seconds: 1)), 3);
    expect(
      await readsAfter(const Duration(seconds: 60)),
      4,
      reason: 'no limit',
    );
    remotes['one']!.stateCode = null;
    await readsAfter(const Duration(seconds: 120));
    expect(remotes['one']!.submissions, hasLength(1));
    expect(c.sendIssue('one'), isNull);
    expect(c.missingOnServer('one'), 0);
  });

  test('a stopped send to a read target keeps the three tries', () async {
    observationKey = null;
    remotes['one'] = v.Remote(store)..failPlan = true;
    c.workspace = c.workspace.copy(
      servers: {
        'one': {
          'identity': 'host|key',
          'panelId': v.panel,
          'observed': <dynamic>[],
          'verifiedAt': now.toIso8601String(),
          'paused': true,
        },
      },
    );
    expect(c.missingOnServer('one'), 1);
    Future<int> plansAfter(Duration wait) async {
      now = now.add(wait);
      await c.reconcile();
      return actions('vless_plan').length;
    }

    expect(await plansAfter(Duration.zero), 1);
    expect(c.sendIssue('one'), 'vpn_connection');
    expect(await plansAfter(const Duration(seconds: 45)), 2);
    expect(await plansAfter(const Duration(seconds: 45)), 3);
    expect(await plansAfter(const Duration(hours: 1)), 3);
  });

  test('a send in flight or awaiting readback is not "not sent"', () async {
    remotes['one'] = v.Remote(store);
    void record(Map<String, dynamic> value) => c.workspace = c.workspace.copy(
      servers: {
        'one': {'identity': 'host|key', 'observed': <dynamic>[], ...value},
      },
    );

    // Authorized while the server was away: awaiting its readback.
    record({'authorizedPayload': '{}'});
    expect(c.neverSent('one'), isFalse);
    expect(c.connections.unavailableReasonCode(key), 'vpn_pending_readback');
    expect(c.missingOnServer('one'), 0);

    // A job still running on the server.
    record({'job': runnerJob('a' * 32, status: 'running').toJson()});
    expect(c.neverSent('one'), isFalse);
    expect(c.connections.unavailableReasonCode(key), 'vpn_pending_readback');
    expect(c.missingOnServer('one'), 0);

    // A request being applied.
    record({
      'pending': {'id': 'a' * 32},
      'pendingAt': DateTime.now().toUtc().toIso8601String(),
    });
    expect(c.neverSent('one'), isFalse);
    expect(c.connections.unavailableReasonCode(key), 'vpn_pending');
    expect(c.missingOnServer('one'), 0);

    // A settled target pulled from the cloud: the snapshot drops the
    // readback and payloads but keeps the panel and the last operation.
    record({'panelId': v.panel});
    expect(c.neverSent('one'), isFalse);
    expect(c.connections.unavailableReasonCode(key), 'vpn_pending_readback');
    expect(c.missingOnServer('one'), 0);
    record({
      'operation': ServerOperation(
        operationId: 'b' * 32,
        executorDeviceId: 'c' * 32,
      ).toJson(),
    });
    expect(c.neverSent('one'), isFalse);
    expect(c.connections.unavailableReasonCode(key), 'vpn_pending_readback');
    expect(c.missingOnServer('one'), 0);

    // Read from the server, which lacks the resource.
    record({'verifiedAt': DateTime.now().toUtc().toIso8601String()});
    expect(c.neverSent('one'), isFalse);
    expect(c.connections.unavailableReasonCode(key), 'vpn_missing');
    expect(c.missingOnServer('one'), 1);
  });
}
