import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/language_controller.dart';
import 'package:antirkn_manager/main.dart';
import 'package:antirkn_manager/onboarding/onboarding_controller.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ssh_support.dart';

class _Repository
    implements
        ServerRepository,
        LanguagePreferenceStore,
        SettingsStore,
        VpnRepository {
  _Repository({this.vpnSource});
  final servers = <String, SshProfile>{};
  final settings = <String, String>{};
  AppLanguage language = AppLanguage.en;
  String? vpnSource;
  int vpnRevision = 1, sequence = 0;

  @override
  Future<void> deleteServers(
    List<SavedServer> expected, {
    bool detachJumpReferences = false,
  }) async {
    for (final server in expected) {
      servers.remove(server.id);
    }
  }

  @override
  bool get needsLegacyPassword => false;
  @override
  Future<void> migrateLegacy({String? password}) async {}
  @override
  Future<List<SavedServer>> listServers() async => [
    for (final entry in servers.entries) SavedServer(entry.key, entry.value, 1),
  ];
  @override
  String newServerId() => 'server-${++sequence}';
  @override
  Future<SecretVault> openServer(String id) async =>
      FakeVault()..saved = servers[id];
  @override
  Future<AppLanguage> readLanguage() async => language;
  @override
  Future<void> writeLanguage(AppLanguage language) async {}
  @override
  Future<String?> readSetting(String key) async => settings[key];
  @override
  Future<void> writeSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<VpnStoredDocument> readVpn() async =>
      VpnStoredDocument(vpnSource, vpnRevision);
  @override
  Future<int> writeVpn(String source, {required int expectedRevision}) async {
    if (expectedRevision != vpnRevision) {
      throw const VaultFailure(VaultIssue.busy);
    }
    vpnSource = source;
    return ++vpnRevision;
  }
}

class _Backups implements WorkspaceBackupStore {
  int restores = 0;
  @override
  Future<Uint8List> createBackup(String password) async => Uint8List(0);
  @override
  Future<WorkspaceRestorePlan> prepareRestore(
    Uint8List bytes,
    String password,
  ) => throw const BackupFailure(BackupIssue.file);
  @override
  Future<void> restoreBackup(WorkspaceRestorePlan plan) async => restores++;
}

class _Files implements BackupFileStore {
  @override
  Future<Uint8List?> pick() async => null;
  @override
  Future<bool> save(Uint8List bytes) async => false;
}

SshProfile _server(String id) => SshProfile(
  id: id,
  name: 'VPS $id',
  host: '$id.example',
  port: 22,
  username: 'test',
  authMethod: SshAuthMethod.password,
  secrets: const {ServerSecret.sshPassword: 'test-only'},
);

const _card = ValueKey('app-coach-card');
const _skip = ValueKey('onboarding-skip');
const _next = ValueKey('onboarding-next');
const _previous = ValueKey('onboarding-previous');
const _addServer = ValueKey('server-add');
const _addClient = ValueKey('vpn-user-add');

/// The real control each step highlights on an empty workspace.
Finder _stepTarget(int step, AppLocalizations l) => switch (step) {
  0 => find.byKey(_addServer),
  1 => find.byKey(_addClient),
  _ => find.widgetWithText(ListTile, l.backupTitle),
};

class _Shell {
  _Shell(this.repository, this.backups, this.l);
  final _Repository repository;
  final _Backups backups;
  final AppLocalizations l;
}

