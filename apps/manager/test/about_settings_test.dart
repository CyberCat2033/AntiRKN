import 'dart:io';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/about_settings.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/licenses_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    await tester.ensureVisible(find.byKey(const ValueKey('about-licenses')));
    await tester.tap(find.byKey(const ValueKey('about-licenses')));
    // The page keeps a progress indicator while it reads the licenses.
    await tester.pump();
    await tester.pump();
    expect(find.byType(LicensesPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('About shows the build and copies it for a bug report', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    const info = AppBuildInfo(
      installed: InstalledApp(
        platform: AppUpdatePlatform.linux,
        build: 7,
        version: '0.1.6',
        installKind: AppUpdateKind.linuxAppimage,
      ),
      operatingSystem: 'Linux',
      operatingSystemVersion: 'Ubuntu 24.04',
      architecture: 'x64',
      runnerVersion: 90,
      runnerRelease: 'abc123',
      mihomoVersion: '1.19.34',
      commit: 'abcdef012345',
      flutterVersion: '3.41.2',
      dartVersion: '3.11.0',
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: AboutSettings(motion: MotionPreference.off, info: info),
          ),
        ),
      ),
    );
    expect(find.text('0.1.6 · build 7'), findsOneWidget);
    expect(find.text('Linux x64 · AppImage'), findsOneWidget);
    expect(find.textContaining('v90'), findsOneWidget);
    expect(find.text('1.19.34'), findsOneWidget);
    // The release hash is for support only, not the main view.
    expect(find.textContaining('abc123'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('about-copy')));
    await tester.pump();
    expect(copied, contains('AntiRKN 0.1.6 · build 7'));
    expect(copied, contains('Server runner: v90 (abc123)'));
    expect(copied, contains('OS: Ubuntu 24.04'));
    expect(copied, contains('Commit: abcdef012345'));
    expect(copied, contains('Update channel: stable'));
    expect(copied, contains('Flutter: 3.41.2'));
    expect(copied, contains('Dart: 3.11.0'));
    // Technical values stay off the screen.
    expect(find.textContaining('abcdef012345'), findsNothing);
    expect(find.text('Details copied'), findsOneWidget);
  });

  test('the current build carries the bundled runner and Mihomo', () {
    final info = AppBuildInfo.current(null);
    expect(info.runnerVersion, greaterThan(0));
    expect(info.runnerRelease, hasLength(64));
    expect(info.mihomoVersion, isNotEmpty);
    expect(info.architecture, isNotEmpty);
    expect(info.dartVersion, isNotEmpty);
  });

  test('only a Git hash passed by CI becomes the build commit', () {
    expect(AppBuildInfo.buildCommit(''), isNull);
    expect(AppBuildInfo.buildCommit('main'), isNull);
    expect(AppBuildInfo.buildCommit('ABCDEF0'), isNull);
    expect(AppBuildInfo.buildCommit('abcdef0'), 'abcdef0');
    expect(
      AppBuildInfo.buildCommit('9ead864a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e'),
      '9ead864a3b2c',
    );
  });
}
