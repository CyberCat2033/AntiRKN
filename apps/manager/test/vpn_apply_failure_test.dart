import 'dart:async';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/ssh/server_catalog.dart';
import 'package:antirkn_manager/ssh/server_catalog_controller.dart';
import 'package:antirkn_manager/sync/sync_diag.dart';
import 'package:antirkn_manager/vpn/adopt_resource.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:antirkn_manager/vpn/vpn_plan_view.dart';
import 'package:antirkn_manager/vpn/vpn_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'network_support.dart';
import 'ssh_harden_access_test.dart' show profile;
import 'ssh_support.dart';
import 'vpn_controller_test.dart' as v;

const _template =
    '{"proxies":[],"proxy-groups":[{"name":"ALL","type":"select","include-all-proxies":true}],"rules":["MATCH,ALL"]}';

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

class _Repo implements VpnRepository, ServerRepository {
  String? source;
  int revision = 0;
  final servers = <String, SshProfile>{};
  @override
  Future<VpnStoredDocument> readVpn() async =>
      VpnStoredDocument(source, revision);
  @override
  Future<int> writeVpn(String source, {required int expectedRevision}) async {
    this.source = source;
    return ++revision;
  }

  @override
  bool get needsLegacyPassword => false;
  @override
  Future<void> migrateLegacy({String? password}) async {}
  @override
  Future<List<SavedServer>> listServers() async => [
    for (final e in servers.entries) SavedServer(e.key, e.value, 1),
  ];
  @override
  String newServerId() => 'x';
  @override
  Future<SecretVault> openServer(String id) async => FakeVault()
    ..unlocked = true
    ..mode = VaultMode.system
    ..saved = servers[id];
  @override
  Future<void> deleteServers(
    List<SavedServer> expected, {
    bool detachJumpReferences = false,
  }) async {}
}

VpnController _vpn(_Repo repo, {String? Function(String)? issue}) =>
    VpnController(
      repository: repo,
      remote: (_) => null,
      remoteIssue: issue,
      template: () => _template,
      timer: (_, _) => Timer(Duration.zero, () {}),
    );

