import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:antirkn_manager/ssh/ssh_guard_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ssh_guard_support.dart';
import 'ssh_support.dart';

final l = lookupAppLocalizations(const Locale('en'));

/// The guard row of a connected server whose runner answers [remote], at
/// [width] and text ×2.
Future<SshController> showRow(
  WidgetTester tester,
  GuardTransport remote, {
  double width = 390,
  Locale locale = const Locale('en'),
  bool visible = true,
  void Function(SshController)? before,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final vault = FakeVault(), connector = FakeConnector();
  final c = controller(vault, connector);
  await prepare(c);
  await c.save();
  vault.saved = vault.saved!.withHostKey(connector.key);
  connector.connection.runner = remote;
  await c.connect();
  await c.runner.waitUntilIdle();
  before?.call(c);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: AppTheme.create(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: AppPageVisibility(
          active: visible,
          child: ListView(children: [SshGuardTile(controller: c)]),
        ),
      ),
    ),
  );
  // The ring of running work never settles: pump past the status delay.
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return c;
}

Future<void> close(WidgetTester tester, SshController c) async {
  await tester.pumpWidget(const SizedBox.shrink());
  c.dispose();
  c.network.dispose();
}

/// [finder] inside the open sheet (compact) or dialog (wider).
Finder inDetails(Finder finder) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is BottomSheet || widget is Dialog,
  ),
  matching: finder,
);

