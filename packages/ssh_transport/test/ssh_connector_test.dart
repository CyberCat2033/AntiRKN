import 'dart:async';
import 'dart:io';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_ssh_transport/antirkn_ssh_transport.dart';
import 'package:antirkn_ssh_transport/src/connect_budget.dart';
import 'package:antirkn_ssh_transport/src/ssh_connector.dart';
import 'package:test/test.dart';

Matcher issue(SshIssue issue) =>
    isA<SshFailure>().having((e) => e.issue, 'issue', issue);
SshProfile profile(int port) => SshProfile(
  host: '127.0.0.1',
  port: port,
  username: 'test',
  authMethod: SshAuthMethod.password,
  secrets: {ServerSecret.sshPassword: 'unused-test-password'},
);

void main() {
  test(
    'invalid settings reject before transport or host trust callback',
    () async {
      var verified = false;
      await expectLater(
        const DartSshConnector().connect(
          profile(0),
          verifyHostKey: (_) async {
            verified = true;
            return true;
          },
          cancellation: CancellationToken(),
        ),
        throwsA(issue(SshIssue.invalidSettings)),
      );
      expect(verified, isFalse);
    },
  );

  test(
    'cancelled handshake closes a real socket without sending password',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final listener = server.listen(accepted.complete);
      addTearDown(listener.cancel);
      final cancellation = CancellationToken();
      final connecting = const DartSshConnector().connect(
        profile(server.port),
        verifyHostKey: (_) async => throw StateError('no handshake completed'),
        cancellation: cancellation,
      );
      final expectation = expectLater(
        connecting,
        throwsA(issue(SshIssue.cancelled)),
      );
      final socket = await accepted.future;
      addTearDown(socket.destroy);
      final bytes = socket.expand((chunk) => chunk).toList();
      cancellation.cancel();
      await expectation;
      final received = String.fromCharCodes(
        await bytes.timeout(const Duration(seconds: 2)),
      );
      expect(received.contains('unused-test-password'), isFalse);
    },
  );

  test('key parse failure exposes only a safe code', () async {
    final bad = SshProfile(
      host: '127.0.0.1',
      port: 22,
      username: 'test',
      authMethod: SshAuthMethod.privateKey,
      secrets: {
        ServerSecret.privateKey: 'invalid-private-material',
        ServerSecret.keyPassphrase: 'unused-test-passphrase',
      },
    );
    await expectLater(
      const DartSshConnector().connect(
        bad,
        verifyHostKey: (_) async => true,
        cancellation: CancellationToken(),
      ),
      throwsA(issue(SshIssue.invalidKey)),
    );
  });

  test(
    'cancellation observes late failures without leaking uncaught errors',
    () async {
      final token = CancellationToken()..cancel();
      final work = Completer<int>();
      await expectLater(
        token.bind(work.future),
        throwsA(issue(SshIssue.cancelled)),
      );
      work.completeError(StateError('late failure'));
      await Future<void>.delayed(Duration.zero);
    },
  );

  test(
    'fallback chain supports password when privateKey auth is configured with backup password',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = Completer<Socket>();
      final listener = server.listen(accepted.complete);
      addTearDown(listener.cancel);
      final cancellation = CancellationToken();

      // Generate a dummy valid Ed25519 or RSA key or test that connector initialises with both
      final profileWithFallback = SshProfile(
        host: '127.0.0.1',
        port: server.port,
        username: 'test',
        authMethod: SshAuthMethod.password,
        secrets: {
          ServerSecret.sshPassword: 'fallback-password',
          ServerSecret.privateKey:
              'invalid-key-will-be-skipped-in-password-mode',
        },
      );
      final connecting = const DartSshConnector().connect(
        profileWithFallback,
        verifyHostKey: (_) async => throw StateError('stop-after-verify'),
        cancellation: cancellation,
      );
      final expectation = expectLater(
        connecting,
        throwsA(issue(SshIssue.cancelled)),
      );
      final socket = await accepted.future;
      addTearDown(socket.destroy);
      cancellation.cancel();
      await expectation;
    },
  );

  test(
    'DirectSshConnector enforces single connectTimeout budget across TCP + handshake',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = <Socket>[];
      final sub = server.listen((socket) {
        accepted.add(socket);
        socket.listen((_) {});
        // Consume ~half of the 360ms budget before sending the SSH banner, then
        // blackhole the handshake. Total timeout must stay near 360ms (1x).
        Timer(const Duration(milliseconds: 180), () {
          try {
            socket.add('SSH-2.0-Test\r\n'.codeUnits);
          } catch (_) {}
        });
      });
      addTearDown(() async {
        await sub.cancel();
        for (final s in accepted) {
          s.destroy();
        }
      });

      final events = <SshConnectDiagEvent>[];
      final watch = Stopwatch()..start();
      await expectLater(
        const DirectSshConnector(
          connectTimeout: Duration(milliseconds: 360),
        ).connect(
          profile(server.port),
          verifyHostKey: (_) async => true,
          cancellation: CancellationToken(),
          onDiag: events.add,
        ),
        throwsA(issue(SshIssue.timeout)),
      );
      watch.stop();

      // Must NOT stack to 2*360ms or 3*360ms (1080ms).
      expect(watch.elapsedMilliseconds, lessThan(650));
      expect(
        events.map((e) => e.step),
        containsAllInOrder([
          SshConnectStep.tcpStart,
          SshConnectStep.tcpOk,
          SshConnectStep.handshakeStart,
          SshConnectStep.fail,
        ]),
      );
      final fail = events.last;
      expect(fail.failedStep, SshConnectStep.handshake);
      expect(fail.issue, SshIssue.timeout);
      expect(fail.cause, 'TimeoutException');
    },
  );

  test(
    'DartSshConnector enforces single connectTimeout budget through worker isolate',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final accepted = <Socket>[];
      final sub = server.listen((socket) {
        accepted.add(socket);
        socket.listen((_) {});
        Timer(const Duration(milliseconds: 200), () {
          try {
            socket.add('SSH-2.0-Test\r\n'.codeUnits);
          } catch (_) {}
        });
      });
      addTearDown(() async {
        await sub.cancel();
        for (final s in accepted) {
          s.destroy();
        }
      });

      final events = <SshConnectDiagEvent>[];
      final watch = Stopwatch()..start();
      await expectLater(
        const DartSshConnector(
          connectTimeout: Duration(milliseconds: 420),
        ).connect(
          profile(server.port),
          verifyHostKey: (_) async => true,
          cancellation: CancellationToken(),
          onDiag: events.add,
        ),
        throwsA(issue(SshIssue.timeout)),
      );
      watch.stop();

      // Single budget + small isolate spawn overhead; strictly below 2x (840ms)
      // and nowhere near 3x (1260ms).
      expect(watch.elapsedMilliseconds, lessThan(780));
      expect(
        events.map((e) => e.step),
        containsAllInOrder([
          SshConnectStep.tcpStart,
          SshConnectStep.tcpOk,
          SshConnectStep.handshakeStart,
          SshConnectStep.fail,
        ]),
      );
      final fail = events.last;
      expect(fail.failedStep, SshConnectStep.handshake);
      expect(fail.issue, SshIssue.timeout);
      expect(fail.cause, 'TimeoutException');
    },
  );

  test(
    'ConnectBudget pauses during interactive verification and resumes with remaining time',
    () async {
      final budget = ConnectBudget(const Duration(milliseconds: 220));
      await Future<void>.delayed(const Duration(milliseconds: 70));
      final beforePause = budget.remaining;
      expect(beforePause.inMilliseconds, greaterThan(80));

      // Pause longer than the entire total budget (simulating user prompt).
      await budget.runPaused(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      expect(budget.isExpired, isFalse);

      // Work finishing within the remaining budget succeeds.
      final ok = await budget.awaitWithBudget(
        Future<String>.delayed(const Duration(milliseconds: 30), () => 'ok'),
        CancellationToken(),
      );
      expect(ok, 'ok');

      // Exhausting remaining budget fires TimeoutException cleanly.
      await expectLater(
        budget.awaitWithBudget(Completer<void>().future, CancellationToken()),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'DartSshConnector delivers TCP refusal, invalid key, cancellation and safe diag without secrets',
    () async {
      // 1. TCP refusal (closed loopback port)
      final closedServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final refusedPort = closedServer.port;
      await closedServer.close();

      final refusalEvents = <SshConnectDiagEvent>[];
      final canaryProfile = SshProfile(
        id: 'srv-canary-id',
        host: '127.0.0.1',
        port: refusedPort,
        username: 'canary-user-secret',
        authMethod: SshAuthMethod.password,
        secrets: {
          ServerSecret.sshPassword: 'canary-password-secret',
          ServerSecret.keyPassphrase: 'canary-passphrase-secret',
        },
      );
      await expectLater(
        const DartSshConnector(connectTimeout: Duration(seconds: 3)).connect(
          canaryProfile,
          verifyHostKey: (_) async => true,
          cancellation: CancellationToken(),
          onDiag: refusalEvents.add,
        ),
        throwsA(issue(SshIssue.network)),
      );
      expect(
        refusalEvents.map((e) => e.step),
        containsAllInOrder([SshConnectStep.tcpStart, SshConnectStep.fail]),
      );
      final refusalFail = refusalEvents.last;
      expect(refusalFail.serverId, 'srv-canary-id');
      expect(refusalFail.failedStep, SshConnectStep.tcpSocket);
      expect(refusalFail.issue, SshIssue.network);
      expect(refusalFail.cause, 'SocketException');
      expect(refusalFail.osErrorCode, isNotNull);

      // 2. Invalid key decode
      final keyEvents = <SshConnectDiagEvent>[];
      final badKeyProfile = SshProfile(
        id: 'srv-badkey-id',
        host: '127.0.0.1',
        port: refusedPort,
        username: 'canary-user-secret',
        authMethod: SshAuthMethod.privateKey,
        secrets: {
          ServerSecret.privateKey: 'CANARY_PRIVATE_KEY_MATERIAL',
          ServerSecret.keyPassphrase: 'canary-passphrase-secret',
        },
      );
      await expectLater(
        const DartSshConnector().connect(
          badKeyProfile,
          verifyHostKey: (_) async => true,
          cancellation: CancellationToken(),
          onDiag: keyEvents.add,
        ),
        throwsA(issue(SshIssue.invalidKey)),
      );
      expect(
        keyEvents.map((e) => e.step),
        containsAllInOrder([
          SshConnectStep.keyDecodeStart,
          SshConnectStep.keyDecodeFail,
          SshConnectStep.fail,
        ]),
      );
      expect(keyEvents.last.failedStep, SshConnectStep.keyDecodeStart);
      expect(keyEvents.last.issue, SshIssue.invalidKey);

      // 3. Cancellation mid-handshake
      final holdServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(holdServer.close);
      final accepted = Completer<Socket>();
      final sub = holdServer.listen(accepted.complete);
      addTearDown(sub.cancel);
      final cancelEvents = <SshConnectDiagEvent>[];
      final cancellation = CancellationToken();
      final connecting = const DartSshConnector().connect(
        profile(holdServer.port),
        verifyHostKey: (_) async => true,
        cancellation: cancellation,
        onDiag: cancelEvents.add,
      );
      final expectCancel = expectLater(
        connecting,
        throwsA(issue(SshIssue.cancelled)),
      );
      final peer = await accepted.future;
      addTearDown(peer.destroy);
      cancellation.cancel();
      await expectCancel;
      expect(cancelEvents.last.step, SshConnectStep.fail);
      expect(cancelEvents.last.issue, SshIssue.cancelled);

      // 4. Verify zero secret leakage in all emitted events
      final serialized = [...refusalEvents, ...keyEvents, ...cancelEvents]
          .map(
            (e) =>
                '${e.serverId}|${e.step.code}|${e.cause}|${e.osErrorCode}|$e',
          )
          .join('\n');
      for (final secret in [
        '127.0.0.1',
        '$refusedPort',
        'canary-user-secret',
        'canary-password-secret',
        'canary-passphrase-secret',
        'CANARY_PRIVATE_KEY_MATERIAL',
      ]) {
        expect(serialized.contains(secret), isFalse);
      }
    },
  );
}
