import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/ssh/server_catalog_controller.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:antirkn_manager/sync/sync_diag.dart';
import 'package:antirkn_manager/vpn/vpn_catalog_wiring.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/vpn/missing_on_server_notice.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:antirkn_manager/vpn/vpn_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'network_support.dart';
import 'runner_support.dart';
import 'ssh_support.dart';
import 'vpn_controller_test.dart' as v;

/// RU 2026-12-02 (repeat of the "not on the server, the app sends it by
/// itself" family): a VLESS inbound saved for a server added in the same
/// session was never planned, and nothing said why. Earlier tests stubbed
/// `remote`, `remoteIssue` and `serverIds` apart; in the app they come from
/// the session, the runner and the catalogue list, which can disagree. These
/// tests drive the real catalogue, SSH session and runner through the app's
/// own wiring ([VpnCatalogWiring]).

/// Servers whose list is read from what their vaults saved, as the app's
/// repository does: a session that saves its profile is listed only once
/// the list is read again.
class _Servers implements ServerRepository, RunnerJournalStore {
  final vaults = <String, FakeVault>{};
  final journals = <String, String>{};
  @override
  bool get needsLegacyPassword => false;
  @override
  Future<void> migrateLegacy({String? password}) async {}
  @override
  Future<List<SavedServer>> listServers() async => [
    for (final e in vaults.entries)
      if (e.value.saved case final profile?) SavedServer(e.key, profile, 1),
  ];
  @override
  String newServerId() => 'one';
  @override
  Future<SecretVault> openServer(String id) async => vaults.putIfAbsent(
    id,
    () => FakeVault()
      ..mode = VaultMode.system
      ..unlocked = true,
  );
  @override
  Future<void> deleteServers(
    List<SavedServer> expected, {
    bool detachJumpReferences = false,
  }) async {}
  @override
  Future<String?> readRunnerJournal(String serverId) async =>
      journals[serverId];
  @override
  Future<void> writeRunnerJournal(String serverId, String source) async =>
      journals[serverId] = source;
}

/// One server: runner and 3x-ui answers of [FakeRunnerTransport], VLESS
/// answers of the VPN tests' [v.Remote].
class _Server extends FakeRunnerTransport {
  _Server(v.MemoryVpn store)
    : vless = v.Remote(store),
      super(MemoryRunnerJournal()) {
    installed = true;
    discovery = {
      'failed': false,
      'cliAvailable': true,
      'panels': [
        {
          'source': 'systemd',
          'port': 2053,
          'listen': '127.0.0.1',
          'basePath': '/',
          'tls': false,
          'inbounds': <Object?>[],
        },
      ],
    };
    recoveredAccess = {
      'id': 'e' * 32,
      'port': 2053,
      'username': 'antirkn',
      'password': 'A' * 43,
      'panelVersion': '3.7.0',
      'xrayVersion': '26.7.28',
    };
  }
  final v.Remote vless;

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) {
    final action = request.json['action'] as String;
    final vlessWork =
        action.startsWith('vless_') ||
        action == 'submit' && request.json['kind'] == 'vless_apply' ||
        vless.jobs.containsKey(request.id);
    if (vlessWork) {
      requests.add(request);
      return vless.request(request, cancellation, sudoPassword: sudoPassword);
    }
    return super.request(request, cancellation, sudoPassword: sudoPassword);
  }
}

class _App {
  final servers = _Servers();
  final store = v.MemoryVpn();
  late final server = _Server(store);
  final connector = FakeConnector();
  final lines = <String>[];
  var now = DateTime.utc(2026, 12, 2);
  late final ServerCatalogController catalog;
  late final VpnController vpn;

  Future<void> start() async {
    debugSetSyncDiagSink(DiagnosticSink(enabled: true, output: lines.add));
    connector.connection.runner = server;
    catalog = ServerCatalogController(
      repository: servers,
      connector: connector,
      picker: FakeKeyPicker(),
      reader: TestInventoryReader(() async => testInventory()),
    );
    VpnController? created;
    final wiring = VpnCatalogWiring(catalog: () => catalog, vpn: () => created);
    vpn = created = VpnController(
      repository: store,
      template: () => v.template,
      serverIds: wiring.serverIds,
      remote: wiring.remote,
      remoteIssue: wiring.remoteIssue,
      connectForAction: wiring.connectForAction,
      ensurePanel: wiring.ensurePanel,
      recheckPanel: wiring.recheckPanel,
      waitForRunner: wiring.waitForRunner,
      connectForDeletion: wiring.connectForDeletion,
      timer: (_, _) => Timer(Duration.zero, () {}),
      clock: () => now,
    );
    await catalog.load();
    await vpn.load();
    await vpn.saveUser(VpnUser(id: v.alice, login: 'alice', name: 'Alice'));
  }