void main() {
  final labels = {
    'active': l.sshGuardActive,
    'pending': l.sshGuardPending,
    'installing': l.sshGuardInstalling,
    'configuring': l.sshGuardInstalling,
    'failed': l.sshGuardFailed,
    'degraded': l.sshGuardDegraded,
    'removed': l.sshGuardRemoved,
    'foreign': l.sshGuardForeign,
    'unsupported': l.sshGuardUnsupported,
  };
  const retryable = {'failed', 'degraded', 'removed'};

  for (final width in [390.0, 700.0, 1000.0, 1400.0]) {
    testWidgets('every state in words at width $width and text ×2', (
      tester,
    ) async {
      final remote = GuardTransport();
      final c = await showRow(tester, remote, width: width);
      for (final MapEntry(key: phase, value: label) in labels.entries) {
        remote.guard = guardFixture(phase);
        await c.runner.sshGuard.refresh();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(l.sshGuardTitle), findsOneWidget, reason: phase);
        expect(find.text(label), findsOneWidget, reason: phase);
        expect(
          find.byKey(const ValueKey('ssh-guard-retry')),
          retryable.contains(phase) ? findsOneWidget : findsNothing,
          reason: phase,
        );
        expect(tester.takeException(), isNull, reason: phase);
      }
      await close(tester, c);
    });

    testWidgets('details of a failed install at width $width', (tester) async {
      final remote = GuardTransport()
        ..guard = {
          ...guardFixture('failed'),
          'code': 'ssh_guard_service_failed',
          'ports': [22, 2222],
          'attempts': 4,
        };
      final c = await showRow(tester, remote, width: width);
      await tester.tap(find.text(l.sshGuardTitle));
      await tester.pumpAndSettle();
      expect(inDetails(find.text(l.sshGuardFailed)), findsOneWidget);
      expect(inDetails(find.text(l.sshGuardServiceFailedCode)), findsOneWidget);
      expect(inDetails(find.text(l.sshGuardRule(5, 10, 30))), findsOneWidget);
      expect(inDetails(find.text('22, 2222')), findsOneWidget);
      expect(inDetails(find.text(l.sshGuardAttemptsValue(4, 4))), findsOne);
      expect(
        inDetails(find.byKey(const ValueKey('ssh-guard-retry'))),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await close(tester, c);
    });
  }

  testWidgets('an active guard shows how many addresses it blocks', (
    tester,
  ) async {
    final c = await showRow(tester, GuardTransport());
    await tester.tap(find.text(l.sshGuardTitle));
    await tester.pumpAndSettle();
    expect(inDetails(find.text(l.sshGuardActive)), findsOneWidget);
    expect(inDetails(find.byKey(const ValueKey('ssh-guard-banned'))), findsOne);
    expect(inDetails(find.text('2')), findsOneWidget);
    expect(
      inDetails(find.byKey(const ValueKey('ssh-guard-attempts'))),
      findsNothing,
    );
    expect(
      inDetails(find.byKey(const ValueKey('ssh-guard-retry'))),
      findsNothing,
    );
    await close(tester, c);
  });

  testWidgets('Retry asks the runner, not the job queue', (tester) async {
    final remote = GuardTransport()..guard = guardFixture('failed');
    final c = await showRow(tester, remote);
    expect(find.text(l.sshGuardRetry), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ssh-guard-retry')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(remote.retries, 1);
    expect(remote.submissions, 0);
    // The runner keeps the phase and marks the retry: no longer a failure.
    expect(c.runner.sshGuard.state!.phase.name, 'failed');
    expect(find.byKey(const ValueKey('ssh-guard-retry')), findsNothing);
    expect(find.text(l.sshGuardInstalling), findsOneWidget);
    expect(find.text(l.sshGuardFailed), findsNothing);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.shield_outlined)).color,
      isNull,
    );
    await tester.tap(find.text(l.sshGuardTitle));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(inDetails(find.byIcon(Icons.priority_high)), findsNothing);
    expect(inDetails(find.byIcon(Icons.hourglass_top)), findsOneWidget);
    await close(tester, c);
  });

  testWidgets('a failed attempt waiting for the next one can go now', (
    tester,
  ) async {
    final at = DateTime(2026, 12, 2, 14, 30);
    final remote = GuardTransport()
      ..guard = {
        ...guardFixture('pending'),
        'code': 'apt_failed',
        'attempts': 1,
        'nextAttempt': at.millisecondsSinceEpoch ~/ 1000,
      };
    final c = await showRow(tester, remote);
    expect(find.textContaining('Next attempt ·'), findsOneWidget);
    expect(find.textContaining('14:30'), findsOneWidget);
    expect(find.text(l.sshGuardRetry), findsOneWidget);
    await close(tester, c);
  });

  testWidgets('without the connection the row says the state is old', (
    tester,
  ) async {
    final remote = GuardTransport()..guard = guardFixture('failed');
    final c = await showRow(tester, remote);
    expect(find.text(l.sshGuardStale), findsNothing);
    c.disconnect();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(l.sshGuardFailed), findsOneWidget);
    expect(find.text(l.sshGuardStale), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('ssh-guard-retry')),
    );
    expect(button.onPressed, isNull);
    await close(tester, c);
  });

  testWidgets('every state in Russian at width 390 and text ×2', (
    tester,
  ) async {
    final ru = lookupAppLocalizations(const Locale('ru'));
    final remote = GuardTransport();
    final c = await showRow(tester, remote, locale: const Locale('ru'));
    for (final phase in labels.keys) {
      remote.guard = {
        ...guardFixture(phase),
        'code': phase == 'failed' ? 'apt_dpkg_interrupted' : null,
      };
      await c.runner.sshGuard.refresh();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(ru.sshGuardTitle), findsOneWidget, reason: phase);
      expect(tester.takeException(), isNull, reason: phase);
    }
    await tester.tap(find.text(ru.sshGuardTitle));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(inDetails(find.text(ru.sshGuardSelfBan)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester, c);
  });

  testWidgets('a page out of sight does not keep reading the guard', (
    tester,
  ) async {
    final remote = GuardTransport()..guard = guardFixture('installing');
    final c = await showRow(tester, remote, visible: false);
    expect(c.runner.sshGuard.watched, isFalse);
    await close(tester, c);
  });

  testWidgets('a removed guard offers Install', (tester) async {
    final remote = GuardTransport()..guard = guardFixture('removed');
    final c = await showRow(tester, remote);
    expect(find.text(l.sshGuardInstall), findsOneWidget);
    await tester.tap(find.text(l.sshGuardTitle));
    await tester.pumpAndSettle();
    expect(inDetails(find.text(l.sshGuardRemovedHint)), findsOneWidget);
    await close(tester, c);
  });

  testWidgets('a refused retry says why', (tester) async {
    final remote = GuardTransport()
      ..guard = guardFixture('degraded')
      ..retryCode = 'ssh_guard_foreign';
    final c = await showRow(tester, remote);
    await tester.tap(find.byKey(const ValueKey('ssh-guard-retry')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(l.sshGuardForeignCode), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester, c);
  });

  testWidgets('a busy runner holds Retry and says why', (tester) async {
    final remote = GuardTransport()..guard = guardFixture('failed');
    final c = await showRow(
      tester,
      remote,
      before: (c) => c.runner.busy = true,
    );
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('ssh-guard-retry')),
    );
    expect(button.onPressed, isNull);
    expect(
      find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == l.uiBusyServerOperation,
      ),
      findsOneWidget,
    );
    c.runner.busy = false;
    await close(tester, c);
  });

  testWidgets('an older runner hides the row', (tester) async {
    final remote = GuardTransport()..guardCode = 'invalid';
    final c = await showRow(tester, remote);
    expect(remote.reads, greaterThan(0));
    expect(find.byKey(const ValueKey('ssh-guard')), findsNothing);
    expect(find.text(l.sshGuardTitle), findsNothing);
    await close(tester, c);
  });

  testWidgets('the row reads the guard while shown and stops after', (
    tester,
  ) async {
    final remote = GuardTransport()..guard = guardFixture('installing');
    final c = await showRow(tester, remote);
    expect(c.runner.sshGuard.watched, isTrue);
    await close(tester, c);
    expect(c.runner.sshGuard.watched, isFalse);
  });
}
