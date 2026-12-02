import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/network/network_controller.dart';
import 'package:antirkn_manager/network/sample_inventory_reader.dart';
import 'package:antirkn_manager/vpn/inbounds_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// RU 2026-12-02: a REALITY inbound saved with a made-up target (`gghh.jjj`)
/// was sent, held the apply for 30 s waiting for REALITY to answer, and can
/// carry no client. A new or changed target is checked from the server
/// before it is saved; keeping one that failed is the person's choice.
void main() {
  final l = lookupAppLocalizations(const Locale('en'));

  /// Opens the form over a page and returns what it was closed with, plus
  /// the targets it checked.
  Future<({VlessInbound? saved, List<String> scans})> run(
    WidgetTester tester, {
    required Map<String, dynamic>? Function(String target) answer,
    VlessInbound? inbound,
    String? target,
    bool confirm = false,
    bool expectDialog = false,
    String? message,
  }) async {
    final scans = <String>[];
    VlessInbound? saved;
    final network = NetworkController(reader: const SampleInventoryReader());
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.create(Brightness.light),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              saved = await Navigator.push<VlessInbound>(
                context,
                MaterialPageRoute(
                  builder: (_) => Scaffold(
                    body: InboundForm(
                      serverId: 'server-1',
                      network: network,
                      motion: MotionPreference.off,
                      inbound: inbound,
                      defaultEndpoint: '203.0.113.1',
                      scanReality: (target, sni) async {
                        scans.add(target);
                        return answer(target);
                      },
                    ),
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (target != null) {
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('vpn-inbound-target')),
          matching: find.byType(EditableText),
          matchRoot: true,
        ),
        target,
      );
      await tester.pumpAndSettle();
    }
    final save = find.byKey(const ValueKey('vpn-inbound-save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final dialog = find.byKey(const ValueKey('vpn-inbound-save-anyway'));
    expect(dialog, expectDialog ? findsOneWidget : findsNothing);
    if (expectDialog) {
      expect(find.text(message ?? l.vpnTargetFailedHelp), findsOneWidget);
      await tester.tap(confirm ? dialog : find.text(l.sshCancel).last);
      await tester.pumpAndSettle();
    }
    return (saved: saved, scans: scans);
  }

  testWidgets('a target that passes is saved without a question', (
    tester,
  ) async {
    final r = await run(
      tester,
      target: 'www.example.com:443',
      answer: (_) => {'feasible': true},
    );
    expect(r.scans, ['www.example.com:443']);
    expect(r.saved?.spec['target'], 'www.example.com:443');
  });

  testWidgets('a target that fails asks; cancelling keeps the form', (
    tester,
  ) async {
    final r = await run(
      tester,
      target: 'gghh.jjj:443',
      answer: (_) => {'feasible': false, 'failures': <String>[]},
      expectDialog: true,
    );
    expect(r.scans, ['gghh.jjj:443']);
    expect(r.saved, isNull);
    expect(find.byType(InboundForm), findsOneWidget);
    expect(find.text(l.vpnTargetSaveTitle), findsNothing);
  });

  testWidgets('a target that fails is saved when the person insists', (
    tester,
  ) async {
    final r = await run(
      tester,
      target: 'gghh.jjj:443',
      answer: (_) => {'feasible': false, 'failures': <String>[]},
      expectDialog: true,
      confirm: true,
    );
    expect(r.saved?.spec['target'], 'gghh.jjj:443');
  });

  testWidgets('a target that could not be checked asks too', (tester) async {
    final r = await run(
      tester,
      target: 'www.example.com:443',
      answer: (_) => null,
      expectDialog: true,
      message: l.vpnTargetUncheckedHelp,
      confirm: true,
    );
    expect(r.saved?.spec['target'], 'www.example.com:443');
  });

  testWidgets('an edit that keeps the target checks nothing', (tester) async {
    final inbound = VlessInbound(
      serverId: 'server-1',
      spec: {
        ...VlessInbound.defaults(),
        'id': '1' * 32,
        'endpoint': '203.0.113.1',
        'sni': 'gghh.jjj',
        'target': 'gghh.jjj:443',
      },
    );
    final r = await run(
      tester,
      inbound: inbound,
      answer: (_) => {'feasible': false},
    );
    expect(r.scans, isEmpty);
    expect(r.saved?.spec['target'], 'gghh.jjj:443');
  });
}
