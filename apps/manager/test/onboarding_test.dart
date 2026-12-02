import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'dart:convert';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/language_controller.dart';
import 'package:antirkn_manager/main.dart';
import 'package:antirkn_manager/onboarding/onboarding_controller.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antirkn_manager/sync/auto_sync_controller.dart';

import 'auto_sync_test.dart' show Settings;
import 'google_account_test.dart' show AccountService;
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
const _close = ValueKey('app-coach-close');
const _later = ValueKey('onboarding-later');
const _next = ValueKey('onboarding-next');
const _previous = ValueKey('onboarding-previous');
const _addServer = ValueKey('server-add');
const _addClient = ValueKey('vpn-user-add');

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
  GoogleAccountService? google,
  AutoSyncController? sync,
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
      googleAccount: google,
      autoSync: sync,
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

VlessInbound _inbound(String server) => VlessInbound(
  serverId: server,
  spec: {
    ...VlessInbound.defaults(),
    'id': '1' * 32,
    'endpoint': '203.0.113.1',
    'sni': 'example.com',
    'target': 'example.com:443',
  },
);

/// A saved server with VLESS ready for clients, and [users].
_Repository _withProtocol({List<VpnUser> users = const []}) => _Repository(
  vpnSource: VpnWorkspace(
    id: 'f' * 32,
    inbounds: [_inbound('a')],
    users: users,
  ).encode(),
)..servers['a'] = _server('a');

/// The highlighted control: on screen, reachable through the veil, not
/// covered by the card; the navigation under the veil is not reachable.
void _expectHighlighted(
  WidgetTester tester,
  Finder target, {
  bool navigationVeiled = true,
}) {
  final screen = Offset.zero & tester.view.physicalSize;
  final card = tester.getRect(find.byKey(_card));
  final rect = tester.getRect(target);
  expect(screen.inflate(0.5).contains(card.topLeft), isTrue);
  expect(screen.inflate(0.5).contains(card.bottomRight), isTrue);
  expect(card.overlaps(rect), isFalse, reason: 'card $card covers $rect');
  expect(target.hitTestable(), findsOneWidget);
  if (navigationVeiled) {
    expect(find.byIcon(Icons.people_outline).hitTestable(), findsNothing);
  }
}

/// Text of the coach card (a step title can match a field's label).
Finder _inCard(String text) =>
    find.descendant(of: find.byKey(_card), matching: find.text(text));

Finder _field(String key) => find.byKey(ValueKey(key));

/// How the guide was left, as saved on this device.
String? _outcome(Map<String, String> settings) =>
    switch (settings[OnboardingController.settingKey]) {
      final String value =>
        (jsonDecode(value) as Map<String, Object?>)['outcome'] as String?,
      null => null,
    };

Future<void> _tap(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

Future<void> _openSettingsGuide(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.tune));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.byKey(const ValueKey('settings-onboarding')),
    200,
    scrollable: find.byType(Scrollable).hitTestable().first,
  );
  await _tap(tester, const ValueKey('settings-onboarding'));
}

/// Presses Skip stage until the card names [phase].
Future<void> _skipTo(WidgetTester tester, String phase) async {
  Finder named() => find.descendant(
    of: find.byKey(_card),
    matching: find.textContaining('$phase · '),
  );
  for (var i = 0; i < 6 && named().evaluate().isEmpty; i++) {
    await _tap(tester, _skip);
  }
  expect(named(), findsOneWidget);
}

bool _focusIn(Finder owner) {
  final focused = FocusManager.instance.primaryFocus?.context;
  return focused != null &&
      find
          .descendant(of: owner, matching: find.byWidget(focused.widget))
          .evaluate()
          .isNotEmpty;
}