  Future<void> dispose() async {
    vpn.dispose();
    catalog.dispose();
    debugSetSyncDiagSink(DiagnosticSink.platform());
  }

  /// "Add server": a new card, its SSH profile saved and connected, the
  /// runner and the 3x-ui panel ready, as the guide leaves them; without
  /// [panel], a server that has no 3x-ui yet.
  Future<SshController> addServer({bool panel = true}) async {
    if (!panel) {
      server.discovery = {
        'failed': false,
        'cliAvailable': false,
        'panels': <Object?>[],
      };
      server.recoveredAccess = null;
    }
    catalog.add();
    final session = catalog.selected!;
    await pumpEventQueue();
    session.host.text = 'one.example';
    session.port.text = '22';
    session.username.text = 'root';
    session.password.text = 'fixture-password-only';
    expect(await session.save(), isTrue);
    final vault = servers.vaults['one']!;
    vault.saved = vault.saved!.withHostKey(connector.key);
    await session.connect();
    expect(session.stage, SshStage.connected);
    expect(await session.runner.ensurePanelReady(), isTrue);
    expect(session.runner.panelVerifiedAt, panel ? isNotNull : isNull);
    return session;
  }

  /// Drops the SSH connection; the next one (made by the app itself) reaches
  /// the same server.
  Future<void> dropConnection() async {
    final previous = connector.connection;
    connector.connection = FakeConnection()..runner = server;
    previous.close();
    await pumpEventQueue();
  }

  Iterable<String> get submittedKinds => server.requests
      .where(
        (r) =>
            r.json['action'] == 'submit' && r.json['kind'] != 'panel_install',
      )
      .map((r) => r.json['kind'] as String);

  String get log => lines.join('\n');
}

final _inboundId = '1' * 32, _secondId = '2' * 32;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('through the app wiring', _wired);
  group('the invariant', _invariant);
  group('the send button', _button);
}

