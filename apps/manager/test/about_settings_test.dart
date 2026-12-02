import 'dart:io';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/about_settings.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/licenses_page.dart';
import 'package:antirkn_manager/update/app_update_controller.dart';
import 'package:antirkn_manager/update/app_update_platform.dart'
    show createAppUpdateController, readInstalledApp;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_update_test.dart' show Settings;

Widget _aboutPage(Widget child) => MaterialApp(
  locale: const Locale('en'),
  theme: AppTheme.create(Brightness.light),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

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

  testWidgets(
    'About shows the installed build when update setup fails',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const assets = 'flutter/assets';
      var versionReads = 0;
      rootBundle.evict('version.json');
      messenger.setMockMessageHandler(assets, (message) async {
        if (const StringCodec().decodeMessage(message) != 'version.json') {
          return messenger.delegate.send(assets, message);
        }
        versionReads++;
        return const StringCodec().encodeMessage(
          '{"version":"0.1.6","build_number":"7"}',
        );
      });
      addTearDown(() {
        messenger.setMockMessageHandler(assets, null);
        rootBundle.evict('version.json');
      });

      const paths = MethodChannel('plugins.flutter.io/path_provider');
      var cacheRequests = 0;
      messenger.setMockMethodCallHandler(paths, (call) async {
        expect(call.method, 'getTemporaryDirectory');
        if (++cacheRequests == 1) {
          throw PlatformException(code: 'cache-unavailable');
        }
        return Directory.systemTemp.path;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final settings = Settings();
      final updates = (await tester.runAsync(
        () => createAppUpdateController(settings),
      ))!;
      addTearDown(updates.dispose);
      expect(updates.state, isA<AppUpdateUnavailable>());
      expect(cacheRequests, 1);
      expect(versionReads, 1);
      rootBundle.evict('version.json');

      await tester.pumpWidget(
        _aboutPage(
          AppUpdateScope(
            controller: updates,
            child: const AboutSettings(motion: MotionPreference.off),
          ),
        ),
      );
      // The platform read started outside the widget test's fake clock.
      final installed = await tester.runAsync(readInstalledApp);
      await tester.pumpAndSettle();
      expect(find.text('0.1.6 · build 7'), findsOneWidget);

      final info = AppBuildInfo.current(installed);
      expect(find.textContaining('v${info.runnerVersion}'), findsOneWidget);
      expect(find.text(info.mihomoVersion), findsOneWidget);
      expect(find.textContaining(info.runnerRelease), findsNothing);

      await tester.tap(find.byKey(const ValueKey('about-copy')));
      await tester.pump();
      expect(copied, contains('AntiRKN 0.1.6 · build 7'));
      expect(
        copied,
        contains(
          'Server runner: v${info.runnerVersion} (${info.runnerRelease})',
        ),
      );
      expect(copied, contains('Update channel: stable'));
      expect(find.text('Details copied'), findsOneWidget);

      final available = (await tester.runAsync(
        () => createAppUpdateController(settings),
      ))!;
      addTearDown(available.dispose);
      expect(available.state, isA<AppUpdateIdle>());
      expect(available.installed, same(info.installed));
      expect(cacheRequests, 2);
      expect(versionReads, 1);
    },
    skip: !Platform.isLinux,
  );

  for (final (reason, loadInstalled)
      in <(String, Future<InstalledApp?> Function())>[
        ('the version read fails', () async => throw const FormatException()),
        ('the platform is unsupported', () async => null),
      ]) {
    testWidgets('About shows an unknown version when $reason', (tester) async {
      final installedApp = loadInstalled();
      final updates = await createAppUpdateController(
        Settings(),
        installedApp: installedApp,
      );
      addTearDown(updates.dispose);
      expect(updates.state, isA<AppUpdateUnavailable>());

      await tester.pumpWidget(
        _aboutPage(
          AboutSettings(
            motion: MotionPreference.off,
            installedApp: installedApp,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Version unknown'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('About opens the licenses page', (tester) async {
    await tester.pumpWidget(
      _aboutPage(const AboutSettings(motion: MotionPreference.off)),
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

  test('the build report includes platform and diagnostic details', () {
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
    final report = info.report(lookupAppLocalizations(const Locale('en')));
    expect(report, contains('AntiRKN 0.1.6 · build 7'));
    expect(report, contains('Platform: Linux x64 · AppImage'));
    expect(report, contains('Server runner: v90 (abc123)'));
    expect(report, contains('OS: Ubuntu 24.04'));
    expect(report, contains('Commit: abcdef012345'));
    expect(report, contains('Update channel: stable'));
    expect(report, contains('Flutter: 3.41.2'));
    expect(report, contains('Dart: 3.11.0'));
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

  testWidgets('About orders sections: purpose, licenses, version, feedback', (
    tester,
  ) async {
    await tester.pumpWidget(
      _aboutPage(
        AboutSettings(
          motion: MotionPreference.off,
          installedApp: Future.value(null),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sections = find.byType(AppSettingsSection);
    expect(sections, findsNWidgets(4));

    final purposeTop = tester.getTopLeft(find.text('Purpose')).dy;
    final licensesTop = tester
        .getTopLeft(find.byKey(const ValueKey('about-licenses')))
        .dy;
    final sourceTop = tester
        .getTopLeft(find.byKey(const ValueKey('about-source')))
        .dy;
    final versionTop = tester.getTopLeft(find.text('Version')).dy;
    final feedbackTop = tester
        .getTopLeft(find.byKey(const ValueKey('about-feedback')))
        .dy;

    expect(purposeTop, lessThan(licensesTop));
    expect(licensesTop, lessThan(sourceTop));
    expect(sourceTop, lessThan(versionTop));
    expect(versionTop, lessThan(feedbackTop));

    expect(
      find.descendant(of: sections.at(0), matching: find.text('Purpose')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sections.at(1),
        matching: find.byKey(const ValueKey('about-licenses')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sections.at(1),
        matching: find.byKey(const ValueKey('about-disclaimer')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sections.at(1),
        matching: find.byKey(const ValueKey('about-source')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sections.at(2), matching: find.text('Version')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sections.at(3),
        matching: find.byKey(const ValueKey('about-feedback')),
      ),
      findsOneWidget,
    );
  });
}
