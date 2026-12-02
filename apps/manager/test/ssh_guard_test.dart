import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/runner/runner_controller.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:antirkn_manager/ssh/ssh_panel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'runner_support.dart';
import 'ssh_guard_support.dart';
import 'ssh_support.dart';

SshGuardController guardController(
  GuardTransport remote, {
  String? Function()? identity,
  bool Function()? ready,
  RunnerTransport? Function()? transport,
}) {
  final c = SshGuardController(
    transport: transport ?? () => remote,
    identity: identity ?? () => 'server|key',
    password: () => null,
    ready: ready ?? () => true,
  )..pollInterval = const Duration(milliseconds: 10);
  addTearDown(c.dispose);
  return c;
}

Future<void> settle([int ms = 5]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  group('SshGuardState', () {
    test('reads the runner answer strictly', () {
      final state = SshGuardState.fromJson({
        ...guardFixture('pending'),
        'code': 'apt_failed',
        'ports': [22, 2222],
        'attempts': 2,
        'nextAttempt': 1800000000,
      });
      expect(state.phase, SshGuardPhase.pending);
      expect(state.code, 'apt_failed');
      expect(state.ports, [22, 2222]);
      expect(state.maxRetry, 5);
      expect(state.findTime, const Duration(minutes: 10));
      expect(state.banTime, const Duration(minutes: 30));
      expect(state.banned, isNull);
      expect(state.attempts, 2);
      expect(state.maxAttempts, 4);
      expect(
        state.nextAttempt,
        DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true),
      );
      expect(state.settling, isTrue);
      expect(state.retryable, isTrue, reason: 'a failed attempt waits');
      expect(() => state.ports.add(1), throwsUnsupportedError);
    });

    test('settling and retryable follow the phase', () {
      for (final phase in SshGuardPhase.values) {
        final state = SshGuardState.fromJson(guardFixture(phase.name));
        expect(
          state.settling,
          const {
            SshGuardPhase.pending,
            SshGuardPhase.installing,
            SshGuardPhase.configuring,
          }.contains(phase),
          reason: phase.name,
        );
        expect(
          state.retryable,
          const {
            SshGuardPhase.failed,
            SshGuardPhase.degraded,
            SshGuardPhase.removed,
          }.contains(phase),
          reason: phase.name,
        );
      }
      final requested = SshGuardState.fromJson({
        ...guardFixture('failed'),
        'retryRequested': true,
      });
      expect(requested.settling, isTrue);
      expect(requested.retryable, isFalse);
    });

    test('rejects an answer out of its range', () {
      final broken = <String, Object?>{
        'state': 'banned',
        'code': 'ok',
        'ports': [0],
        'maxRetry': 0,
        'findTime': 0,
        'banTime': 86401,
        'banned': -1,
        'attempts': '1',
        'maxAttempts': 0,
        'nextAttempt': 0,
        'retryRequested': null,
      };
      for (final MapEntry(:key, :value) in broken.entries) {
        expect(
          () => SshGuardState.fromJson({...guardFixture(), key: value}),
          throwsFormatException,
          reason: key,
        );
      }
      for (final ports in [
        [22, 22],
        [65536],
        ['22'],
        null,
        List.generate(65, (i) => i + 1),
      ]) {
        expect(
          () => SshGuardState.fromJson({...guardFixture(), 'ports': ports}),
          throwsFormatException,
          reason: '$ports',
        );
      }
      expect(
        () => SshGuardState.fromJson({...guardFixture(), 'code': 'leak'}),
        throwsFormatException,
      );
      // The whole response is refused, as for the other runner answers.
      expect(
        () => RunnerResponse.fromJson({
          'version': 1,
          'code': 'ok',
          'alive': true,
          'jobs': <Object?>[],
          'sshGuard': {...guardFixture(), 'state': 'banned'},
        }),
        throwsFormatException,
      );
    });

    test('reads the banned addresses strictly', () {
      final state = SshGuardState.fromJson(guardFixture());
      expect(
        [for (final b in state.bans!) b.address],
        ['203.0.113.7', '2001:db8::42'],
      );
      expect(state.bans!.first.left, const Duration(minutes: 27));
      final unknown = SshGuardState.fromJson({
        ...guardFixture(),
        'bans': [
          {'address': '203.0.113.7', 'left': null},
        ],
      });
      expect(unknown.bans!.single.left, isNull);
      expect(SshGuardState.fromJson(guardFixture('failed')).bans, isNull);
      for (final bans in [
        'x',
        [
          {'address': '203.0.113.7'},
        ],
        [
          {'address': '203.0.113.7', 'left': -1},
        ],
        [
          {'address': 'host.example', 'left': 1},
        ],
        [
          {'address': '203.0.113.7 ; reboot', 'left': 1},
        ],
        [
          {'address': '203.0.113.7', 'left': 1, 'extra': 1},
        ],
        [
          {'address': '203.0.113.7', 'left': 1},
          {'address': '203.0.113.7', 'left': 2},
        ],
        List.generate(101, (i) => {'address': '10.0.0.$i', 'left': 1}),
      ]) {
        expect(
          () => SshGuardState.fromJson({...guardFixture(), 'bans': bans}),
          throwsFormatException,
          reason: '$bans',
        );
      }
    });

    test('the on/off flag is required', () {
      for (final value in [null, 'true', 1]) {
        expect(
          () => SshGuardState.fromJson({...guardFixture(), 'enabled': value}),
          throwsFormatException,
          reason: '$value',
        );
      }
      final off = SshGuardState.fromJson(guardFixture('disabled'));
      expect(
        (off.phase, off.enabled, off.switching),
        (SshGuardPhase.disabled, false, false),
      );
      final foreign = SshGuardState.fromJson({
        ...guardFixture('foreign'),
        'enabled': false,
      });
      expect(foreign.switching, isFalse, reason: 'never ours to switch');
    });

    test('requests match the runner contract', () {
      expect(RunnerRequest.sshGuardState().json, {
        'version': 1,
        'action': 'ssh_guard_state',
      });
      expect(RunnerRequest.sshGuardRetry().json, {
        'version': 1,
        'action': 'ssh_guard_retry',
      });
      expect(RunnerRequest.sshGuardEnabled(false).json, {
        'version': 1,
        'action': 'ssh_guard_disable',
      });
      expect(RunnerRequest.sshGuardEnabled(true).json, {
        'version': 1,
        'action': 'ssh_guard_enable',
      });
      expect(RunnerRequest.sshGuardUnban('2001:db8::42').json, {
        'version': 1,
        'action': 'ssh_guard_unban',
        'address': '2001:db8::42',
      });
      expect(
        () => RunnerRequest.sshGuardUnban('203.0.113.7; reboot'),
        throwsA(anything),
      );
    });
  });

  group('SshGuardController', () {
    test('turning off and on asks the runner and watches it apply', () async {
      final remote = GuardTransport();
      final c = guardController(remote);
      await c.refresh();
      expect(c.state!.switchable, isTrue);
      await c.setEnabled(false);
      expect(remote.switches, [false]);
      expect(remote.submissions, 0);
      expect(c.state!.enabled, isFalse);
      expect(c.state!.switching, isTrue);
      expect(c.state!.settling, isTrue);
      expect(c.state!.retryable, isFalse);
      // The daemon got there.
      remote.guard = guardFixture('disabled');
      await c.refresh();
      expect(c.state!.switching, isFalse);
      expect(c.state!.settling, isFalse);
      await c.setEnabled(false); // Already off: nothing asked.
      expect(remote.switches, [false]);
      await c.setEnabled(true);
      expect(remote.switches, [false, true]);
      expect(c.state!.switching, isTrue);
      // A refusal is told, as for Retry.
      remote.guard = guardFixture();
      await c.refresh();
      remote.switchCode = 'ssh_guard_foreign';
      await c.setEnabled(false);
      expect(c.retryIssue, 'ssh_guard_foreign');
      // Foreign and unsupported have no switch.
      remote.guard = guardFixture('foreign');
      await c.refresh();
      await c.setEnabled(false);
      expect(remote.switches.length, 3);
    });

    test('unban lifts one ban and takes the answer', () async {
      final remote = GuardTransport();
      final c = guardController(remote);
      await c.refresh();
      final pending = c.unban('203.0.113.7');
      expect(c.unbanning, '203.0.113.7');
      expect(c.acting, isTrue);
      expect(
        await c.unban('2001:db8::42'),
        'conflict',
        reason: 'one at a time',
      );
      expect(await pending, isNull);
      expect(remote.unbans, ['203.0.113.7']);
      expect(c.unbanning, isNull);
      expect([for (final b in c.state!.bans!) b.address], ['2001:db8::42']);
      expect(c.state!.banned, 1);
      expect(remote.submissions, 0);
    });

    test('a refused unban says why and reads the guard again', () async {
      final remote = GuardTransport()..unbanCode = 'ssh_guard_service_failed';
      final c = guardController(remote);
      await c.refresh();
      final reads = remote.reads;
      expect(await c.unban('203.0.113.7'), 'ssh_guard_service_failed');
      await settle();
      expect(remote.reads, reads + 1);
      remote.guardThrows = const SshFailure(SshIssue.network);
      expect(await c.unban('203.0.113.7'), 'ssh:network');
      remote.guardThrows = null;
      // Only an active or degraded guard has bans to lift.
      remote.guard = guardFixture('failed');
      await c.refresh();
      expect(await c.unban('203.0.113.7'), 'conflict');
      expect(remote.unbans, ['203.0.113.7', '203.0.113.7']);
    });

    test('an older read never replaces a retry the runner took', () async {
      final remote = GuardTransport()..guard = guardFixture('failed');
      final c = guardController(remote);
      await c.refresh();
      // A read is under way when the person taps Retry; its answer, the
      // state before the retry, comes last.
      remote.readGate = Completer<void>();
      final read = c.refresh();
      await settle();
      await c.retry();
      expect(c.state!.retryRequested, isTrue);
      remote.guard = guardFixture('failed');
      remote.readGate!.complete();
      remote.readGate = null;
      await read;
      expect(c.state!.retryRequested, isTrue);
      expect(c.state!.retryable, isFalse);
    });

    test('a watching page polls only while the guard settles', () async {
      final remote = GuardTransport()..guard = guardFixture('installing');
      final c = guardController(remote);
      await c.refresh();
      expect(c.state!.phase, SshGuardPhase.installing);
      await settle(40);
      expect(remote.reads, 1, reason: 'no page watches: no polling');

      final stop = c.watch();
      await settle(40);
      expect(remote.reads, greaterThan(2));
      remote.guard = guardFixture('active');
      await settle(30);
      expect(c.state!.phase, SshGuardPhase.active);
      expect(c.state!.banned, 2);
      final settled = remote.reads;
      await settle(40);
      expect(remote.reads, settled, reason: 'active: polling stopped');

      remote.guard = guardFixture('configuring');
      await c.refresh();
      await settle(30);
      expect(remote.reads, greaterThan(settled + 1));
      stop();
      stop(); // A second call is harmless.
      final left = remote.reads;
      await settle(40);
      expect(remote.reads, left, reason: 'the page went away');
      expect(c.watched, isFalse);
    });

    test('opening the page reads the guard at once', () async {
      final remote = GuardTransport();
      final c = guardController(remote);
      final stop = c.watch();
      await settle();
      expect(remote.reads, 1);
      expect(c.state!.phase, SshGuardPhase.active);
      stop();
    });

    test('an older runner hides the guard; a busy one keeps the last '
        'state', () async {
      final remote = GuardTransport();
      final c = guardController(remote);
      await c.refresh();
      expect(c.state, isNotNull);

      remote.guardCode = 'busy';
      await c.refresh();
      expect(c.state!.phase, SshGuardPhase.active);
      expect(c.readFailed, isTrue);

      remote.guardThrows = const SshFailure(SshIssue.network);
      await c.refresh();
      expect(c.state, isNotNull);
      expect(c.readFailed, isTrue);

      remote
        ..guardThrows = null
        ..guardCode = 'invalid';
      await c.refresh();
      expect(c.state, isNull);
      expect(c.readFailed, isFalse);
    });

    test('nothing is read before the runner is ready or for another '
        'server', () async {
      final remote = GuardTransport();
      var ready = false;
      var identity = 'server|key';
      final c = guardController(
        remote,
        ready: () => ready,
        identity: () => identity,
      );
      await c.refresh();
      expect(remote.reads, 0);
      ready = true;
      await c.refresh();
      expect(c.state, isNotNull);
      identity = 'server|replaced';
      expect(c.state, isNull);
    });

    test('a read in flight is not repeated and a lost session drops '
        'it', () async {
      final remote = GuardTransport()..readGate = Completer<void>();
      final c = guardController(remote);
      final first = c.refresh();
      unawaited(c.refresh());
      expect(c.reading, isTrue);
      c.disconnected();
      expect(c.reading, isFalse);
      remote.readGate!.complete();
      await first;
      expect(remote.reads, 1);
      expect(c.state, isNull, reason: 'the dropped answer is not taken');
    });

    test('retry asks the runner once and shows the accepted state', () async {
      final remote = GuardTransport()..guard = guardFixture('active');
      final c = guardController(remote);
      await c.refresh();
      await c.retry();
      expect(remote.retries, 0, reason: 'an active guard needs no retry');

      remote.guard = guardFixture('failed');
      await c.refresh();
      final retry = c.retry();
      expect(c.retrying, isTrue);
      unawaited(c.retry());
      await retry;
      expect(remote.retries, 1);
      expect(c.retrying, isFalse);
      expect(c.retryIssue, isNull);
      expect(c.state!.retryRequested, isTrue);
      expect(c.state!.settling, isTrue);
    });

    test('a refused retry tells why and reads the guard again', () async {
      final remote = GuardTransport()..guard = guardFixture('removed');
      final c = guardController(remote);
      await c.refresh();
      remote
        ..retryCode = 'ssh_guard_foreign'
        ..guard = guardFixture('foreign');
      await c.retry();
      await settle();
      expect(c.retryIssue, 'ssh_guard_foreign');
      expect(c.state!.phase, SshGuardPhase.foreign);

      remote.guard = guardFixture('degraded');
      await c.refresh();
      remote.guardThrows = const SshFailure(SshIssue.disconnected);
      await c.retry();
      expect(c.retryIssue, 'ssh:disconnected');
      remote.guardThrows = null;
      await c.refresh();
      expect(c.retryIssue, isNull, reason: 'the server answers again');
    });

    test('a refusal goes once the state no longer needs it', () async {
      final remote = GuardTransport()..guard = guardFixture('degraded');
      final c = guardController(remote);
      await c.refresh();
      // The daemon mended it meanwhile: the runner refuses, the read shows
      // it active, and the conflict says nothing more.
      remote
        ..retryCode = 'conflict'
        ..guard = guardFixture('active');
      await c.retry();
      await settle();
      expect(c.state!.phase, SshGuardPhase.active);
      expect(c.retryIssue, isNull);

      // A refusal that still explains a failed guard stays.
      remote
        ..retryCode = 'ssh_guard_failed'
        ..guard = guardFixture('failed');
      await c.refresh();
      await c.retry();
      await settle();
      expect(c.retryIssue, 'ssh_guard_failed');
      await c.refresh();
      expect(c.retryIssue, 'ssh_guard_failed');
      remote.guard = guardFixture('installing');
      await c.refresh();
      expect(c.retryIssue, isNull);
    });

    test('a failed attempt far ahead is read rarely', () async {
      final now = DateTime.utc(2026, 12, 2, 12);
      final remote = GuardTransport()
        ..guard = {
          ...guardFixture('pending'),
          'attempts': 2,
          'nextAttempt':
              now.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
        };
      final c = guardController(remote)
        ..clock = (() => now)
        ..slowPollInterval = const Duration(milliseconds: 200);
      final unwatch = c.watch();
      addTearDown(unwatch);
      await settle();
      expect(c.state!.waitsAfterFailure, isTrue);
      expect(c.state!.retryable, isTrue);
      expect(c.polling, c.slowPollInterval);

      // Close to it, or once a retry is asked for, often again.
      remote.guard = {
        ...remote.guard,
        'nextAttempt': now.millisecondsSinceEpoch ~/ 1000,
      };
      await c.refresh();
      expect(c.polling, c.pollInterval);
      unwatch();
      expect(c.polling, isNull);
    });
  });

  group('with the server connection', () {
    Future<(SshController, FakeVault, FakeConnector)> connected(
      RunnerTransport? remote, {
      Duration Function(int)? reconnectDelay,
    }) async {
      final vault = FakeVault(), connector = FakeConnector();
      connector.connection.runner = remote;
      final c = controller(vault, connector, reconnectDelay: reconnectDelay);
      addTearDown(c.dispose);
      addTearDown(c.network.dispose);
      await prepare(c);
      await c.save();
      vault.saved = vault.saved!.withHostKey(connector.key);
      await c.connect();
      await c.runner.waitUntilIdle();
      await settle(20);
      return (c, vault, connector);
    }

    test('the guard is read once the runner is ready; its work is not a '
        'job', () async {
      final remote = GuardTransport()..guard = guardFixture('installing');
      final (c, _, _) = await connected(remote);
      expect(c.runner.sshGuard.state!.phase, SshGuardPhase.installing);
      expect(c.runner.hasUnfinishedJob, isFalse);
      expect(c.runner.canRequestAction, isTrue);
      // What the guide reads as "installing components" (main.dart).
      expect(c.runner.installing('panel'), isFalse);
      expect(remote.submissions, 0);

      remote.guard = guardFixture('failed');
      await c.runner.sshGuard.refresh();
      await c.runner.sshGuard.retry();
      expect(remote.retries, 1);
      expect(c.runner.hasUnfinishedJob, isFalse);
      expect(c.runner.canRequestAction, isTrue);
      expect(remote.submissions, 0);
    });

    test('an older runner leaves the guard hidden', () async {
      final remote = GuardTransport()..guardCode = 'invalid';
      final (c, _, _) = await connected(remote);
      expect(remote.reads, 1);
      expect(c.runner.sshGuard.state, isNull);
    });

    test('a refused login is never retried on its own', () async {
      final remote = GuardTransport();
      final (c, _, connector) = await connected(
        remote,
        reconnectDelay: (_) => Duration.zero,
      );
      c.runner.selected = runnerJob('a' * 32); // Reconnects follow jobs.
      final previous = connector.connection;
      connector
        ..connection = (FakeConnection()..runner = remote)
        ..failWith = (_) => const SshFailure(SshIssue.authentication);
      previous.close();
      await settle(60);
      expect(c.error, SshIssue.authentication);
      expect(connector.calls, 2, reason: 'one reconnect, then it stops');
    });

    test('a refused connection after a refused login may be a ban', () async {
      final remote = GuardTransport()..guard = guardFixture('failed');
      final (c, _, connector) = await connected(remote);
      var now = DateTime.utc(2026, 12, 2, 12);
      c.clock = () => now;
      c.disconnect();
      connector.failWith = (_) => const SshFailure(SshIssue.authentication);
      await c.connect();
      expect(c.error, SshIssue.authentication);
      expect(c.possiblyBanned, isFalse, reason: 'a refused login itself');

      for (final issue in [SshIssue.network, SshIssue.timeout]) {
        connector.failWith = (_) => SshFailure(issue);
        await c.connect();
        expect(c.error, issue);
        expect(c.possiblyBanned, isTrue, reason: issue.name);
        final l = lookupAppLocalizations(const Locale('en'));
        expect(
          sshErrorLabel(l, c),
          '${sshIssueLabel(l, issue)} ${l.sshPossiblyBanned(30)}',
        );
      }
      connector.failWith = (_) => const SshFailure(SshIssue.hostKeyRejected);
      await c.connect();
      expect(c.possiblyBanned, isFalse);
      expect(
        sshErrorLabel(lookupAppLocalizations(const Locale('en')), c),
        sshIssueLabel(
          lookupAppLocalizations(const Locale('en')),
          SshIssue.hostKeyRejected,
        ),
      );

      // The hint counts down from the refused login.
      now = now.add(const Duration(minutes: 25));
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.possibleBan, const Duration(minutes: 5));

      // After the ban time the refusal says nothing more.
      now = now.add(const Duration(minutes: 6));
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.possiblyBanned, isFalse);

      // A login that went through clears the earlier refusal.
      now = DateTime.utc(2026, 12, 2, 13);
      connector.failWith = (_) => const SshFailure(SshIssue.authentication);
      await c.connect();
      connector
        ..failWith = null
        ..connection = (FakeConnection()..runner = remote);
      await c.connect();
      expect(c.stage, SshStage.connected);
      c.disconnect();
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.possiblyBanned, isFalse);
    });

    test('a guard turned off never hints at a ban', () async {
      final remote = GuardTransport()..guard = guardFixture('disabled');
      final (c, _, connector) = await connected(remote);
      expect(c.runner.sshGuard.state!.phase, SshGuardPhase.disabled);
      c.disconnect();
      connector.failWith = (_) => const SshFailure(SshIssue.authentication);
      await c.connect();
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.error, SshIssue.network);
      expect(c.possiblyBanned, isFalse);
    });

    test('a known active guard makes a refused connection a possible '
        'ban', () async {
      final remote = GuardTransport();
      final (c, _, connector) = await connected(remote);
      expect(c.runner.sshGuard.state!.phase, SshGuardPhase.active);
      c.disconnect();
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.possiblyBanned, isTrue);
      expect(c.possibleBan, const Duration(minutes: 30));
      // A running job (a restart) takes SSH down on purpose.
      c.runner.selected = runnerJob('a' * 32);
      expect(c.runner.hasUnfinishedJob, isTrue);
      expect(c.possiblyBanned, isFalse);
      c.runner.selected = null;
      // A timeout alone is no sign of a ban: fail2ban refuses at once.
      connector.failWith = (_) => const SshFailure(SshIssue.timeout);
      await c.connect();
      expect(c.possiblyBanned, isFalse);
    });

    test('without a known guard a refused connection is just that', () async {
      final remote = GuardTransport()..guardCode = 'invalid';
      final (c, _, connector) = await connected(remote);
      c.disconnect();
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.possiblyBanned, isFalse);
    });
  });
}