void _wired() {
  late _App app;
  setUp(() async {
    app = _App();
    await app.start();
  });
  tearDown(() => app.dispose());

  test('a server added in this session is sent to at once', () async {
    var busy = false;
    void watch() => busy |= app.catalog.loading || app.catalog.refreshing;
    app.catalog.addListener(watch);
    addTearDown(() => app.catalog.removeListener(watch));
    await app.addServer();
    // Listed as soon as its profile is saved, without the list view, a
    // restart or a progress indicator.
    expect(app.catalog.servers.map((s) => s.id), contains('one'));
    expect(busy, isFalse);
    expect(app.vpn.remote('one'), isNotNull);
    await app.vpn.saveInbound(v.inbound('one', _inboundId));
    // The form's save: the same path as the guide's.
    await app.vpn.prepareAndApply(serverIds: {'one'});
    expect(app.vpn.error, isNull);
    expect(app.submittedKinds, ['vless_apply']);
    expect(app.log, contains('vpn_prepare target=one plan=preview'));
    expect(app.log, isNot(contains('skip=')));
    await app.vpn.reconcile();
    expect(app.vpn.missingOnServer('one'), 0);
  });

  test('a server the list still lacks: the send names why', () async {
    await app.addServer();
    // The list read failed (RU 2026-12-02: no Secret Service): the server
    // stays out of the list, and the send says so instead of nothing.
    app.catalog.servers = const [];
    await app.vpn.saveInbound(v.inbound('one', _inboundId));
    await app.vpn.prepareAndApply(serverIds: {'one'});
    expect(app.vpn.error, 'vpn_server_unknown');
    expect(app.log, contains('vpn_prepare target=one skip=vpn_server_unknown'));
    await app.vpn.reconcile();
    expect(app.vpn.sendsByItself('one'), isFalse);
    expect(app.vpn.sendIssue('one'), 'vpn_server_unknown');
    expect(app.submittedKinds, isEmpty);
    expect(app.log, isNot(contains('skip=no_plans')));
  });

  test(
    'after the SSH connection dropped, the save reconnects and sends',
    () async {
      await app.addServer();
      await app.catalog.load();
      final checks = app.server.panelChecks;
      await app.dropConnection();
      await app.vpn.saveInbound(v.inbound('one', _inboundId));
      await app.vpn.prepareAndApply(serverIds: {'one'});
      expect(app.vpn.error, isNull);
      expect(app.submittedKinds, ['vless_apply']);
      expect(
        app.server.panelChecks,
        greaterThan(checks),
        reason: 'verified again',
      );
      expect(app.vpn.missingOnServer('one'), 0);
    },
  );

  test('a change saved without a connection is sent once it is back', () async {
    await app.addServer();
    await app.catalog.load();
    await app.vpn.saveInbound(v.inbound('one', _inboundId));
    await app.vpn.prepareAndApply(serverIds: {'one'});
    expect(app.submittedKinds, ['vless_apply']);

    app.connector.failWith = (_) => const SshFailure(SshIssue.timeout);
    await app.dropConnection();
    await app.vpn.saveInbound(v.inbound('one', _secondId));
    await app.vpn.prepareAndApply(serverIds: {'one'});
    expect(app.vpn.remote('one'), isNull);
    expect(app.log, contains('vpn_prepare target=one plan=offline'));
    expect(app.vpn.sendsByItself('one'), isTrue);
    expect(app.submittedKinds, ['vless_apply']);

    // The connection is back (the person opens the server); no button.
    app.connector.failWith = null;
    expect(await app.catalog.connectForAction('one'), isTrue);
    await app.catalog.sessionFor('one')!.runner.ensurePanelReady();
    for (var i = 0; i < 5 && app.submittedKinds.length < 2; i++) {
      await app.vpn.reconcile();
      await pumpEventQueue();
    }
    expect(app.submittedKinds, ['vless_apply', 'vless_apply']);
  });

  test('a panel whose first check after its install failed: the inbound '
      'goes once the check passes, without a press', () async {
    final session = await app.addServer(panel: false);
    final runner = session.runner;
    runner.chooseComponents();
    runner.selectPanel(true);
    await runner.preparePanel();
    await runner.applyPanel();
    final id = runner.selected!.id;
    app.server.job = runnerJob(
      id,
      kind: 'panel_install',
      count: 6,
      interval: 1,
      progress: 6,
      status: 'succeeded',
      sequence: 9,
    );
    // The runner now reports the panel it installed.
    app.server.discovery = _Server(app.store).discovery;
    app.server.recoveredAccess = {
      ..._Server(app.store).recoveredAccess!,
      'id': id,
    };
    // Xray is not running yet when the app checks the new panel.
    app.server.panelIssue = 'panel_not_ready';
    await runner.pollActiveJob();
    // The session checks its privileges again and reads the panels anew.
    await pumpEventQueue();
    expect(runner.panelAccess?.id, id);
    expect(runner.panelVerifiedAt, isNull);
    expect(runner.panelLoginRequired, isFalse);
    expect(app.vpn.remoteIssue?.call('one'), 'vpn_panel_not_ready');

    // The form's save checks the panel once more; it still fails.
    await app.vpn.saveInbound(v.inbound('one', _inboundId));
    await app.vpn.prepareAndApply(serverIds: {'one'});
    expect(app.vpn.error, 'vpn_panel_not_ready');
    expect(app.vpn.sendsByItself('one'), isTrue);
    await app.vpn.reconcile();
    expect(
      app.log,
      contains(
        'vpn_panel_recheck server=one issue=vpn_panel_not_ready '
        'result=false',
      ),
    );
    expect(app.vpn.sendIssue('one'), 'vpn_panel_not_ready');
    expect(app.submittedKinds, isEmpty);

    // Xray is up now; nobody presses anything.
    app.server.panelIssue = null;
    for (var i = 0; i < 6 && app.submittedKinds.isEmpty; i++) {
      app.now = app.now.add(const Duration(seconds: 15));
      await app.vpn.reconcile();
      await pumpEventQueue();
    }
    expect(
      app.log,
      contains(
        'vpn_panel_recheck server=one issue=vpn_panel_not_ready '
        'result=true',
      ),
    );
    expect(app.submittedKinds, ['vless_apply']);
    expect(app.log, isNot(contains('vpn_panel_login')));
  });

  test('a runner busy with a REALITY check delays the send, no more', () async {
    final session = await app.addServer();
    await app.catalog.load();
    final gate = app.server.gates['reality_scan'] = Completer<void>();
    final scan = session.runner.scanReality('example.com:443', 'example.com');
    await pumpEventQueue();
    expect(app.vpn.remoteIssue?.call('one'), 'vpn_runner_busy');
    await app.vpn.saveInbound(v.inbound('one', _inboundId));
    final send = app.vpn.prepareAndApply(serverIds: {'one'});
    await pumpEventQueue();
    expect(app.submittedKinds, isEmpty);
    gate.complete();
    await scan;
    await send;
    expect(app.vpn.error, isNull);
    expect(app.submittedKinds, ['vless_apply']);
  });
}