Future<_Shell> _pump(
  WidgetTester tester, {
  _Repository? repository,
  AppLanguage language = AppLanguage.en,
  Size size = const Size(390, 844),
  double textScale = 1,
  bool disableAnimations = false,
  bool Function()? until,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  if (disableAnimations) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  final repo = (repository ?? _Repository())..language = language;
  final languages = LanguageController(repo);
  await languages.load();
  addTearDown(languages.dispose);
  final backups = _Backups();
  await tester.pumpWidget(
    AntiRknApp(
      source: '',
      languages: languages,
      servers: repo,
      settings: repo,
      backups: backups,
      backupFiles: _Files(),
      onRestored: () async {},
      firstRunGuide: true,
      ssh: SshDependencies(
        openVault: () async => FakeVault(),
        connector: FakeConnector(),
        picker: FakeKeyPicker(),
      ),
    ),
  );
  final l = lookupAppLocalizations(Locale(language.name));
  final ready =
      until ??
      () =>
          find.byKey(_card).evaluate().isNotEmpty ||
          repo.settings.containsKey(OnboardingController.settingKey);
  for (var i = 0; i < 1000 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: 'the shell did not finish loading');
  await tester.pumpAndSettle();
  return _Shell(repo, backups, l);
}

/// The step's control is highlighted: on screen, reachable through the
/// veil, not covered by the card; the navigation under the veil is not.
void _expectHighlighted(WidgetTester tester, Finder target) {
  final screen = Offset.zero & tester.view.physicalSize;
  final card = tester.getRect(find.byKey(_card));
  final rect = tester.getRect(target);
  expect(screen.inflate(0.5).contains(card.topLeft), isTrue);
  expect(screen.inflate(0.5).contains(card.bottomRight), isTrue);
  expect(card.overlaps(rect), isFalse, reason: 'card $card covers $rect');
  expect(target.hitTestable(), findsOneWidget);
  expect(find.byIcon(Icons.dns_outlined).hitTestable(), findsNothing);
  expect(find.byIcon(Icons.dns).hitTestable(), findsNothing);
}

Future<void> _tap(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

void main() {
  for (final language in [AppLanguage.ru, AppLanguage.en]) {
    testWidgets('a clean first launch offers three real steps: $language', (
      tester,
    ) async {
      final shell = await _pump(tester, language: language);
      final l = shell.l;
      expect(find.text(l.onboardingInviteTitle), findsOneWidget);
      expect(find.byKey(_skip), findsOneWidget);
      expect(find.byKey(const ValueKey('onboarding-restore')), findsOneWidget);
      expect(find.byIcon(Icons.dns_outlined).hitTestable(), findsNothing);

      await _tap(tester, const ValueKey('onboarding-start'));
      expect(find.text(l.onboardingProgress(1, 3)), findsOneWidget);
      expect(find.text(l.onboardingAddServerTitle), findsOneWidget);
      expect(find.byKey(_previous), findsNothing);
      _expectHighlighted(tester, find.byKey(_addServer));

      await _tap(tester, _next);
      expect(find.text(l.onboardingProgress(2, 3)), findsOneWidget);
      // No protocol yet: the step says what to do first.
      expect(find.text(l.onboardingNoProtocolBody), findsOneWidget);
      _expectHighlighted(tester, find.byKey(_addClient));

      await _tap(tester, _next);
      expect(find.text(l.onboardingRestoreTitle), findsOneWidget);
      expect(find.text(l.onboardingDone), findsOneWidget);
      _expectHighlighted(tester, _stepTarget(2, l));

      await _tap(tester, _previous);
      expect(find.text(l.onboardingProgress(2, 3)), findsOneWidget);
      _expectHighlighted(tester, find.byKey(_addClient));
      await _tap(tester, _next);
      await _tap(tester, _next);
      expect(find.byKey(_card), findsNothing);
      expect(
        shell.repository.settings[OnboardingController.settingKey],
        'done',
      );
      expect(shell.repository.servers, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('skip from the offer and every step only closes the guide', (
    tester,
  ) async {
    for (var step = -1; step < 3; step++) {
      final shell = await _pump(tester, repository: _Repository());
      if (step >= 0) await _tap(tester, const ValueKey('onboarding-start'));
      for (var i = 0; i < step; i++) {
        await _tap(tester, _next);
      }
      expect(find.byKey(_card), findsOneWidget);
      await _tap(tester, _skip);
      expect(find.byKey(_card), findsNothing, reason: 'step $step');
      expect(
        shell.repository.settings[OnboardingController.settingKey],
        'skipped',
      );
      // Nothing was started: no server form, no server, no restore.
      expect(shell.repository.servers, isEmpty);
      expect(shell.backups.restores, 0);
      expect(find.byType(TextField), findsNothing);
      expect(find.byKey(const ValueKey('backup-import')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Settings reopen the guide after skipping and after finishing', (
    tester,
  ) async {
    final shell = await _pump(tester);
    final l = shell.l;
    await _tap(tester, _skip);
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-onboarding')),
      200,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    await _tap(tester, const ValueKey('settings-onboarding'));
    expect(find.text(l.onboardingProgress(1, 3)), findsOneWidget);
    _expectHighlighted(tester, find.byKey(_addServer));
    await _tap(tester, _next);
    await _tap(tester, _next);
    await _tap(tester, _next);
    expect(find.byKey(_card), findsNothing);
    expect(shell.repository.settings[OnboardingController.settingKey], 'done');

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-onboarding')),
      200,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    await _tap(tester, const ValueKey('settings-onboarding'));
    expect(find.text(l.onboardingAddServerTitle), findsOneWidget);

    // A later launch does not offer it again.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, repository: shell.repository);
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('system Back and Escape close the guide and stay on the page', (
    tester,
  ) async {
    final shell = await _pump(tester);
    await _tap(tester, const ValueKey('onboarding-start'));
    await _tap(tester, _next);
    // Android Back: the guide closes, the app and its page stay.
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(_card), findsNothing);
    expect(find.byKey(_addClient).hitTestable(), findsOneWidget);
    expect(
      shell.repository.settings[OnboardingController.settingKey],
      'skipped',
    );

    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-onboarding')),
      200,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    await _tap(tester, const ValueKey('settings-onboarding'));
    expect(find.byKey(_card), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_card), findsNothing);
    expect(find.byKey(_addServer).hitTestable(), findsOneWidget);
  });

  testWidgets('keyboard: focus stays in the card, Enter steps, Escape skips', (
    tester,
  ) async {
    final shell = await _pump(tester, size: const Size(1000, 800));
    final l = shell.l;
    bool focusIn(Finder owner) {
      final focused = FocusManager.instance.primaryFocus?.context;
      return focused != null &&
          find
              .descendant(of: owner, matching: find.byWidget(focused.widget))
              .evaluate()
              .isNotEmpty;
    }

    bool focusInCard() => focusIn(find.byKey(_card));

    expect(focusInCard(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(l.onboardingProgress(1, 3)), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusInCard(), isTrue, reason: 'tab $i left the card');
    }
    // Back on the primary action and forward through the steps.
    for (var i = 0; i < 6 && !focusIn(find.byKey(_next)); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(focusIn(find.byKey(_next)), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(l.onboardingProgress(2, 3)), findsOneWidget);
    expect(focusInCard(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_card), findsNothing);
    expect(
      shell.repository.settings[OnboardingController.settingKey],
      'skipped',
    );
  });

  testWidgets('the highlighted control works and ends the guide', (
    tester,
  ) async {
    final shell = await _pump(tester);
    await _tap(tester, const ValueKey('onboarding-start'));
    await _tap(tester, _addServer);
    expect(find.byKey(_card), findsNothing);
    expect(shell.repository.settings[OnboardingController.settingKey], 'done');
    // The real form opened; nothing was saved for the user.
    expect(find.byType(TextField), findsWidgets);
    expect(shell.repository.servers, isEmpty);
  });

  testWidgets('a target that moves is followed, one that disappears ends it', (
    tester,
  ) async {
    final shell = await _pump(tester, size: const Size(390, 844));
    await _tap(tester, const ValueKey('onboarding-start'));
    await _tap(tester, _next);
    // Compact: the floating button at the bottom.
    final compact = tester.getRect(find.byKey(_addClient));
    _expectHighlighted(tester, find.byKey(_addClient));
    tester.view.physicalSize = const Size(1000, 800);
    await tester.pumpAndSettle();
    // Wide: the button moved into the header.
    final wide = tester.getRect(find.byKey(_addClient));
    expect(wide.top, lessThan(compact.top));
    _expectHighlighted(tester, find.byKey(_addClient));

    // The step's page is replaced: the guide ends instead of pointing at
    // nothing.
    await _tap(tester, _previous);
    _expectHighlighted(tester, find.byKey(_addServer));
    final element = tester.element(find.byKey(_addServer));
    final catalog = find.ancestor(
      of: find.byWidget(element.widget),
      matching: find.byType(Navigator),
    );
    expect(catalog, findsWidgets);
    tester
        .state<NavigatorState>(catalog.first)
        .push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(find.byKey(_card), findsNothing);
    expect(
      shell.repository.settings[OnboardingController.settingKey],
      'skipped',
    );
  });

  testWidgets('an existing workspace never offers the guide', (tester) async {
    final repo = _Repository(
      vpnSource: VpnWorkspace(
        id: 'f' * 32,
        users: [VpnUser(id: 'a' * 32, login: 'phone', name: 'Phone')],
      ).encode(),
    )..servers['a'] = _server('a');
    final shell = await _pump(tester, repository: repo);
    final l = shell.l;
    expect(find.byKey(_card), findsNothing);
    expect(repo.settings[OnboardingController.settingKey], 'existing');

    // From Settings it points at what is there: a server, a client.
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-onboarding')),
      200,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    await _tap(tester, const ValueKey('settings-onboarding'));
    expect(find.text(l.onboardingOpenServerTitle), findsOneWidget);
    _expectHighlighted(tester, find.byKey(const ValueKey('server-a')));
    await _tap(tester, _next);
    expect(find.text(l.onboardingOpenClientTitle), findsOneWidget);
    _expectHighlighted(tester, find.text('Phone'));
    await _tap(tester, _next);
    expect(find.text(l.onboardingBackupTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-restore')), findsNothing);

    // Everything deleted later: still not offered on launch.
    await tester.pumpWidget(const SizedBox());
    repo
      ..servers.clear()
      ..vpnSource = null;
    await _pump(tester, repository: repo);
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('the offer leads to the regular backup restore', (tester) async {
    final shell = await _pump(tester);
    await _tap(tester, const ValueKey('onboarding-restore'));
    expect(find.byKey(_card), findsNothing);
    expect(
      shell.repository.settings[OnboardingController.settingKey],
      'restore',
    );
    expect(find.text(shell.l.backupTitle), findsWidgets);
    expect(
      find.byKey(const ValueKey('backup-import')).hitTestable(),
      findsOneWidget,
    );
    expect(shell.backups.restores, 0);
  });

  for (final size in const [
    Size(390, 844),
    Size(700, 900),
    Size(1000, 800),
    Size(1400, 900),
  ]) {
    for (final textScale in const [1.0, 2.0]) {
      for (final language in [AppLanguage.ru, AppLanguage.en]) {
        testWidgets(
          'every step fits at ${size.width} × text $textScale, $language, '
          'without animations',
          (tester) async {
            final shell = await _pump(
              tester,
              size: size,
              textScale: textScale,
              language: language,
              disableAnimations: true,
            );
            expect(tester.takeException(), isNull);
            await _tap(tester, const ValueKey('onboarding-start'));
            for (var step = 0; step < 3; step++) {
              expect(tester.takeException(), isNull, reason: 'step $step');
              _expectHighlighted(tester, _stepTarget(step, shell.l));
              await _tap(tester, _next);
            }
            expect(find.byKey(_card), findsNothing);
          },
        );
      }
    }
  }
}
