import 'dart:async';
import 'dart:math';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/sync/auto_sync_controller.dart';
import 'package:antirkn_manager/sync/google_account_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'google_account_test.dart' show AccountService;

class Settings implements SettingsStore {
  final values = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => values[key];
  @override
  Future<void> writeSetting(String key, String value) async {
    values[key] = value;
  }
}

/// Upper end of the jitter range: retry delays equal their exponential base.
final class _NoJitter implements Random {
  @override
  double nextDouble() => 1;
  @override
  bool nextBool() => false;
  @override
  int nextInt(int max) => 0;
}

class Session implements AutoSyncSession {
  final modes = <bool>[];

  /// Whether each exchange was an entry (launch or return to the app).
  final enters = <bool>[];
  Completer<void>? hold;
  SyncCancellation? cancellation;
  int active = 0, maxActive = 0, closed = 0;
  bool fail = false;
  final failures = <Object>[];

  /// Results of the next exchanges in order; then [next].
  final results = <AutoSyncResult>[];
  AutoSyncResult? next;
  final resolved = <SyncDivergenceChoice>[];
  @override
  Future<AutoSyncResult> resolve(
    SyncDivergenceChoice choice, {
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
  }) async {
    resolved.add(choice);
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return results.isNotEmpty ? results.removeAt(0) : const AutoSyncResult();
  }

  @override
  Future<AutoSyncResult> exchange({
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
    bool forceRecovery = false,
    bool enter = false,
  }) async {
    modes.add(forceRecovery);
    enters.add(enter);
    this.cancellation = cancellation;
    active++;
    if (active > maxActive) maxActive = active;
    try {
      if (hold != null) await hold!.future;
      cancellation.check();
      if (fail) throw const SyncTransportFailure(SyncTransportIssue.network);
      if (failures.isNotEmpty) throw failures.removeAt(0);
      if (results.isNotEmpty) return results.removeAt(0);
      return next ?? const AutoSyncResult();
    } finally {
      active--;
    }
  }

  @override
  Future<void> close() async {
    closed++;
  }
}

/// Lets an explicit exchange finish on the fake clock, so the timers it
/// schedules stay under the test's control.
Future<void> pumped(WidgetTester tester, Future<void> run) async {
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
  await run;
}

