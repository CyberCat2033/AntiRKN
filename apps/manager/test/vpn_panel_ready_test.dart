import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations_ru.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:antirkn_manager/vpn/vpn_strings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'vpn_controller_test.dart' as v;

/// Only VLESS work needs the 3x-ui panel: connecting a server for it also
/// makes the panel usable, and the reason it is not reaches the person.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, v.Remote> remotes;
  late List<String> connected, panels;
  late VpnController c;
  var panelReady = true;

  setUp(() async {
    remotes = {};
    connected = [];
    panels = [];
    panelReady = true;
    final store = v.MemoryVpn();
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
            ),
      connectForAction: (id) async {
        connected.add(id);
        return true;
      },
      ensurePanel: (id) async {
        panels.add(id);
        if (panelReady) {
          remotes['one'] = v.Remote(store);
        }
        return panelReady;
      },
      timer: (d, f) => Timer(Duration.zero, () {}),
    );
    await c.load();
  });

  tearDown(() => c.dispose());

  test('AmneziaWG and TrustTunnel connect without the panel', () async {
    expect(await c.ensureConnected(awgTarget('one')), isTrue);
    expect(await c.ensureConnected(ttTarget('one')), isTrue);
    expect(connected, ['one', 'one']);
    expect(panels, isEmpty);
  });

  test('VLESS connects and makes the panel usable once', () async {
    final both = await Future.wait([
      c.ensureConnected('one'),
      c.ensureConnected('one'),
    ]);
    expect(both, [true, true]);
    expect(panels, ['one']);
    expect(c.remote('one'), isNotNull);
    // Usable now: nothing more to do.
    expect(await c.ensureConnected('one'), isTrue);
    expect(panels, ['one']);
  });

  test('preparing only AmneziaWG and TT never logs in to the panel', () async {
    await c.prepare(serverIds: {awgTarget('one'), ttTarget('one')});
    expect(connected, isNotEmpty);
    expect(panels, isEmpty);
    // A VLESS target on the same server does.
    await c.prepare(serverIds: {'one', awgTarget('one')});
    expect(panels, ['one']);
  });

  test('an unusable panel fails the VLESS connection', () async {
    panelReady = false;
    expect(await c.ensureConnected('one'), isFalse);
    expect(panels, ['one']);
  });

  test('the panel check reason becomes a VPN reason with its text', () {
    final l = AppLocalizationsRu();
    expect(vpnPanelIssue(null), 'vpn_panel_login');
    expect(vpnPanelIssue('panel_auth_failed'), 'vpn_panel_login');
    for (final (issue, code, text) in [
      ('panel_login_limited', 'vpn_panel_limited', l.panelLoginLimited),
      ('panel_unreachable', 'vpn_panel_unreachable', l.panelUnreachable),
      ('panel_not_ready', 'vpn_panel_not_ready', l.panelNotReady),
    ]) {
      expect(vpnPanelIssue(issue), code);
      expect(vpnRemoteIssues, contains(code));
      expect(vpnMessage(l, code), text);
    }
    // A check the runner refused while busy is no login (RU 2026-12-02).
    for (final issue in ['probe_busy', 'busy', 'xray_check_busy']) {
      expect(vpnPanelIssue(issue), 'vpn_runner_busy');
    }
    expect(vpnRemoteIssues, contains('vpn_panel_checking'));
    expect(vpnMessage(l, 'vpn_panel_checking'), l.vpnPanelChecking);
  });
}
