import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/network/network_controller.dart';
import 'package:antirkn_manager/network/sample_inventory_reader.dart';
import 'package:antirkn_manager/vpn/inbounds_panel.dart';
import 'package:antirkn_manager/vpn/reality_scan_result.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// RU 2026-12-02: a Cyrillic REALITY target filled SNI percent-encoded
/// (`%D0%B0…`), the server check failed before it left, and "Save" showed
/// only the general "check names" notice. A non-ASCII name is an error on its
/// field; its `xn--…` form is accepted.
void main() {
  final l = lookupAppLocalizations(const Locale('en'));
  const encoded = '%D0%B0%D0%BE%D0%BB%D0%B2%D1%8B';

  group('realityTargetHost', () {
    test('never returns a percent-encoded name', () {
      expect(realityTargetHost('аолвы'), '');
      expect(realityTargetHost('аолвы:443'), '');
      expect(realityTargetHost('пример.рф'), '');
      expect(realityTargetHost(encoded), '');
    });

    test('follows an ASCII name, not an address', () {
      expect(realityTargetHost('ya.ru'), 'ya.ru');
      expect(realityTargetHost(' ya.ru:8443 '), 'ya.ru');
      expect(
        realityTargetHost('xn--e1afmkfd.xn--p1ai'),
        'xn--e1afmkfd.xn--p1ai',
      );
      expect(realityTargetHost('qwerty'), 'qwerty');
      expect(realityTargetHost('203.0.113.1:443'), '');
      expect(realityTargetHost('[2001:db8::1]:443'), '');
      expect(realityTargetHost('user@ya.ru:443'), '');
      expect(realityTargetHost('ya.ru/path'), '');
    });
  });

  group('parseHostPort', () {
    test('accepts host:port and [IPv6]:port', () {
      expect(parseHostPort('ya.ru:443'), (host: 'ya.ru', port: 443));
      expect(parseHostPort('qwerty:1'), (host: 'qwerty', port: 1));
      expect(parseHostPort('203.0.113.1:65535'), (
        host: '203.0.113.1',
        port: 65535,
      ));
      expect(parseHostPort('[2001:db8::1]:443'), (
        host: '2001:db8::1',
        port: 443,
      ));
    });

    test('refuses non-ASCII, a missing or bad port, a bad IPv6', () {
      for (final value in [
        'аолвы:443',
        '$encoded:443',
        'ya.ru',
        'ya.ru:',
        'ya.ru:0',
        'ya.ru:65536',
        'ya.ru:443:1',
        '2001:db8::1:443',
        '[zz::1]:443',
        '[2001:db8::1]',
        ' ya.ru:443',
        '',
      ]) {
        expect(parseHostPort(value), isNull, reason: value);
      }
    });
  });

  group('VlessInbound', () {
    Map<String, Object?> spec(String target, String sni) => {
      ...VlessInbound.defaults(),
      'id': '2' * 32,
      'endpoint': '203.0.113.1',
      'target': target,
      'sni': sni,
    };

    test('accepts xn--, a bare word and an address target', () {
      for (final (target, sni) in [
        ('xn--80aaxc3b:443', 'xn--80aaxc3b'),
        ('qwerty:443', 'qwerty'),
        ('203.0.113.9:8443', 'ya.ru'),
        ('[2001:db8::1]:443', 'ya.ru'),
      ]) {
        VlessInbound(serverId: 'one', spec: spec(target, sni));
        expect(validVlessTarget(target), isTrue, reason: target);
        expect(validVlessSni(sni), isTrue, reason: sni);
      }
    });

    test('refuses a Cyrillic or percent-encoded target or SNI', () {
      for (final (target, sni) in [
        ('аолвы:443', encoded),
        ('аолвы:443', 'ya.ru'),
        ('ya.ru:443', encoded),
        ('ya.ru:443', 'аолвы'),
        ('ya.ru', 'ya.ru'),
        ('ya.ru:70000', 'ya.ru'),
      ]) {
        expect(
          () => VlessInbound(serverId: 'one', spec: spec(target, sni)),
          throwsFormatException,
          reason: '$target / $sni',
        );
      }
      expect(validVlessTarget('аолвы:443'), isFalse);
      expect(validVlessSni(encoded), isFalse);
      expect(validVlessSni('ya.ru:443'), isFalse);
    });
  });

  group('the inbound form', () {
    Future<({List<VlessInbound?> saved, List<String> scans})> open(
      WidgetTester tester,
    ) async {
      final scans = <String>[];
      final saved = <VlessInbound?>[];
      final network = NetworkController(reader: const SampleInventoryReader());
      addTearDown(network.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.create(Brightness.light),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                saved.add(
                  await Navigator.push<VlessInbound>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => Scaffold(
                        body: InboundForm(
                          serverId: 'server-1',
                          network: network,
                          motion: MotionPreference.off,
                          defaultEndpoint: '203.0.113.1',
                          scanReality: (target, sni) async {
                            scans.add(target);
                            return {'feasible': true};
                          },
                        ),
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
      return (saved: saved, scans: scans);
    }

    Finder input(String key) => find.descendant(
      of: find.byKey(ValueKey('vpn-inbound-$key')),
      matching: find.byType(EditableText),
      matchRoot: true,
    );

    String text(WidgetTester tester, String key) =>
        tester.widget<EditableText>(input(key)).controller.text;

    Future<void> save(WidgetTester tester) async {
      final button = find.byKey(const ValueKey('vpn-inbound-save'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets('a Cyrillic target is a field error; SNI stays empty', (
      tester,
    ) async {
      final r = await open(tester);
      await tester.enterText(input('target'), 'аолвы');
      await tester.pumpAndSettle();
      expect(text(tester, 'sni'), '');
      expect(find.text(l.vpnTargetInvalid), findsOneWidget);
      expect(find.text(l.vpnSniInvalid), findsNothing, reason: 'not yet');
      final check = tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey('vpn-reality-scan')),
      );
      expect(check.onPressed, isNull, reason: 'nothing to check');

      await save(tester);
      expect(find.byType(InboundForm), findsOneWidget);
      expect(r.saved, isEmpty);
      expect(r.scans, isEmpty);
      expect(find.text(l.vpnTargetInvalid), findsOneWidget);
      expect(find.text(l.vpnSniInvalid), findsOneWidget);
      expect(find.text(l.vpnInvalid), findsNothing);
    });

    testWidgets('a percent-encoded SNI is a field error', (tester) async {
      final r = await open(tester);
      await tester.enterText(input('target'), 'ya.ru:443');
      await tester.enterText(input('sni'), encoded);
      await tester.pumpAndSettle();
      expect(find.text(l.vpnSniInvalid), findsOneWidget);
      expect(find.text(l.vpnTargetInvalid), findsNothing);
      await save(tester);
      expect(r.saved, isEmpty);
      expect(r.scans, isEmpty);
    });

    testWidgets('its xn-- form is checked and saved', (tester) async {
      final r = await open(tester);
      await tester.enterText(input('target'), 'xn--e1afmkfd.xn--p1ai');
      await tester.pumpAndSettle();
      expect(text(tester, 'sni'), 'xn--e1afmkfd.xn--p1ai');
      expect(find.text(l.vpnTargetInvalid), findsNothing);
      await save(tester);
      expect(r.scans, ['xn--e1afmkfd.xn--p1ai:443']);
      expect(r.saved.single?.spec['target'], 'xn--e1afmkfd.xn--p1ai:443');
      expect(r.saved.single?.spec['sni'], 'xn--e1afmkfd.xn--p1ai');
    });
  });
}
