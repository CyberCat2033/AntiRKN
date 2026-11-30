import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart'
    show AppUpdateKind, InstalledApp;
import 'package:antirkn_mihomo_runtime/antirkn_mihomo_runtime.dart'
    as mihomo
    show mihomoVersion;
import 'package:antirkn_ssh_transport/antirkn_ssh_transport.dart'
    as runner
    show runnerRelease, runnerVersion;
import 'package:antirkn_storage/antirkn_storage.dart' show openExternalUrl;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_failure_report.dart';
import 'github_feedback.dart';
import 'l10n/app_localizations.dart';
import 'licenses_page.dart';
import 'update/app_update_platform.dart' show readInstalledApp;

const appLicenseAsset = 'assets/legal/LICENSE';
final appDisclaimer = Uri.parse(
  'https://github.com/CyberCat2033/AntiRKN/blob/master/DISCLAIMER.md',
);

const goLicensesAsset = 'assets/legal/go_licenses.json';

/// The app's GPL text and the licenses of the Go modules linked into the
/// embedded Mihomo core (tool/generate_go_licenses.py), shown on the
/// licenses page next to the Dart packages' own licenses.
void registerAppLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'AntiRKN',
    ], await rootBundle.loadString(appLicenseAsset));
    final go =
        jsonDecode(await rootBundle.loadString(goLicensesAsset))
            as Map<String, Object?>;
    final texts = (go['texts'] as List).cast<String>();
    for (final module in (go['modules'] as List).cast<Map<String, Object?>>()) {
      yield LicenseEntryWithLineBreaks([
        module['module'] as String,
      ], texts[module['text'] as int]);
    }
  });
}

/// What this build is made of. Every value comes from the build itself: the
/// installed version from the platform, the runner and Mihomo from the
/// generated bundle and the pinned runtime.
@immutable
class AppBuildInfo {
  const AppBuildInfo({
    required this.installed,
    required this.operatingSystem,
    required this.operatingSystemVersion,
    required this.architecture,
    this.runnerVersion = runner.runnerVersion,
    this.runnerRelease = runner.runnerRelease,
    this.mihomoVersion = mihomo.mihomoVersion,
    this.commit,
    this.flutterVersion,
    this.dartVersion,
  });

  /// The running process: the installed app from the platform and the
  /// OS and CPU the Dart VM reports.
  factory AppBuildInfo.current(InstalledApp? installed) => AppBuildInfo(
    installed: installed,
    operatingSystem: switch (Platform.operatingSystem) {
      'android' => 'Android',
      'linux' => 'Linux',
      'windows' => 'Windows',
      'macos' => 'macOS',
      'ios' => 'iOS',
      final other => other,
    },
    operatingSystemVersion: Platform.operatingSystemVersion,
    // `linux_x64`, `android_arm64`, `windows_arm64`…
    architecture: Abi.current().toString().split('_').skip(1).join('_'),
    commit: buildCommit(const String.fromEnvironment('ANTIRKN_COMMIT')),
    // The flutter tool defines these in every build.
    flutterVersion: FlutterVersion.version,
    dartVersion: FlutterVersion.dartVersion,
  );

  /// The Git commit CI passes as `--dart-define=ANTIRKN_COMMIT=…`, shortened;
  /// null for a local build without it or a value that is not a hash.
  @visibleForTesting
  static String? buildCommit(String value) =>
      RegExp(r'^[0-9a-f]{7,40}$').hasMatch(value)
      ? value.substring(0, value.length < 12 ? value.length : 12)
      : null;

  /// Null when the platform did not report the installed build.
  final InstalledApp? installed;
  final String operatingSystem;
  final String operatingSystemVersion;
  final String architecture;
  final int runnerVersion;
  final String runnerRelease;
  final String mihomoVersion;
  final String? commit;
  final String? flutterVersion;
  final String? dartVersion;

  String appVersion(AppLocalizations l) => switch (installed) {
    final app? => l.aboutAppVersion(app.version, app.build),
    null => l.aboutVersionUnknown,
  };

  /// OS and CPU, then how the app was installed: `Linux x64 · AppImage`.
  String platform(AppLocalizations l) => [
    '$operatingSystem $architecture',
    ?switch (installed?.installKind) {
      AppUpdateKind.androidApk => ['APK', ?installed?.androidAbi].join(' '),
      AppUpdateKind.linuxAppimage => l.aboutInstallAppImage,
      AppUpdateKind.linuxTarball => l.aboutInstallTarball,
      AppUpdateKind.windowsInstaller => l.aboutInstallWindowsInstaller,
      AppUpdateKind.windowsPortable => l.aboutInstallWindowsPortable,
      null => null,
    },
  ].join(' · ');

