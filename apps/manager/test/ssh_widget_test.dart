import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/language_controller.dart';
import 'package:antirkn_manager/main.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:antirkn_manager/ssh/ssh_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ssh_support.dart';

class _Languages implements LanguagePreferenceStore {
  @override
  Future<AppLanguage> readLanguage() async => AppLanguage.en;
  @override
  Future<void> writeLanguage(AppLanguage language) async {}
}

void main() {
  testWidgets('the guide card leaves the chosen key and its hint in view', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final l = lookupAppLocalizations(const Locale('en'));
    final c = controller(FakeVault(), FakeConnector());
    await prepare(c);
    c.setAuth(SshAuthMethod.privateKey);
    final spotlight = AppSpotlightController()
      ..source = (_) => const AppSpotlightRequest(
        target: 'ssh-pick-key',
        above: true,
        focus: AppSpotlightFocus.keep,
        card: AppCoachCard(
          title: 'Key file',
          message: 'Choose the private key file.',
          actions: [],
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (context, child) =>
            AppSpotlight(controller: spotlight, child: child!),
        home: Scaffold(
          body: SingleChildScrollView(child: SshPanel(controller: c)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = tester.getRect(find.byKey(const ValueKey('app-coach-card')));
    for (final text in [l.sshNoKey, l.sshKeyHelp, l.sshPickKey]) {
      expect(find.text(text).hitTestable(), findsOneWidget, reason: text);
      expect(card.overlaps(tester.getRect(find.text(text))), isFalse);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    spotlight.dispose();
    c.dispose();
    c.network.dispose();
  });

  for (final language in ['ru', 'en']) {
    for (final width in [390.0, 1400.0]) {
      testWidgets(
        'SSH form and key replacement prompt at $width, $language, text x2',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 1000);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final vault = FakeVault();
          final connector = FakeConnector();
          final c = controller(vault, connector);
          await prepare(c);
          c.serverName.text =
              'Мой сервер / My server — длинное имя для узкого окна';
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(language),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2),
                  disableAnimations: width == 1400,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(child: SshPanel(controller: c)),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          // A first key is trusted on first use, without a prompt.
          final work = c.connect();
          await tester.pumpAndSettle();
          await work;
          await tester.pumpAndSettle();
          final accept = find.byKey(const ValueKey('ssh-trust-accept'));
          expect(accept, findsNothing);
          expect(c.stage, SshStage.connected);
          expect(connector.authentications, 1);
          expect(vault.saved!.hostKey!.fingerprint, 'SHA256:fixture');
          expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
          expect(find.byKey(const ValueKey('ssh-password')), findsNothing);
          expect(find.text(c.serverName.text), findsOneWidget);
          expect(find.text('Ubuntu 24.04'), findsOneWidget);
          expect(find.textContaining('SHA256:fixture'), findsNothing);
          final sudoField = find.byKey(const ValueKey('sudo-password'));
          expect(sudoField, findsNothing);
          expect(c.privileges!.granted, isTrue);
          connector.connection.privilegeChecker = (_, _) async =>
              const PrivilegeCheck(PrivilegeStatus.authenticationFailed);
          await c.refresh();
          await tester.pumpAndSettle();
          expect(sudoField, findsOneWidget);
          expect(tester.widget<TextField>(sudoField).obscureText, isTrue);
          final checkAccess = find.byKey(const ValueKey('sudo-check'));
          await tester.ensureVisible(checkAccess);
          await tester.pumpAndSettle();
          await tester.tap(checkAccess);
          await tester.pumpAndSettle();
          expect(sudoField, findsOneWidget);
          connector.connection.privilegeChecker = (_, _) async =>
              const PrivilegeCheck(PrivilegeStatus.sudoWithoutPassword);
          await tester.tap(checkAccess);
          await tester.pumpAndSettle();
          expect(sudoField, findsNothing);
          expect(find.byKey(const ValueKey('sudo-check')), findsNothing);
          expect(c.privileges!.status, PrivilegeStatus.sudoWithoutPassword);
          expect(connector.connection.lastUseSudo, isTrue);
          expect(tester.takeException(), isNull);

          final edit = find.byKey(const ValueKey('ssh-edit'));
          await tester.ensureVisible(edit);
          await tester.pumpAndSettle();
          await tester.tap(edit);
          await tester.pumpAndSettle();
          final name = find.byKey(const ValueKey('ssh-name'));
          await tester.ensureVisible(name);
          await tester.pumpAndSettle();
          await tester.enterText(name, 'VPS 2');
          await tester.pumpAndSettle();
          final save = find.byKey(const ValueKey('ssh-save'));
          await tester.ensureVisible(save);
          await tester.pumpAndSettle();
          await tester.tap(save);
          await tester.pumpAndSettle();
          expect(find.text('VPS 2'), findsOneWidget);
          expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
          expect(connector.connection.closed, isFalse);
          await c.refresh();
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
          c.disconnect();
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
          expect(find.byKey(const ValueKey('ssh-connect')), findsOneWidget);
          connector.key = const TrustedHostKey('ssh-ed25519', 'SHA256:second');
          connector.connection = FakeConnection();
          await c.connect();
          await tester.pumpAndSettle();
          expect(c.error, SshIssue.hostKeyChanged);
          final replace = find.byKey(const ValueKey('ssh-replace-server'));
          await tester.ensureVisible(replace);
          await tester.pumpAndSettle();
          await tester.tap(replace);
          await tester.pumpAndSettle();
          expect(c.stage, SshStage.verifying);
          expect(find.textContaining('SHA256:fixture'), findsOneWidget);
          expect(find.textContaining('SHA256:second'), findsOneWidget);
          expect(connector.authentications, 1);
          await tester.ensureVisible(accept);
          await tester.pumpAndSettle();
          await tester.tap(accept);
          await tester.pumpAndSettle();
          expect(c.stage, SshStage.connected);
          expect(connector.authentications, 2);
          expect(find.text('VPS 2'), findsOneWidget);
          expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
          expect(tester.takeException(), isNull);
          c.lock();
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('ssh-password')), findsNothing);
          expect(c.password.text, isEmpty);
          await tester.pumpWidget(const SizedBox());
          c.dispose();
          c.network.dispose();
        },
      );
    }
  }

  testWidgets(
    'app restores saved connection automatically and remains accessible on background',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final vault = FakeVault();
      final connector = FakeConnector();
      final languages = LanguageController(_Languages());
      await languages.load();
      Future<void> launch() async {
        await tester.pumpWidget(
          AntiRknApp(
            source: '',
            languages: languages,
            ssh: SshDependencies(
              openVault: () async => vault,
              connector: connector,
              picker: FakeKeyPicker(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Servers').last);
        await tester.pumpAndSettle();
      }

      await launch();
      Future<void> enter(String key, String text) async {
        final field = find.byKey(ValueKey(key));
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        await tester.enterText(field, text);
      }

      await enter('ssh-host', 'fixture.example');
      await enter('ssh-name', 'Домашний VPS');
      await enter('ssh-user', 'testuser');
      await enter('ssh-password', 'fixture-password-only');
      final save = find.byKey(const ValueKey('ssh-save'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(vault.saved!.host, 'fixture.example');
      await languages.select(AppLanguage.ru);
      await tester.pumpAndSettle();
      expect(find.text('Домашний VPS'), findsOneWidget);
      expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(vault.unlocked, isTrue);
      expect(find.byKey(const ValueKey('ssh-password')), findsNothing);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ssh-password')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await languages.select(AppLanguage.en);
      await launch();
      expect(find.text('Домашний VPS'), findsOneWidget);
      expect(find.byKey(const ValueKey('ssh-host')), findsNothing);
      final edit = find.byKey(const ValueKey('ssh-edit'));
      await tester.ensureVisible(edit);
      await tester.pumpAndSettle();
      await tester.tap(edit);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('ssh-host')))
            .controller!
            .text,
        'fixture.example',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('ssh-password')))
            .controller!
            .text,
        'fixture-password-only',
      );
      await enter('ssh-name', 'Черновик');
      await languages.select(AppLanguage.ru);
      tester.view.physicalSize = const Size(390, 1000);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('ssh-name')))
            .controller!
            .text,
        'Черновик',
      );
      final cancel = find.byKey(const ValueKey('ssh-edit-cancel'));
      await tester.ensureVisible(cancel);
      await tester.pumpAndSettle();
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(find.text('Домашний VPS'), findsOneWidget);
      expect(find.byKey(const ValueKey('ssh-password')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      languages.dispose();
    },
  );
}