/// A target state: its server record, whether the catalogue lists it, and
/// what its connection says.
typedef _State = ({
  String name,
  Map<String, dynamic>? record,
  bool listed,
  bool connected,
  String? issue,
  bool serviceMode,
});

_State _state(
  String name, {
  Map<String, dynamic>? record,
  bool listed = true,
  bool connected = true,
  String? issue,
  bool serviceMode = false,
}) => (
  name: name,
  record: record,
  listed: listed,
  connected: connected,
  issue: issue,
  serviceMode: serviceMode,
);

/// Whatever state a target is in, a send of it is planned or says why, and
/// the promise "the app sends it by itself" matches what the automatic pass
/// does. A new branch in planning that drops a target silently fails here.
void _invariant() {
  final read = DateTime.utc(2026, 12, 2).toIso8601String();
  Map<String, dynamic> readBack([Map<String, dynamic> extra = const {}]) => {
    'verifiedAt': read,
    'observed': <Object?>[],
    'panelId': v.panel,
    'identity': 'identity-one',
    ...extra,
  };
  final states = <_State>[
    _state('no record'),
    _state('read, without the resource', record: readBack()),
    _state('paused before anything was sent', record: {'paused': true}),
    _state(
      'a conflict, paused (2026-09-20)',
      record: readBack({'error': 'vpn_conflict', 'paused': true}),
    ),
    _state(
      'a stale pending marker',
      record: readBack({
        'pending': {'id': 'f' * 32, 'startedAt': '2026-01-01T00:00:00Z'},
      }),
    ),
    _state('service mode', serviceMode: true),
    _state('the catalogue list lacks the server', listed: false),
    _state('no connection', connected: false),
    for (final issue in vpnRemoteIssues)
      _state('connected, $issue', connected: false, issue: issue),
    _state(
      'no connection, sent before',
      connected: false,
      issue: 'vpn_panel_login',
      record: readBack(),
    ),
  ];

  for (final state in states) {
    for (final background in [false, true]) {
      final how = background ? 'automatic' : 'the button';
      test('${state.name}, $how', () async {
        final lines = <String>[];
        debugSetSyncDiagSink(DiagnosticSink(enabled: true, output: lines.add));
        addTearDown(() => debugSetSyncDiagSink(DiagnosticSink.platform()));
        final store = v.MemoryVpn();
        final remote = v.Remote(store);
        final c = v.controller(
          store,
          {if (state.connected) 'one': remote},
          serverIds: () => state.listed ? ['one'] : const <String>[],
          remoteIssue: (_) => state.connected ? null : state.issue,
          connectForAction: (_) async => false,
        );
        addTearDown(c.dispose);
        await v.setup(c);
        if (state.record != null || state.serviceMode) {
          c.workspace = c.workspace.copy(
            servers: {...c.workspace.servers, 'one': ?state.record},
            serviceMode: state.serviceMode
                ? {
                    'one': ServerServiceMode(
                      state: ServerServiceState.active,
                      since: DateTime.utc(2026, 12, 1),
                    ),
                  }
                : null,
          );
        }
        final status = c.sendStatus('one');
        await c.prepareAndApply(serverIds: {'one'}, background: background);
        // The invariant covers what the notice offers to send; a server in
        // service mode offers nothing (its own flow sends its protocols).
        if (status is SendNothing) return;
        final planned = lines.any(
          (l) => l.contains('vpn_prepare target=one plan='),
        );
        expect(
          planned ||
              c.prepareError('one') != null ||
              (background ? c.serverSyncIssue : c.error) != null,
          isTrue,
          reason: 'neither planned nor a reason: ${lines.join(' | ')}',
        );
        expect(lines.join('\n'), isNot(contains('vpn_apply invariant')));
        // A target the app does not promise to send says why.
        if (!status.sendsByItself) {
          expect(status.blocker, isNotNull, reason: '$status');
        }
      });
    }
    test('${state.name}: the promise holds for the automatic pass', () async {
      final store = v.MemoryVpn();
      final remote = v.Remote(store);
      final c = v.controller(
        store,
        {if (state.connected) 'one': remote},
        serverIds: () => state.listed ? ['one'] : const <String>[],
        remoteIssue: (_) => state.connected ? null : state.issue,
        connectForAction: (_) async => false,
      );
      addTearDown(c.dispose);
      await v.setup(c);
      if (state.record case final record?) {
        c.workspace = c.workspace.copy(
          servers: {...c.workspace.servers, 'one': record},
        );
      }
      final status = c.sendStatus('one');
      await c.reconcile();
      await c.reconcile();
      if (status is SendReady) {
        // Promised: sent, or held for a reason the notice shows.
        expect(
          remote.submissions.isNotEmpty ||
              c.missingOnServer('one') == 0 ||
              c.sendIssue('one') != null,
          isTrue,
          reason: 'promised, neither sent nor explained',
        );
      }
      if (status is SendBlocked) {
        expect(remote.submissions, isEmpty);
        if (!status.selfHealing) {
          expect(c.sendsByItself('one'), isFalse);
        }
      }
    });
  }
}

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Scaffold(body: child),
);