void main() {
  Future<(AutoSyncController, Session)> started(
    WidgetTester tester, [
    Session? value,
  ]) async {
    final account = AccountService();
    await account.signIn();
    final session = value ?? Session();
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
      random: _NoJitter(),
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(session.modes, [true]);
    return (controller, session);
  }

  testWidgets(
    'launch and return check the cloud; an edit uploads 30 s after the last change',
    (tester) async {
      final account = AccountService();
      await account.signIn();
      final changes = StreamController<void>.broadcast();
      final session = Session();
      final controller = AutoSyncController(
        accountService: account,
        settings: Settings(),
        changes: changes.stream,
        openSession: () async => session,
        apply: (_) async => true,
      );
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      // Launch: an unsent snapshot first, then the cloud version.
      expect(session.modes, [true]);
      expect(session.enters, [true]);
      // Three edits in a burst: one upload 30 s after the last of them.
      changes.add(null);
      await tester.pump(const Duration(seconds: 10));
      changes.add(null);
      await tester.pump(const Duration(seconds: 10));
      changes.add(null);
      await tester.pump(const Duration(seconds: 29));
      expect(session.modes, [true]);
      await tester.pump(const Duration(seconds: 1));
      expect(session.modes, [true, false]);
      expect(session.enters, [true, false]);
      await tester.pump(const Duration(minutes: 2));
      expect(session.modes, hasLength(2));
      // Leaving uploads; returning checks the cloud again.
      controller.foreground(false);
      await tester.pump(Duration.zero);
      expect(session.enters, [true, false, false]);
      controller.foreground(true);
      await tester.pump(Duration.zero);
      expect(session.enters, [true, false, false, true]);
      await tester.pump(const Duration(minutes: 2));
      expect(session.modes, hasLength(4));
      await tester.runAsync(controller.stop);
      controller.dispose();
      await changes.close();
    },
  );

  testWidgets('a return during an entry check does not start another', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.hold = Completer<void>();
    controller.foreground(false);
    await tester.pump(Duration.zero);
    session.hold!.complete();
    session.hold = Completer<void>();
    await tester.pump(Duration.zero);
    controller.foreground(true);
    await tester.pump(Duration.zero);
    expect(session.enters, [true, false, true]);
    // Focus and resume events while the check is still running.
    controller.resumed();
    controller.resumed();
    await tester.pump(const Duration(seconds: 5));
    session.hold!.complete();
    session.hold = null;
    await tester.pump(const Duration(seconds: 5));
    expect(session.enters, [true, false, true]);
    // A later return within 30 s is not checked again; after that it is.
    controller.resumed();
    await tester.pump(Duration.zero);
    expect(session.enters, hasLength(3));
    await tester.pump(const Duration(seconds: 30));
    controller.resumed();
    await tester.pump(Duration.zero);
    expect(session.enters, [true, false, true, true]);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('a received snapshot is applied once the editor closes', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.results.addAll([
      const AutoSyncResult(waitingForEditor: true),
      const AutoSyncResult(waitingForEditor: true),
      const AutoSyncResult(received: true),
    ]);
    controller.resumed();
    await tester.pump(const Duration(seconds: 30));
    controller.resumed();
    await tester.pump(Duration.zero);
    expect(controller.phase, AutoSyncPhase.editing);
    await tester.pump(const Duration(seconds: 2));
    expect(controller.phase, AutoSyncPhase.editing);
    await tester.pump(const Duration(seconds: 2));
    expect(controller.phase, AutoSyncPhase.synced);
    // The retries reuse what was downloaded: plain exchanges, no entry.
    expect(session.enters, [true, true, false, false]);
    await tester.pump(const Duration(minutes: 5));
    expect(session.enters, hasLength(4));
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('exit waits at most five seconds for an unreachable Drive', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.hold = Completer<void>();
    var exited = false;
    unawaited(controller.flushOnExit().then((_) => exited = true));
    await tester.pump(const Duration(seconds: 4));
    expect(exited, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(exited, isTrue);
    expect(
      () => session.cancellation!.check(),
      throwsA(isA<SyncTransportFailure>()),
    );
    session.hold!.complete();
    session.hold = null;
    await tester.pump(Duration.zero);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('disabled auto sync does not upload on background', (
    tester,
  ) async {
    final account = AccountService();
    await account.signIn();
    final settings = Settings();
    final controller = AutoSyncController(
      accountService: account,
      settings: settings,
      changes: const Stream<void>.empty(),
      openSession: () async => Session(),
      apply: (_) async => true,
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    await tester.runAsync(() => controller.setEnabled(false));
    controller.foreground(false);
    await tester.pump(const Duration(seconds: 2));
    expect(settings.values['googleAutoSync'], 'false');
    expect(controller.phase, AutoSyncPhase.disabled);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('exit joins the current worker and saves one latest snapshot', (
    tester,
  ) async {
    final account = AccountService();
    await account.signIn();
    final session = Session()..hold = Completer<void>();
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    var exited = false;
    final exit = controller.flushOnExit().then((_) => exited = true);
    await tester.pump(Duration.zero);
    expect(exited, isFalse);
    session.hold!.complete();
    session.hold = null;
    await tester.pump(Duration.zero);
    await exit;
    expect(session.modes, [true, false]);
    expect(session.maxActive, 1);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('diagnostic pause stops an active worker without a timer retry', (
    tester,
  ) async {
    final account = AccountService();
    await account.signIn();
    final session = Session()..hold = Completer<void>();
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    final pause = controller.pauseDiagnostics(true);
    await tester.pump(Duration.zero);
    expect(
      () => session.cancellation!.check(),
      throwsA(isA<SyncTransportFailure>()),
    );
    session.hold!.complete();
    session.hold = null;
    await tester.pump(Duration.zero);
    await pause;
    controller.foreground(false);
    await tester.pump(const Duration(minutes: 2));
    expect(session.modes, [true]);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets(
    'network failure retries with backoff without a lifecycle event',
    (tester) async {
      final (controller, session) = await started(tester);
      session.failures.addAll([
        const SyncTransportFailure(SyncTransportIssue.network),
        const GoogleAccountFailure(GoogleAccountIssue.network),
      ]);
      controller.foreground(false);
      await tester.pump(Duration.zero);
      expect(session.modes, [true, false]);
      expect(controller.phase, AutoSyncPhase.retrying);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(session.modes, [true, false]);
      await tester.pump(const Duration(milliseconds: 500));
      expect(session.modes, [true, false, false]);
      expect(controller.phase, AutoSyncPhase.retrying);
      await tester.pump(const Duration(seconds: 3));
      expect(session.modes, [true, false, false]);
      await tester.pump(const Duration(seconds: 1));
      expect(session.modes, [true, false, false, false]);
      expect(controller.phase, AutoSyncPhase.synced);
      await tester.pump(const Duration(minutes: 10));
      expect(session.modes, hasLength(4));
      await tester.runAsync(controller.stop);
      controller.dispose();
    },
  );

  testWidgets('retry delay grows to five minutes and keeps going', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.failures.addAll(
      List.filled(
        12,
        const SyncTransportFailure(SyncTransportIssue.unavailable),
      ),
    );
    controller.foreground(false);
    await tester.pump(Duration.zero);
    for (var attempt = 0; attempt < 12; attempt++) {
      await tester.pump(const Duration(minutes: 5));
    }
    expect(session.modes.length, 14);
    expect(controller.phase, AutoSyncPhase.synced);
    session.failures.addAll(
      List.filled(9, const SyncTransportFailure(SyncTransportIssue.network)),
    );
    controller.foreground(true);
    controller.foreground(false);
    await tester.pump(Duration.zero);
    // 2+4+…+256 s before the ninth retry; the tenth waits the 5 minute cap.
    await tester.pump(const Duration(seconds: 510));
    expect(session.modes.length, 23);
    await tester.pump(const Duration(minutes: 3));
    expect(session.modes.length, 23);
    await tester.pump(const Duration(minutes: 2));
    expect(session.modes.length, 24);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('a failed startup recovery is retried as recovery', (
    tester,
  ) async {
    final account = AccountService();
    await account.signIn();
    final session = Session()
      ..failures.add(const SyncTransportFailure(SyncTransportIssue.network));
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
      random: _NoJitter(),
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(session.modes, [true]);
    await tester.pump(const Duration(seconds: 2));
    expect(session.modes, [true, true]);
    expect(controller.phase, AutoSyncPhase.synced);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  for (final (name, failure, phase) in [
    (
      'conflict',
      const SyncTransportFailure(SyncTransportIssue.conflict),
      AutoSyncPhase.conflict,
    ),
    (
      'reauthorize',
      const GoogleAccountFailure(GoogleAccountIssue.reauthorize),
      AutoSyncPhase.error,
    ),
    (
      'denied',
      const GoogleAccountFailure(GoogleAccountIssue.denied),
      AutoSyncPhase.error,
    ),
    (
      'repeated unauthorized',
      const SyncTransportFailure(SyncTransportIssue.unauthorized),
      AutoSyncPhase.error,
    ),
    (
      'a newer cloud format',
      const SyncTransportFailure(SyncTransportIssue.unsupportedVersion),
      AutoSyncPhase.error,
    ),
  ]) {
    testWidgets('$name is not retried automatically', (tester) async {
      final (controller, session) = await started(tester);
      session.failures.addAll([failure, failure]);
      controller.foreground(false);
      await tester.pump(Duration.zero);
      if (name == 'repeated unauthorized') {
        // The first 401 invalidated the token and earns one retry.
        expect(controller.phase, AutoSyncPhase.retrying);
        await tester.pump(const Duration(seconds: 2));
      }
      expect(controller.phase, phase);
      final attempts = session.modes.length;
      await tester.pump(const Duration(minutes: 30));
      expect(session.modes, hasLength(attempts));
      expect(controller.phase, phase);
      await tester.runAsync(controller.stop);
      controller.dispose();
    });
  }

  testWidgets('newer cloud snapshot is reported, not as an error', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.next = const AutoSyncResult(remoteNewer: true);
    controller.foreground(false);
    await tester.pump(Duration.zero);
    expect(controller.phase, AutoSyncPhase.remoteNewer);
    expect(controller.transportError, isNull);
    await tester.pump(const Duration(minutes: 10));
    expect(session.modes, [true, false]);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('a newer cloud format asks to update the app', (tester) async {
    final (controller, session) = await started(tester);
    session.failures.add(
      const SyncTransportFailure(SyncTransportIssue.unsupportedVersion),
    );
    controller.foreground(false);
    await tester.pump(Duration.zero);
    for (final locale in AppLocalizations.supportedLocales) {
      final l = lookupAppLocalizations(locale);
      expect(syncStatusLabel(l, controller), l.autoSyncUpdateRequired);
    }
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  final divergence = SyncDivergence(
    local: SyncVersionInfo(
      savedAt: DateTime.utc(2026, 11, 25, 9, 30),
      deviceName: 'Android',
    ),
    cloud: SyncVersionInfo(
      savedAt: DateTime.utc(2026, 11, 25, 10, 15),
      deviceName: 'Linux · desk',
    ),
  );

  testWidgets('a divergence pauses uploads until the user chooses', (
    tester,
  ) async {
    final changes = StreamController<void>.broadcast();
    final account = AccountService();
    await account.signIn();
    final session = Session()
      ..results.add(AutoSyncResult(divergence: divergence));
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: changes.stream,
      openSession: () async => session,
      apply: (_) async => true,
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(controller.phase, AutoSyncPhase.diverged);
    expect(controller.divergence, same(divergence));
    for (final locale in AppLocalizations.supportedLocales) {
      final l = lookupAppLocalizations(locale);
      expect(syncStatusLabel(l, controller), l.autoSyncDivergedShort);
    }
    // Edits are not uploaded and do not retry while the choice is open.
    changes.add(null);
    await tester.pump(const Duration(minutes: 5));
    expect(session.modes, hasLength(1));
    session.results.add(const AutoSyncResult());
    await tester.runAsync(
      () => controller.resolve(SyncDivergenceChoice.keepLocal),
    );
    expect(session.resolved, [SyncDivergenceChoice.keepLocal]);
    expect(controller.phase, AutoSyncPhase.synced);
    expect(controller.divergence, isNull);
    await tester.runAsync(controller.stop);
    controller.dispose();
    await changes.close();
  });

  testWidgets('a choice refused by an open editor keeps the divergence', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.results.addAll([
      AutoSyncResult(divergence: divergence),
      const AutoSyncResult(waitingForEditor: true),
    ]);
    controller.foreground(false);
    await tester.pump(Duration.zero);
    expect(controller.phase, AutoSyncPhase.diverged);
    await tester.runAsync(
      () => controller.resolve(SyncDivergenceChoice.takeCloud),
    );
    expect(controller.phase, AutoSyncPhase.diverged);
    expect(controller.divergence, same(divergence));
    expect(controller.choiceBlocked, isTrue);
    await tester.pump(const Duration(minutes: 1));
    expect(session.modes, hasLength(2));
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('sync now runs an entry exchange and records when it ended', (
    tester,
  ) async {
    final account = AccountService();
    await account.signIn();
    final session = Session();
    final at = DateTime.utc(2026, 11, 27, 19, 24);
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
      random: _NoJitter(),
      clock: () => at,
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(controller.syncedAt, at);
    await controller.syncNow();
    expect(session.enters, [true, true]);
    expect(controller.phase, AutoSyncPhase.synced);
    session.next = const AutoSyncResult(remoteNewer: true);
    await controller.syncNow();
    // Only a finished exchange moves the time.
    expect(controller.syncedAt, at);
    controller.dispose();
  });

  testWidgets(
    'sync now waiting for the current exchange rechecks admission after it',
    (tester) async {
      final (controller, session) = await started(tester);
      session.hold = Completer<void>();
      controller.foreground(false);
      await tester.pump(Duration.zero);
      expect(session.active, 1);
      final now = controller.syncNow();
      final disable = controller.setEnabled(false);
      await tester.pump(Duration.zero);
      session.hold!.complete();
      session.hold = null;
      await tester.pump(Duration.zero);
      await disable;
      await now;
      await tester.pump(const Duration(minutes: 10));
      expect(session.modes, hasLength(2));
      expect(controller.enabled, isFalse);
      expect(controller.phase, AutoSyncPhase.disabled);

      // Paused for network diagnostics while waiting: nothing runs either.
      await controller.setEnabled(true);
      session.hold = Completer<void>();
      controller.foreground(true);
      await tester.pump(Duration.zero);
      expect(session.modes, hasLength(3));
      final again = controller.syncNow();
      final pause = controller.pauseDiagnostics(true);
      await tester.pump(Duration.zero);
      session.hold!.complete();
      session.hold = null;
      await tester.pump(Duration.zero);
      await pause;
      await again;
      await tester.pump(const Duration(minutes: 10));
      expect(session.modes, hasLength(3));
      await tester.runAsync(controller.stop);
      controller.dispose();
    },
  );

  testWidgets('sync now given for the previous account does not run', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.hold = Completer<void>();
    controller.foreground(false);
    await tester.pump(Duration.zero);
    final now = controller.syncNow();
    await tester.pump(Duration.zero);
    final switched = controller.accountChanged(
      const GoogleDriveAccount(
        permissionId: 'other',
        email: 'other@example.com',
        displayName: 'Other',
      ),
    );
    session.hold!.complete();
    session.hold = null;
    await tester.pump(Duration.zero);
    await switched;
    await now;
    // Only the new account's own entry check, after the debounce.
    expect(session.modes, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    expect(session.modes, [true, false, true]);
    expect(session.enters, [true, false, true]);
    await tester.pump(const Duration(minutes: 10));
    expect(session.modes, hasLength(3));
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets(
    'a temporary failure of sync now is retried like a scheduled one',
    (tester) async {
      final (controller, session) = await started(tester);
      session.fail = true;
      await pumped(tester, controller.syncNow());
      expect(controller.phase, AutoSyncPhase.retrying);
      expect(session.modes, hasLength(2));
      session.fail = false;
      await tester.pump(const Duration(seconds: 2));
      expect(session.modes, hasLength(3));
      expect(session.enters.last, isTrue);
      expect(controller.phase, AutoSyncPhase.synced);
      await tester.pump(const Duration(minutes: 10));
      expect(session.modes, hasLength(3));

      // Retry-After is honoured for an explicit exchange too.
      session.failures.add(
        const SyncTransportFailure(
          SyncTransportIssue.rateLimited,
          retryAfter: Duration(minutes: 1),
        ),
      );
      await pumped(tester, controller.syncNow());
      expect(controller.phase, AutoSyncPhase.retrying);
      await tester.pump(const Duration(seconds: 59));
      expect(session.modes, hasLength(4));
      await tester.pump(const Duration(seconds: 1));
      expect(session.modes, hasLength(5));
      expect(controller.phase, AutoSyncPhase.synced);

      // A permanent failure waits for the user.
      session.failures.add(
        const SyncTransportFailure(SyncTransportIssue.storage),
      );
      await pumped(tester, controller.syncNow());
      expect(controller.phase, AutoSyncPhase.error);
      await tester.pump(const Duration(minutes: 10));
      expect(session.modes, hasLength(6));
      await tester.runAsync(controller.stop);
      controller.dispose();
    },
  );

  testWidgets(
    'a choice that failed for a moment is not repeated without the user',
    (tester) async {
      final (controller, session) = await started(tester);
      session.results.add(AutoSyncResult(divergence: divergence));
      controller.foreground(false);
      await tester.pump(Duration.zero);
      expect(controller.phase, AutoSyncPhase.diverged);
      session.failures.add(
        const SyncTransportFailure(SyncTransportIssue.network),
      );
      await pumped(tester, controller.resolve(SyncDivergenceChoice.takeCloud));
      expect(controller.phase, AutoSyncPhase.retrying);
      session.results.add(AutoSyncResult(divergence: divergence));
      await tester.pump(const Duration(seconds: 2));
      // The continuation is an ordinary exchange that shows the versions
      // again; the choice itself ran once.
      expect(session.resolved, [SyncDivergenceChoice.takeCloud]);
      expect(session.modes, hasLength(3));
      expect(controller.phase, AutoSyncPhase.diverged);
      await tester.runAsync(controller.stop);
      controller.dispose();
    },
  );

  testWidgets('a choice waiting for an exchange that settled it is dropped', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    session.results.add(AutoSyncResult(divergence: divergence));
    controller.foreground(false);
    await tester.pump(Duration.zero);
    expect(controller.phase, AutoSyncPhase.diverged);
    session.hold = Completer<void>();
    controller.foreground(true);
    await tester.pump(Duration.zero);
    final choice = controller.resolve(SyncDivergenceChoice.keepLocal);
    await tester.pump(Duration.zero);
    session.hold!.complete();
    session.hold = null;
    await tester.pump(Duration.zero);
    await choice;
    expect(controller.divergence, isNull);
    expect(session.resolved, isEmpty);
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('a dropped command keeps the exchange it replaced', (
    tester,
  ) async {
    final (controller, session) = await started(tester);
    // A debounced request is waiting; a stale choice arrives meanwhile.
    controller.request();
    await pumped(tester, controller.resolve(SyncDivergenceChoice.keepLocal));
    expect(session.resolved, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(session.modes, hasLength(2));
    await tester.runAsync(controller.stop);
    controller.dispose();
  });

  testWidgets('account row, status with sync now and the device hint', (
    tester,
  ) async {
    final account = AccountService();
    await account.signIn();
    final session = Session();
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
      random: _NoJitter(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: SingleChildScrollView(
            child: GoogleAccountPanel(
              service: account,
              sync: controller,
              showTitle: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('google-account'));
    expect(
      find.descendant(of: row, matching: find.text('Fixture User')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('fixture@example.com')),
      findsOneWidget,
    );
    expect(find.text('Connect another device'), findsNothing);
    expect(
      find.text(
        'To use another device, sign in there with the same Google account.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Today, '), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('google-sync-now')));
    await tester.pumpAndSettle();
    expect(session.enters, [true, true]);
    // Switching and signing out live in the account menu.
    expect(find.byKey(const ValueKey('google-sign-out')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('google-account-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('google-sign-out')), findsOneWidget);
    expect(find.byKey(const ValueKey('google-switch-account')), findsOneWidget);
    controller.dispose();
  });

  testWidgets('an exchange takes the renewed profile of the same account', (
    tester,
  ) async {
    final account = _ProfileAccountService();
    await account.signIn();
    final session = Session();
    final controller = AutoSyncController(
      accountService: account,
      settings: Settings(),
      changes: const Stream<void>.empty(),
      openSession: () async => session,
      apply: (_) async => true,
      random: _NoJitter(),
    );
    await tester.pump(Duration.zero);
    await tester.pump(Duration.zero);
    expect(controller.account!.photoUrl, isNull);
    const photo = 'https://lh3.googleusercontent.com/a/fixture=s64';
    // The access renewal of the exchange read a picture for this account.
    account.account = const GoogleDriveAccount(
      permissionId: 'fixture',
      email: 'fixture@example.com',
      displayName: 'Fixture User',
      photoUrl: photo,
    );
    await controller.syncNow();
    expect(controller.account!.photoUrl, photo);
    // Another account is a sign-in, never a profile update.
    account.account = const GoogleDriveAccount(
      permissionId: 'other',
      email: 'other@example.com',
      displayName: 'Other',
    );
    await controller.syncNow();
    expect(controller.account!.permissionId, 'fixture');
    controller.dispose();
  });
}

class _ProfileAccountService extends AccountService
    implements GoogleAccountProfileSource {}