void main() {
  late List<String> lines;
  setUp(() {
    lines = [];
    debugSetSyncDiagSink(DiagnosticSink(enabled: true, output: lines.add));
  });
  tearDown(() => debugSetSyncDiagSink(DiagnosticSink.platform()));

  test('save and apply without a connection logs why, codes only', () async {
    final vpn = _vpn(_Repo(), issue: (_) => 'vpn_panel_login');
    addTearDown(vpn.dispose);
    await vpn.load();
    await saveAndApply(
      vpn,
      target: 'a',
      save: () => vpn.saveInbound(_inbound('a')),
    );
    expect(vpn.error, 'vpn_panel_required');
    // The never-sent target's notice carries the reason too.
    expect(vpn.sendIssue('a'), 'vpn_panel_required');
    expect(
      lines,
      containsAll([
        contains('vpn_prepare target=a no_remote issue=vpn_panel_login'),
        contains('vpn_prepare target=a panel_missing'),
        contains('vpn_run fail code=vpn_panel_required'),
        contains('vpn_apply skip=prepare_issue background=false'),
      ]),
    );
    expect(lines.join('\n'), isNot(contains('203.0.113.1')));
  });

  group('a clean server whose runner is busy', () {
    // RU 2026-12-01: the inbound was saved while the SNI search still
    // checked finalists on the server. `remote` refused the busy runner,
    // a clean server has no panel id to plan with offline, and the save
    // failed with `vpn_panel_required`: the inbound never left the phone.
    late v.MemoryVpn store;
    late v.Remote server;
    late VpnController vpn;
    late int busyFor;
    var waits = 0;
    setUp(() async {
      store = v.MemoryVpn();
      server = v.Remote(store);
      waits = 0;
      String? issue(String id) => busyFor > 0 ? 'vpn_runner_busy' : null;
      vpn = VpnController(
        repository: store,
        template: () => v.template,
        serverIds: () => ['one'],
        remote: (id) => issue(id) != null
            ? null
            : VpnRemote(
                transport: server,
                panelId: v.panel,
                identity: 'host|key',
                observationKey: 'host|key',
              ),
        remoteIssue: issue,
        // Each wait outlasts one runner operation; the next may start.
        waitForRunner: (_) async {
          waits++;
          busyFor--;
        },
        timer: (_, _) => Timer(Duration.zero, () {}),
      );
      await vpn.load();
      await vpn.saveUser(VpnUser(id: v.alice, login: 'alice', name: 'Alice'));
    });
    tearDown(() => vpn.dispose());

    test('the save waits for the runner and sends the inbound', () async {
      busyFor = 2;
      await saveAndApply(
        vpn,
        target: 'one',
        save: () => vpn.saveInbound(v.inbound('one', '1' * 32)),
        added: true,
      );
      expect(waits, 2);
      expect(vpn.error, isNull);
      expect(vpn.neverSent('one'), isFalse);
      expect(server.submissions, hasLength(1));
    });

    test('a runner that stays busy says so, not "panel required"', () async {
      busyFor = 1000;
      await saveAndApply(
        vpn,
        target: 'one',
        save: () => vpn.saveInbound(v.inbound('one', '1' * 32)),
        added: true,
      );
      expect(waits, 5);
      expect(vpn.error, 'vpn_runner_busy');
      expect(vpn.sendIssue('one'), 'vpn_runner_busy');
      expect(server.submissions, isEmpty);
      // The inbound is kept on the device for the next send.
      expect(vpn.workspace.inbounds, hasLength(1));
    });
  });

  test('a background apply issue is logged', () async {
    final vpn = _vpn(_Repo());
    addTearDown(vpn.dispose);
    await vpn.load();
    await vpn.saveInbound(_inbound('a'));
    await vpn.prepareAndApply(serverIds: {'a'}, background: true);
    expect(vpn.serverSyncIssue, 'vpn_panel_required');
    expect(lines, contains(contains('vpn_sync_issue code=vpn_panel_required')));
  });

  test(
    'an app-started refresh keeps the error the person has not seen',
    () async {
      final vpn = _vpn(_Repo());
      addTearDown(vpn.dispose);
      await vpn.load();
      await vpn.saveInbound(_inbound('a'));
      await vpn.prepareAndApply(serverIds: {'a'});
      expect(vpn.error, 'vpn_panel_required');
      await vpn.refreshProfiles(keepError: true);
      expect(vpn.error, 'vpn_panel_required');
      // A refresh whose caller checks the error afterwards (sync and
      // publish after a template edit) starts clean.
      await vpn.refreshProfiles();
      expect(vpn.error, isNull);
      await vpn.prepareAndApply(serverIds: {'a'});
      expect(vpn.error, 'vpn_panel_required');
      // The person's own next action starts clean.
      await vpn.saveInbound(_inbound('a'));
      expect(vpn.error, isNull);
    },
  );

  for (final width in [390.0, 1000.0]) {
    testWidgets('the apply error appears on the server page at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final repo = _Repo()..servers['a'] = profile('a');
      final catalog = ServerCatalogController(
        repository: repo,
        connector: FakeConnector(),
        picker: FakeKeyPicker(),
        reader: TestInventoryReader(() async => testInventory()),
      );
      final vpn = _vpn(repo);
      addTearDown(vpn.dispose);
      await catalog.load();
      await tester.runAsync(() async {
        await vpn.load();
        await vpn.saveInbound(_inbound('a'));
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.create(Brightness.light),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ServerCatalog(
              controller: catalog,
              vpn: vpn,
              motion: MotionPreference.off,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('server-a')));
      await tester.pumpAndSettle();
      expect(find.byType(VpnPlanView), findsWidgets);
      final l = lookupAppLocalizations(const Locale('en'));
      final text = vpnMessage(l, 'vpn_panel_required');
      expect(find.text(text), findsNothing);
      await tester.runAsync(() => vpn.prepareAndApply(serverIds: {'a'}));
      await tester.pumpAndSettle();
      expect(vpn.error, 'vpn_panel_required');
      expect(find.text(text), findsWidgets);
      // A protocol page (a nested page) shows it as well.
      await tester.tap(find.text('VLESS').first);
      await tester.pumpAndSettle();
      await tester.runAsync(() => vpn.saveInbound(_inbound('a')));
      await tester.pumpAndSettle();
      expect(find.text(text), findsNothing);
      await tester.runAsync(() => vpn.prepareAndApply(serverIds: {'a'}));
      await tester.pumpAndSettle();
      expect(find.text(text), findsWidgets);
      // The sessions' periodic timers end with the catalog.
      await tester.pumpWidget(const SizedBox());
      catalog.dispose();
    });
  }
}