void main() {
  for (final language in [AppLanguage.ru, AppLanguage.en]) {
    testWidgets('a clean launch guides through the server form: $language', (
      tester,
    ) async {
      final shell = await _pump(tester, language: language);
      final l = shell.l;
      expect(_inCard(l.onboardingInviteTitle), findsOneWidget);
      expect(find.byKey(_later), findsOneWidget);
      expect(find.text(l.onboardingWithoutAccount), findsNothing);

      await _tap(tester, const ValueKey('onboarding-start'));
      expect(_inCard(l.onboardingAddServerTitle), findsOneWidget);
      _expectHighlighted(tester, find.byKey(_addServer));

      // The real button opens the real form; the guide moves into it.
      await _tap(tester, _addServer);
      expect(_inCard(l.onboardingHostTitle), findsOneWidget);
      _expectHighlighted(tester, _field('ssh-host'));
      expect(_focusIn(_field('ssh-host')), isTrue);
      // Next waits for the address.
      expect(tester.widget<FilledButton>(find.byKey(_next)).onPressed, isNull);
      await tester.enterText(_field('ssh-host'), '203.0.113.10');
      await tester.pump();
      await _tap(tester, _next);
      expect(_inCard(l.onboardingPortTitle), findsOneWidget);
      expect(_focusIn(_field('ssh-port')), isTrue);

      // Enter moves on like in any form, and the guide follows focus.
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      expect(_inCard(l.onboardingUserTitle), findsOneWidget);
      // A tap on another field of the form (one the card does not cover)
      // moves the guide there; Back walks the fields in reverse.
      await tester.tap(_field('ssh-password'));
      await tester.pumpAndSettle();
      expect(_inCard(l.onboardingPasswordTitle), findsOneWidget);
      await _tap(tester, _previous);
      expect(_inCard(l.onboardingAuthTitle), findsOneWidget);
      await _tap(tester, _previous);
      expect(_inCard(l.onboardingUserTitle), findsOneWidget);
      await tester.enterText(_field('ssh-user'), 'root');
      await tester.pump();
      await _tap(tester, _next);
      expect(_inCard(l.onboardingAuthTitle), findsOneWidget);
      await _tap(tester, _next);
      expect(_inCard(l.onboardingPasswordTitle), findsOneWidget);
      await tester.enterText(_field('ssh-password'), 'test-only');
      await tester.pump();
      await _tap(tester, _next);
      expect(_inCard(l.onboardingConnectTitle), findsOneWidget);
      _expectHighlighted(tester, find.byKey(const ValueKey('ssh-connect')));
      expect(find.byKey(_previous), findsOneWidget);
      await _tap(tester, _previous);
      expect(_inCard(l.onboardingPasswordTitle), findsOneWidget);

      // Closing leaves the form as it was and saves nothing.
      await _tap(tester, _close);
      expect(find.byKey(_card), findsNothing);
      expect(_outcome(shell.repository.settings), 'closed');
      expect(shell.repository.servers, isEmpty);
      expect(
        tester.widget<TextField>(_field('ssh-host')).controller!.text,
        '203.0.113.10',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a server saved after the old one was deleted moves on', (
    tester,
  ) async {
    // Closed at the server stage with one server, which was deleted since.
    final repo = _Repository()
      ..settings[OnboardingController.settingKey] = jsonEncode({
        'outcome': 'closed',
        'stage': 'server',
        'base': [1, 0, 0],
      });
    final shell = await _pump(tester, repository: repo);
    final l = shell.l;
    await _openSettingsGuide(tester);
    await tester.tap(find.byIcon(Icons.dns_outlined).first);
    await tester.pumpAndSettle();
    expect(_inCard(l.onboardingAddServerTitle), findsOneWidget);
    await _tap(tester, _addServer);
    await tester.enterText(_field('ssh-host'), '203.0.113.10');
    await tester.enterText(_field('ssh-user'), 'root');
    await tester.enterText(_field('ssh-password'), 'test-only');
    await tester.pump();
    await _tap(tester, const ValueKey('ssh-connect'));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(_card),
        matching: find.textContaining('${l.onboardingPhaseConnection} · '),
      ),
      findsOneWidget,
    );
    expect(
      (jsonDecode(repo.settings[OnboardingController.settingKey]!)
          as Map<String, Object?>)['base'],
      [0, 0, 0],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('close from the offer, a step, a field and the pause note', (
    tester,
  ) async {
    for (final stop in ['offer', 'step', 'field', 'paused']) {
      final shell = await _pump(tester, repository: _Repository());
      if (stop != 'offer') {
        await _tap(tester, const ValueKey('onboarding-start'));
      }
      if (stop == 'field' || stop == 'paused') await _tap(tester, _addServer);
      if (stop == 'paused') {
        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('onboarding-paused')), findsOneWidget);
      }
      await _tap(tester, stop == 'offer' ? _later : _close);
      expect(find.byKey(_card), findsNothing, reason: stop);
      expect(_outcome(shell.repository.settings), 'closed', reason: stop);
      expect(shell.repository.servers, isEmpty, reason: stop);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('Skip stage goes to the next stage, not out of the guide', (
    tester,
  ) async {
    final shell = await _pump(tester);
    final l = shell.l;
    await _tap(tester, const ValueKey('onboarding-start'));
    await _tap(tester, _addServer);
    expect(_inCard(l.onboardingHostTitle), findsOneWidget);
    expect(find.text(l.onboardingSkipStage), findsOneWidget);
    await _tap(tester, _skip);
    // The connection stage needs a saved server: it leads back to the list.
    expect(find.byKey(_card), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_card),
        matching: find.textContaining('${l.onboardingPhaseConnection} · '),
      ),
      findsOneWidget,
    );
    expect(shell.repository.servers, isEmpty);
  });

  testWidgets('Back and Escape pause; the app stays usable; Continue goes on', (
    tester,
  ) async {
    final shell = await _pump(tester);
    final l = shell.l;
    await _tap(tester, const ValueKey('onboarding-start'));
    await _tap(tester, _addServer);
    await tester.enterText(_field('ssh-host'), '203.0.113.10');
    await tester.pump();
    await _tap(tester, _next);
    expect(_inCard(l.onboardingPortTitle), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('onboarding-paused')), findsOneWidget);
    // No veil: the rest of the app takes input again.
    expect(find.byIcon(Icons.people_outline).hitTestable(), findsOneWidget);
    expect(_field('ssh-user').hitTestable(), findsOneWidget);
    await _tap(tester, const ValueKey('onboarding-continue'));
    expect(_inCard(l.onboardingPortTitle), findsOneWidget);
    _expectHighlighted(tester, _field('ssh-port'));

    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('onboarding-paused')), findsOneWidget);
    expect(_outcome(shell.repository.settings), 'running');
  });

  testWidgets('Settings reopen the guide; it starts from the menu it is in', (
    tester,
  ) async {
    final shell = await _pump(tester);
    final l = shell.l;
    await _tap(tester, _later);
    await _openSettingsGuide(tester);
    // On Settings with no server: the guide points at the Servers section.
    expect(_inCard(l.onboardingNavigateTitle(l.server)), findsOneWidget);
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();
    expect(_inCard(l.onboardingAddServerTitle), findsOneWidget);
    _expectHighlighted(tester, find.byKey(_addServer));

    // A later launch does not offer it again; the run it left comes back
    // as the paused note.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, repository: shell.repository);
    expect(find.byKey(const ValueKey('onboarding-invite')), findsNothing);
    expect(find.byKey(const ValueKey('onboarding-paused')), findsOneWidget);
  });

  testWidgets('a client is guided through the form dialog above it', (
    tester,
  ) async {
    final repo = _withProtocol();
    final shell = await _pump(tester, repository: repo);
    final l = shell.l;
    expect(find.byKey(_card), findsNothing);
    expect(_outcome(repo.settings), 'existing');
    await _openSettingsGuide(tester);
    // A finished guide starts over: the stages already done here are
    // skipped one by one.
    await _skipTo(tester, l.onboardingPhaseClient);
    expect(_inCard(l.onboardingNavigateTitle(l.vpnUsers)), findsOneWidget);
    await tester.tap(find.byIcon(Icons.people_outline));
    await tester.pumpAndSettle();
    expect(_inCard(l.onboardingAddClientTitle), findsOneWidget);
    _expectHighlighted(tester, find.byKey(_addClient));

    await _tap(tester, _addClient);
    // The dialog's field, highlighted above the dialog route.
    expect(_inCard(l.onboardingClientNameTitle), findsOneWidget);
    _expectHighlighted(tester, _field('vpn-user-name'));
    expect(_focusIn(_field('vpn-user-name')), isTrue);
    await tester.enterText(_field('vpn-user-name'), 'Phone');
    await _tap(tester, _next);
    expect(_inCard(l.onboardingClientSaveTitle), findsOneWidget);
    _expectHighlighted(tester, find.byKey(const ValueKey('vpn-user-save')));

    // Closing does not submit the form.
    await _tap(tester, _close);
    expect(find.byKey(_card), findsNothing);
    expect(find.byKey(const ValueKey('vpn-user-save')), findsOneWidget);
    expect(
      VpnWorkspace.decode(repo.vpnSource!).users.where((u) => !u.deleted),
      isEmpty,
    );
  });

  for (final size in const [Size(390, 844), Size(1000, 800)]) {
    testWidgets('the guide ends at the client card: ${size.width}', (
      tester,
    ) async {
      final repo = _withProtocol(
        users: [VpnUser(id: 'a' * 32, login: 'phone', name: 'Phone')],
      );
      // A run closed at the client stage, begun before the client existed.
      repo.settings[OnboardingController.settingKey] = jsonEncode({
        'outcome': 'closed',
        'stage': 'client',
        'base': [1, 1, 0],
      });
      final shell = await _pump(
        tester,
        repository: repo,
        size: size,
        // The saved mark is there from the start: wait for the client and
        // for the workspace to settle.
        until: () =>
            find.text('Phone', skipOffstage: false).evaluate().isNotEmpty &&
            find
                .byWidgetPredicate(
                  (w) =>
                      w is AppBusyLine && w.busy ||
                      w is AppBusyOverlay && w.busy ||
                      w is AppBusyIcon,
                  skipOffstage: false,
                )
                .evaluate()
                .isEmpty,
      );
      final l = shell.l;
      expect(find.byKey(_card), findsNothing);
      await _openSettingsGuide(tester);
      await tester.tap(find.byIcon(Icons.people_outline));
      await tester.pumpAndSettle();
      expect(_inCard(l.onboardingOpenClientTitle), findsOneWidget);
      _expectHighlighted(tester, find.text('Phone'));
      await tester.tap(find.text('Phone'));
      await tester.pumpAndSettle();
      // No Drive publication here: the card says where the QR comes from.
      expect(_inCard(l.onboardingPublishingTitle), findsOneWidget);
      await _tap(tester, const ValueKey('onboarding-done'));
      expect(find.byKey(_card), findsNothing);
      expect(_outcome(repo.settings), 'done');
    });
  }

  testWidgets('everything deleted later still does not offer it', (
    tester,
  ) async {
    final repo = _Repository()..servers['a'] = _server('a');
    await _pump(tester, repository: repo);
    expect(_outcome(repo.settings), 'existing');
    await tester.pumpWidget(const SizedBox());
    repo.servers.clear();
    await _pump(tester, repository: repo);
    expect(find.byKey(_card), findsNothing);
  });

  for (final size in const [
    Size(390, 844),
    Size(700, 900),
    Size(1000, 800),
    Size(1400, 900),
  ]) {
    for (final textScale in const [1.0, 2.0]) {
      for (final language in [AppLanguage.ru, AppLanguage.en]) {
        testWidgets('steps fit at ${size.width} × text $textScale, $language, '
            'without animations', (tester) async {
          final shell = await _pump(
            tester,
            size: size,
            textScale: textScale,
            language: language,
            disableAnimations: true,
          );
          expect(tester.takeException(), isNull);
          await _tap(tester, const ValueKey('onboarding-start'));
          _expectHighlighted(tester, find.byKey(_addServer));
          await _tap(tester, _addServer);
          for (final field in ['ssh-host', 'ssh-port', 'ssh-user']) {
            expect(tester.takeException(), isNull, reason: field);
            _expectHighlighted(tester, _field(field));
            if (field == 'ssh-host') {
              await tester.enterText(_field(field), '203.0.113.10');
              await tester.pump();
            }
            await _tap(tester, _next);
          }
          expect(_inCard(shell.l.onboardingAuthTitle), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('the guide starts with the Google account', (tester) async {
    final account = AccountService();
    final sync = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => _QuietSession(),
      apply: (_) async => false,
    );
    final shell = await _pump(tester, google: account, sync: sync);
    final l = shell.l;
    await _tap(tester, const ValueKey('onboarding-start'));
    expect(_inCard(l.onboardingNavigateTitle(l.settings)), findsOneWidget);
    expect(find.text(l.onboardingWithoutAccount), findsOneWidget);
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(_inCard(l.onboardingAccountTitle), findsOneWidget);
    _expectHighlighted(
      tester,
      find.byKey(const ValueKey('settings-status')),
      navigationVeiled: false,
    );
    await _tap(tester, const ValueKey('settings-status'));
    _expectHighlighted(
      tester,
      find.byKey(const ValueKey('google-drive-sign-in')),
      navigationVeiled: false,
    );
    await _tap(tester, const ValueKey('google-drive-sign-in'));
    // The sign-in button inside the dialog.
    _expectHighlighted(
      tester,
      find.byKey(const ValueKey('google-sign-in')),
      navigationVeiled: false,
    );
    await tester.tap(find.byKey(const ValueKey('google-sign-in')));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(_inCard(l.onboardingAccountCloseTitle), findsOneWidget);
    await tester.tap(find.text(l.networkClose));
    await tester.pumpAndSettle();
    // Signed in, the cloud had nothing: on to the server.
    expect(_inCard(l.onboardingNavigateTitle(l.server)), findsOneWidget);
    expect(sync.account, isNotNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(sync.stop);
    sync.dispose();
  });

  testWidgets('the account step can be passed by', (tester) async {
    final account = AccountService();
    final sync = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => _QuietSession(),
      apply: (_) async => false,
    );
    final shell = await _pump(tester, google: account, sync: sync);
    await _tap(tester, const ValueKey('onboarding-start'));
    expect(find.text(shell.l.onboardingWithoutAccount), findsOneWidget);
    await _tap(tester, _skip);
    expect(_inCard(shell.l.onboardingAddServerTitle), findsOneWidget);
    _expectHighlighted(tester, find.byKey(_addServer));
    expect(account.account, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(sync.stop);
    sync.dispose();
  });
}

/// A cloud with nothing to receive.
final class _QuietSession implements AutoSyncSession {
  @override
  Future<AutoSyncResult> exchange({
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
    bool forceRecovery = false,
    bool enter = false,
  }) async => const AutoSyncResult();

  @override
  Future<AutoSyncResult> resolve(
    SyncDivergenceChoice choice, {
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
  }) async => const AutoSyncResult();

  @override
  Future<void> close() async {}
}
