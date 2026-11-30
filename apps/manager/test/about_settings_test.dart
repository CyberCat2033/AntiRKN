import 'dart:io';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_manager/about_settings.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/licenses_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the bundled license is the repository LICENSE', () {
    expect(
      File(appLicenseAsset).readAsStringSync(),
      File('../../LICENSE').readAsStringSync(),
    );
  });

  test('the licenses page lists the app and every linked Go module', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerAppLicenses();
    final packages = <String>{};
    await for (final entry in LicenseRegistry.licenses) {
      packages.addAll(entry.packages);
    }
    expect(
      packages,
      containsAll([
        'AntiRKN',
        'github.com/metacubex/mihomo',
        'github.com/metacubex/chacha',
        'Go standard library',
      ]),
    );
  });

  testWidgets('About opens the licenses page', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: AboutSettings(motion: MotionPreference.off),
          ),
        ),
      ),
    );
    expect(find.textContaining('not a VPN service'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('about-licenses')));
    // The page keeps a progress indicator while it reads the licenses.
    await tester.pump();
    await tester.pump();
    expect(find.byType(LicensesPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('About prepares an app issue without a server connection', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: AboutSettings(motion: MotionPreference.off),
          ),
        ),
      ),
    );

    final entry = find.byKey(const ValueKey('about-feedback'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('feedback-github')), findsOneWidget);
    final summary = tester.widget<SelectableText>(find.byType(SelectableText));
    expect(summary.data, contains('"platform"'));
    expect(summary.data, isNot(contains('runnerState')));
    expect(summary.data, isNot(contains('sshConnected')));
  });
}
