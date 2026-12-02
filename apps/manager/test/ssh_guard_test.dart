import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/runner/runner_controller.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'runner_support.dart';
import 'ssh_support.dart';

Map<String, dynamic> guardFixture([String state = 'active']) => {
  'state': state,
  'code': null,
  'ports': [22],
  'maxRetry': 5,
  'findTime': 600,
  'banTime': 1800,
  'banned': state == 'active' ? 2 : null,
  'attempts': 0,
  'maxAttempts': 4,
  'nextAttempt': null,
  'retryRequested': false,
};

/// A runner that knows the guard's actions ([guardCode] `invalid`: one
/// that does not).
class GuardTransport extends FakeRunnerTransport {
  GuardTransport() : super(MemoryRunnerJournal()) {
    installed = true;
  }

  Map<String, dynamic> guard = guardFixture();
  String guardCode = 'ok';
  String retryCode = 'ok';
  Object? guardThrows;
  int reads = 0, retries = 0;
  Completer<void>? readGate;

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'];
    if (action != 'ssh_guard_state' && action != 'ssh_guard_retry') {
      return super.request(request, cancellation, sudoPassword: sudoPassword);
    }
    requests.add(request);
    final retry = action == 'ssh_guard_retry';
    if (retry) {
      retries++;
    } else {
      reads++;
      await readGate?.future;
    }
    if (guardThrows case final error?) throw error;
    final code = retry && retryCode != 'ok' ? retryCode : guardCode;
    if (retry && code == 'ok') {
      guard = {...guard, 'state': 'pending', 'retryRequested': true};
    }
    return RunnerResponse.fromJson({
      'version': 1,
      'code': code,
      'alive': true,
      'jobs': <Object?>[],
      if (code == 'ok') 'sshGuard': guard,
    });
  }
}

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
      expect(state.retryable, isFalse);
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

    test('requests match the runner contract', () {
      expect(RunnerRequest.sshGuardState().json, {
        'version': 1,
        'action': 'ssh_guard_state',
      });
      expect(RunnerRequest.sshGuardRetry().json, {
        'version': 1,
        'action': 'ssh_guard_retry',
      });
    });
  });

  group('SshGuardController', () {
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
      }
      connector.failWith = (_) => const SshFailure(SshIssue.hostKeyRejected);
      await c.connect();
      expect(c.possiblyBanned, isFalse);

      // After the ban time the refusal says nothing more.
      now = now.add(const Duration(minutes: 31));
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

    test('a known active guard makes a refused connection a possible '
        'ban', () async {
      final remote = GuardTransport();
      final (c, _, connector) = await connected(remote);
      expect(c.runner.sshGuard.state!.phase, SshGuardPhase.active);
      c.disconnect();
      connector.failWith = (_) => const SshFailure(SshIssue.network);
      await c.connect();
      expect(c.possiblyBanned, isTrue);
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
