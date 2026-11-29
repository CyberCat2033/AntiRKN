import 'dart:async';
import 'dart:ui';
import 'package:antirkn_manager/busy_reason.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'runner_support.dart';
import 'vpn_controller_test.dart' as f;

void main() {
  final l = lookupAppLocalizations(const Locale('en'));

  test(
    'a controller still loading says so, not "wait for the change"',
    () async {
      final vpn = VpnController(
        repository: f.MemoryVpn(),
        template: () => f.template,
        remote: (_) => null,
        timer: (duration, callback) => Timer(Duration.zero, () {}),
      );
      addTearDown(vpn.dispose);
      expect(vpn.loaded, isFalse);
      expect(busyReason(l, vpn: vpn), l.uiBusyLoading);
      await vpn.load();
      expect(busyReason(l, vpn: vpn), isNull);
    },
  );

  test('a runner action names the running job that refuses it', () {
    final runner = fixtureRunner(
      FakeRunnerTransport(MemoryRunnerJournal()),
      MemoryRunnerJournal(),
    );
    addTearDown(runner.dispose);
    runner.jobs = [runnerJob('a' * 32)];
    expect(runner.canRequestAction, isFalse);
    // Controls that do not start a runner action stay unaffected.
    expect(busyReason(l, runner: runner), isNull);
    expect(
      busyReason(l, runner: runner, runnerAction: true),
      l.uiBusyServerOperation,
    );
  });
}
