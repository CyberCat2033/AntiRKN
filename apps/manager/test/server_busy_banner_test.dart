import 'dart:async';
import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/ssh/server_busy_banner.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:antirkn_manager/ssh/ssh_panel.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:antirkn_manager/vpn/vpn_plan_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'ssh_support.dart' as ssh;
import 'vpn_controller_test.dart' as f;

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Scaffold(body: Column(children: [child])),
);

Map<String, Object?> _job(String status) => {
  'id': '2' * 32,
  'kind': 'vless_apply',
  'status': status,
  'count': 3,
  'interval': 1,
  'checkpoint': 1,
  'sequence': 1,
  'cancelRequested': false,
  'events': <Object?>[],
};

void main() {
  late SshController session;
  late VpnController vpn;
  late ssh.FakeConnector connector;
  late AppLocalizations l;

  Future<void> setUpControllers(WidgetTester tester) async {
    connector = ssh.FakeConnector();
    session = ssh.controller(ssh.FakeVault(), connector);
    vpn = f.controller(f.MemoryVpn(), {});
    await tester.runAsync(() async {
      await ssh.prepare(session);
      await vpn.load();
    });
    l = lookupAppLocalizations(const Locale('en'));
  }

  /// Controllers keep timers; release them before the binding checks for
  /// pending timers, which runs ahead of addTearDown.
  Future<void> release(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(AppDelayedStatus.hold);
    vpn.dispose();
    session.network.dispose();
    session.dispose();
    await tester.pump();
  }

  Widget banner({bool showConnection = true, String? jobTarget}) =>
      ServerBusyBanner(
        session: session,
        vpn: vpn,
        motion: MotionPreference.system,
        showConnection: showConnection,
        jobTarget: jobTarget,
      );

  testWidgets('short work does not flash; shown work stays its minimum', (
    tester,
  ) async {
    await setUpControllers(tester);
    await tester.pumpWidget(_app(banner()));
    final applying = find.text(l.serverBusyApplying);

    vpn.upgradeBusy = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(applying, findsNothing);
    vpn.upgradeBusy = false;
    // The frame after the change, as on a device, then past the delay.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(applying, findsNothing);

    vpn.upgradeBusy = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(applying, findsOneWidget);
    vpn.upgradeBusy = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(applying, findsOneWidget);
    await tester.pump(AppDelayedStatus.hold);
    await tester.pumpAndSettle();
    expect(applying, findsNothing);
    await release(tester);
  });

  for (final running in [true, false]) {
    testWidgets('one bar on a protocol tab (job running: $running)', (
      tester,
    ) async {
      await setUpControllers(tester);
      vpn.workspace = vpn.workspace.copy(
        servers: {
          'one': {'job': _job(running ? 'running' : 'succeeded')},
        },
      );
      vpn.upgradeBusy = true;
      await tester.pumpWidget(
        _app(
          ListenableBuilder(
            listenable: vpn,
            builder: (_, _) => Column(
              children: [
                banner(jobTarget: 'one'),
                VpnJobView(controller: vpn, serverId: 'one'),
                VpnPlanView(
                  controller: vpn,
                  serverName: (id) => id,
                  showProgress: false,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      // One banner either way: it carries a running job's step, progress
      // and cancellation, and no second strip appears under it.
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text(l.serverBusyApplying), findsOneWidget);
      expect(find.text('1 / 3'), findsNothing);
      expect(
        find.byKey(const ValueKey('server-busy-cancel')),
        running ? findsOneWidget : findsNothing,
      );
      if (running) {
        expect(find.text(l.runnerRunning), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          closeTo(1 / 3, 0.001),
        );
      }
      vpn.upgradeBusy = false;
      await release(tester);
    });
  }

  testWidgets('a connection in progress says what waits for it', (
    tester,
  ) async {
    await setUpControllers(tester);
    await tester.runAsync(() async {
      await session.connect();
      session.disconnect();
    });
    connector.connection = ssh.FakeConnection();
    final gate = connector.hold = Completer<void>();
    late Future<bool> waiting;
    await tester.runAsync(() async {
      waiting = session.ensureConnected();
      await pumpEventQueue();
    });
    expect(session.busy, isTrue);

    await tester.pumpWidget(_app(banner()));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text(sshStageLabel(l, session.stage)), findsOneWidget);
    expect(find.text(l.serverBusyAfterConnect), findsOneWidget);

    // The overview shows the stage in its own card.
    await tester.pumpWidget(_app(banner(showConnection: false)));
    await tester.pump(AppDelayedStatus.hold);
    await tester.pumpAndSettle();
    expect(find.text(l.serverBusyAfterConnect), findsNothing);

    gate.complete();
    await tester.runAsync(() => waiting);
    await release(tester);
  });

  testWidgets('a server an action cannot connect asks for Connect at once', (
    tester,
  ) async {
    await setUpControllers(tester);
    await tester.runAsync(session.save);
    expect(session.needsFirstConnect, isTrue);
    await tester.pumpWidget(_app(banner()));
    await tester.pump();
    expect(find.text(l.uiNeedsFirstConnect), findsOneWidget);
    expect(find.widgetWithText(TextButton, l.sshConnect), findsOneWidget);
    await release(tester);
  });
}