  /// Plain text for a bug report, with the technical values the screen
  /// leaves out: commit, channel, OS version, runner release hash and the
  /// Flutter and Dart the app was built with.
  String report(AppLocalizations l) => [
    'AntiRKN ${appVersion(l)}',
    if (commit case final commit?) '${l.aboutCommit}: $commit',
    if (installed?.channel case final channel?) '${l.aboutChannel}: $channel',
    '${l.aboutPlatform}: ${platform(l)}',
    '${l.aboutOs}: $operatingSystemVersion',
    '${l.aboutRunner}: v$runnerVersion ($runnerRelease)',
    '${l.aboutMihomo}: $mihomoVersion',
    if (flutterVersion case final flutter?) 'Flutter: $flutter',
    if (dartVersion case final dart?) 'Dart: $dart',
  ].join('\n');
}

/// Settings → About: version, purpose of the app, licenses and source code.
class AboutSettings extends StatelessWidget {
  const AboutSettings({required this.motion, this.installedApp, super.key});
  final MotionPreference motion;
  final Future<InstalledApp?>? installedApp;

  @override
  Widget build(BuildContext context) => FutureBuilder<InstalledApp?>(
    future: installedApp ?? readInstalledApp(),
    builder: (context, snapshot) =>
        _buildContent(context, AppBuildInfo.current(snapshot.data)),
  );

  Widget _buildContent(BuildContext context, AppBuildInfo build) {
    final l = AppLocalizations.of(context);
    final version = build.installed?.version;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _VersionSection(info: build),
        AppSettingsSection(
          title: l.aboutPurposeTitle,
          child: Padding(
            padding: const EdgeInsets.all(AppLayout.gap),
            child: Text(
              l.aboutPurpose,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ),
        AppSettingsSection(
          child: Column(
            children: [
              ListTile(
                key: const ValueKey('about-licenses'),
                leading: const Icon(Icons.gavel_outlined),
                title: Text(l.aboutLicenses),
                subtitle: Text(l.aboutLicensesHelp),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => pushAppPage<void>(
                  context,
                  motion: motion,
                  builder: (_) => LicensesPage(
                    applicationName: 'AntiRKN',
                    applicationVersion: version,
                    applicationLegalese: l.aboutLegalese,
                    motion: motion,
                  ),
                ),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                key: const ValueKey('about-disclaimer'),
                leading: const Icon(Icons.policy_outlined),
                title: Text(l.aboutDisclaimer),
                subtitle: Text(l.aboutDisclaimerHelp),
                trailing: Icon(
                  Icons.open_in_new,
                  semanticLabel: l.aboutOpensBrowser,
                ),
                onTap: () => openExternalUrl(appDisclaimer),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                key: const ValueKey('about-feedback'),
                leading: const Icon(Icons.bug_report_outlined),
                title: Text(l.githubIssueReportProblem),
                subtitle: Text(l.appFailureAboutHelp),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showAppFailureReport(context),
              ),
              const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                key: const ValueKey('about-source'),
                leading: const Icon(Icons.code),
                title: Text(l.aboutSource),
                subtitle: Text(l.aboutSourceHelp),
                trailing: Icon(
                  Icons.open_in_new,
                  semanticLabel: l.aboutOpensBrowser,
                ),
                onTap: () => openExternalUrl(appRepository),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VersionSection extends StatelessWidget {
  const _VersionSection({required this.info});
  final AppBuildInfo info;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    Widget row(Key key, IconData icon, String title, String value) => ListTile(
      key: key,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(value),
    );
    return AppSettingsSection(
      title: l.aboutVersionTitle,
      action: IconButton(
        key: const ValueKey('about-copy'),
        tooltip: l.aboutCopy,
        icon: const Icon(Icons.content_copy_outlined),
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: info.report(l)));
          if (context.mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l.aboutCopied)));
          }
        },
      ),
      child: Column(
        children: [
          row(
            const ValueKey('about-app-version'),
            Icons.info_outline,
            l.aboutApp,
            info.appVersion(l),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          row(
            const ValueKey('about-platform'),
            Icons.devices_outlined,
            l.aboutPlatform,
            info.platform(l),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            key: const ValueKey('about-runner'),
            leading: const Icon(Icons.dns_outlined),
            title: Text(l.aboutRunner),
            subtitle: Text('v${info.runnerVersion}\n${l.aboutRunnerHelp}'),
            isThreeLine: true,
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          row(
            const ValueKey('about-mihomo'),
            Icons.hub_outlined,
            l.aboutMihomo,
            info.mihomoVersion,
          ),
        ],
      ),
    );
  }
}