/// "Send to server" never does nothing: a send stopped before planning
/// (runner not ready, 3x-ui check failed, panel unknown) says why.
void _button() {
  testWidgets('a refused 3x-ui check names its reason', (tester) async {
    final lines = <String>[];
    debugSetSyncDiagSink(DiagnosticSink(enabled: true, output: lines.add));
    addTearDown(() => debugSetSyncDiagSink(DiagnosticSink.platform()));
    final store = v.MemoryVpn();
    final c = v.controller(
      store,
      const {},
      serverIds: () => ['one'],
      remoteIssue: (_) => 'vpn_panel_not_ready',
    );
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await v.setup(c);
      await c.saveInbound(v.inbound('one', _inboundId));
    });
    var asked = 0;
    await tester.pumpWidget(
      _app(
        MissingOnServerNotice(
          controller: c,
          target: 'one',
          authorize: () async {
            asked++;
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l = lookupAppLocalizations(const Locale('en'));
    final reason = vpnMessage(l, 'vpn_panel_not_ready');
    await tester.tap(find.byKey(const ValueKey('vpn-send-one')));
    await tester.pumpAndSettle();
    expect(asked, 1);
    expect(c.sendIssue('one'), 'vpn_panel_not_ready');
    expect(
      find.descendant(of: find.byType(SnackBar), matching: find.text(reason)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('vpn-missing-one')),
        matching: find.textContaining(reason),
      ),
      findsOneWidget,
    );
    expect(
      lines.join('\n'),
      contains('vpn_send target=one authorize=vpn_panel_not_ready'),
    );
  });

  testWidgets('a server the list lacks is not promised', (tester) async {
    final store = v.MemoryVpn();
    final c = v.controller(store, {
      'one': v.Remote(store),
    }, serverIds: () => const <String>[]);
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await v.setup(c);
      await c.saveInbound(v.inbound('one', _inboundId));
    });
    await tester.pumpWidget(
      _app(MissingOnServerNotice(controller: c, target: 'one')),
    );
    await tester.pumpAndSettle();
    final l = lookupAppLocalizations(const Locale('en'));
    final notice = find.byKey(const ValueKey('vpn-missing-one'));
    expect(
      find.descendant(
        of: notice,
        matching: find.textContaining(
          l.vpnMissingNoticeBlocked(c.missingOnServer('one')),
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: notice,
        matching: find.textContaining(l.vpnServerUnknown),
      ),
      findsOneWidget,
    );
    expect(
      missingOnServerText(l, c, 'one'),
      startsWith(l.vpnMissingOnServerBlocked),
    );
  });
}
