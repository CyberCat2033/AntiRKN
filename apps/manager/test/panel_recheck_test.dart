import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/sync/sync_diag.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'vpn_controller_test.dart' as v;

/// RU 2026-12-02 (group B of the "not on the server" repeat): the 3x-ui
/// check was reset (the SSH session dropped, the panels were read again)
/// and its next run failed once for a passing reason. The save planned
/// offline without a word, and only explicit actions ever checked the panel
/// again: the inbound stayed on the phone until the person pressed a button.
void main() {
  final inboundId = '1' * 32;
  late v.MemoryVpn store;
  late v.Remote server;
  late VpnController c;
  late DateTime now;
  late List<String> lines;
  var verified = true, panelPasses = true, generation = 0;
  var issue = 'vpn_panel_not_ready';
  var rechecks = 0;
  bool? Function()? recheckResult;

  void pass() {
    verified = panelPasses;
    if (verified) generation++;
  }

  setUp(() async {
    lines = [];
    debugSetSyncDiagSink(DiagnosticSink(enabled: true, output: lines.add));
    now = DateTime.utc(2026, 12, 2);
    store = v.MemoryVpn();
    server = v.Remote(store);
    verified = true;
    panelPasses = true;
    generation = 0;
    issue = 'vpn_panel_not_ready';
    rechecks = 0;
    recheckResult = null;
    c = VpnController(
      repository: store,
      template: () => v.template,
      serverIds: () => ['one'],
      remote: (id) => verified
          ? VpnRemote(
              transport: server,
              panelId: v.panel,
              identity: 'host|key',
              observationKey: 'host|key|$generation',
            )
          : null,
      remoteIssue: (id) => verified ? null : issue,
      connectForAction: (_) async => true,
      ensurePanel: (_) async {
        pass();
        return true;
      },
      recheckPanel: (_) async {
        if (recheckResult case final result?) return result();
        rechecks++;
        pass();
        return verified;
      },
      timer: (d, f) => Timer(Duration.zero, () {}),
      clock: () => now,
    );
    await c.load();
    await c.saveUser(VpnUser(id: v.alice, login: 'alice', name: 'Alice'));
    await c.reconcile();
    expect(c.workspace.servers['one']?['verifiedAt'], isNotNull);
    // The check is reset and fails once.
    verified = false;
    panelPasses = false;
    await c.saveInbound(v.inbound('one', inboundId));
    await c.prepareAndApply(serverIds: {'one'});
  });

  tearDown(() {
    c.dispose();
    debugSetSyncDiagSink(DiagnosticSink.platform());
  });

  Future<void> passes(int count, {Duration every = Duration.zero}) async {
    for (var i = 0; i < count; i++) {
      now = now.add(every);
      await c.reconcile();
    }
  }

  test('the save that could not leave says why and keeps the change', () {
    expect(server.submissions, isEmpty);
    expect(c.missingOnServer('one'), 1);
    expect(c.workspace.servers['one']?['authorizedPayload'], isNotNull);
    expect(
      lines,
      contains(
        'sync_diag vpn_prepare target=one plan=offline '
        'issue=vpn_panel_not_ready',
      ),
    );
    final status = c.sendStatus('one');
    expect(status.blocker, 'vpn_panel_not_ready');
    expect(status.sendsByItself, isTrue);
  });

  test('it is sent by itself once the 3x-ui check passes', () async {
    await passes(3, every: const Duration(seconds: 1));
    expect(rechecks, 1, reason: 'checked again, then the pause');
    expect(
      lines,
      contains(
        'sync_diag vpn_panel_recheck server=one '
        'issue=vpn_panel_not_ready result=false',
      ),
    );
    expect(server.submissions, isEmpty);
    expect(c.sendIssue('one'), 'vpn_panel_not_ready');
    panelPasses = true;
    await passes(5, every: const Duration(seconds: 15));
    expect(rechecks, 2);
    expect(server.submissions, hasLength(1));
    await passes(3, every: const Duration(minutes: 1));
    expect(c.missingOnServer('one'), 0);
    expect(rechecks, 2, reason: 'nothing left to check for');
  });

  test('checks again only after a growing pause', () async {
    await passes(5);
    expect(rechecks, 1);
    await passes(1, every: const Duration(seconds: 15));
    expect(rechecks, 2);
    await passes(1, every: const Duration(seconds: 15));
    expect(rechecks, 2, reason: 'the second pause is 30 s');
    await passes(1, every: const Duration(seconds: 15));
    expect(rechecks, 3);
    expect(server.submissions, isEmpty);
  });

  test('a check not made now is not counted', () async {
    recheckResult = () => null; // a runner operation in flight
    await passes(3);
    expect(lines.where((l) => l.contains('vpn_panel_recheck')), isEmpty);
    recheckResult = null;
    await passes(1);
    expect(rechecks, 1, reason: 'no pause for a check that was not made');
  });

  test('a hidden app does not check the panel', () async {
    c.setForeground(false);
    await passes(3, every: const Duration(minutes: 1));
    expect(rechecks, 0);
    c.setForeground(true);
    await pumpEventQueue();
    expect(rechecks, 1);
  });

  for (final code in ['vpn_panel_login', 'vpn_connection']) {
    test('$code waits for the person, with no check', () async {
      issue = code;
      await passes(3, every: const Duration(minutes: 1));
      expect(rechecks, 0);
      expect(c.sendIssue('one'), code);
      expect(server.submissions, isEmpty);
    });
  }

  for (final code in [
    'vpn_runner_busy',
    'vpn_panel_limited',
    'vpn_panel_unreachable',
    'vpn_panel_checking',
  ]) {
    test('$code passes by itself', () async {
      issue = code;
      await c.saveInbound(v.inbound('one', '2' * 32));
      expect(c.sendStatus('one').sendsByItself, isTrue);
      panelPasses = true;
      await passes(3, every: const Duration(minutes: 1));
      expect(rechecks, 1);
      expect(server.submissions, isNotEmpty);
    });
  }
}
