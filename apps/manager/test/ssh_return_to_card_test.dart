import 'dart:async';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/ssh/ssh_panel.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/ssh/server_detail_view.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ssh_support.dart' as ssh;

/// Saved SSH settings lead back to the server card, the same way for a new
/// server and for one edited later; an invalid draft keeps the form open.
void main() {
  late ssh.FakeVault vault;
  late ssh.FakeConnector connector;
  late SshController c;

  setUp(() {
    vault = ssh.FakeVault();
    connector = ssh.FakeConnector();
    c = ssh.controller(vault, connector);
  });

  Future<AppLocalizations> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(c.initialise);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        theme: AppTheme.create(Brightness.light),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ServerDetailView(
            session: c,
            motion: MotionPreference.off,
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    });
    return AppLocalizations.of(tester.element(find.byType(Scaffold)));
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester, String key, String text) async {
    final field = find.byKey(ValueKey(key));
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
  }

  /// The SSH access form, and the card's way to it.
  Finder form() => find.byKey(const ValueKey('ssh-name'));
  Finder card() => find.byKey(const ValueKey('server-ssh-access'));

  void expectCard() {
    expect(form(), findsNothing);
    expect(card(), findsOneWidget);
  }

  void expectForm() {
    expect(form(), findsOneWidget);
    expect(card(), findsNothing);
  }

  Future<void> fillNewServer(WidgetTester tester) async {
    await enter(tester, 'ssh-name', 'NL');
    await enter(tester, 'ssh-host', '203.0.113.10');
    await enter(tester, 'ssh-password', 'fixture-wrong-password');
  }

  for (final succeeds in [true, false]) {
    testWidgets(
      'a failed new server, fixed from its error, returns to the card at '
      'once (${succeeds ? 'connects' : 'fails again'})',
      (tester) async {
        final l = await mount(tester);
        expectForm();
        await fillNewServer(tester);
        connector.failWith = (_) => const SshFailure(SshIssue.authentication);
        await tap(tester, 'ssh-connect');
        expectCard();
        final banner = find.text(sshIssueLabel(l, SshIssue.authentication));
        expect(banner, findsOneWidget);

        await tester.tap(banner);
        await tester.pumpAndSettle();
        expectForm();
        await enter(tester, 'ssh-password', 'fixture-right-password');
        connector.failWith = succeeds
            ? null
            : (_) => const SshFailure(SshIssue.authentication);
        connector.hold = Completer<void>();
        await tester.ensureVisible(find.byKey(const ValueKey('ssh-connect')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('ssh-connect')));
        // The card shows while the network is still answering.
        await tester.pump();
        await tester.pump();
        expectCard();
        if (succeeds) {
          expect(c.stage, SshStage.connecting);
          expect(find.text(l.sshConnecting), findsOneWidget);
        }
        connector.hold!.complete();
        await tester.pumpAndSettle();
        expectCard();
        expect(
          vault.saved!.secrets[ServerSecret.sshPassword],
          'fixture-right-password',
        );
        if (succeeds) {
          expect(c.stage, SshStage.connected);
          expect(banner, findsNothing);
          // The card hands its connection to the runner.
          expect(c.settingsExpanded, isFalse);
        } else {
          expect(c.error, SshIssue.authentication);
          expect(banner, findsOneWidget);
        }
      },
    );
  }

  testWidgets('Save on the access page of a connected server returns to the '
      'card', (tester) async {
    await mount(tester);
    await fillNewServer(tester);
    await tap(tester, 'ssh-connect');
    expectCard();
    expect(c.stage, SshStage.connected);

    await tap(tester, 'server-ssh-access');
    expectForm();
    expect(c.settingsExpanded, isTrue);
    await enter(tester, 'ssh-name', 'NL renamed');
    await tap(tester, 'ssh-save');
    expectCard();
    expect(vault.saved!.name, 'NL renamed');
    // Only the name changed: the connection stays and serves the runner.
    expect(c.stage, SshStage.connected);
    expect(c.settingsExpanded, isFalse);
  });

  for (final action in ['ssh-save', 'ssh-connect']) {
    testWidgets('an invalid port keeps the form open ($action)', (
      tester,
    ) async {
      final l = await mount(tester);
      await fillNewServer(tester);
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await tap(tester, 'ssh-connect');
      expectCard();

      await tap(tester, 'server-ssh-access');
      expectForm();
      await enter(tester, 'ssh-port', '70000');
      final writes = vault.writes;
      final calls = connector.calls;
      await tap(tester, action);
      expectForm();
      expect(c.error, SshIssue.invalidSettings);
      expect(find.text(l.sshInvalidSettings), findsOneWidget);
      expect(vault.writes, writes);
      expect(connector.calls, calls);
    });
  }
}
