import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:antirkn_manager/sync/sync_diag.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ssh_support.dart';

void main() {
  late List<String> lines;

  setUp(() {
    lines = <String>[];
    debugSetSyncDiagSink(DiagnosticSink(enabled: true, output: lines.add));
  });

  tearDown(() => debugSetSyncDiagSink(DiagnosticSink.platform()));

  test('logs full ssh_connect lifecycle to sync_diag on success', () async {
    final vault = FakeVault(), connector = FakeConnector();
    connector.diagOnConnect = (profile) => [
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpStart,
        elapsedMs: 4,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpOk,
        elapsedMs: 25,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.handshakeStart,
        elapsedMs: 26,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.hostKeyVerify,
        elapsedMs: 70,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.hostKeyOk,
        elapsedMs: 72,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.authOk,
        elapsedMs: 120,
      ),
    ];
    final c = controller(vault, connector, serverId: 'srv-1');
    addTearDown(c.dispose);
    addTearDown(c.network.dispose);
    await prepare(c);

    await c.connect();

    expect(c.stage, SshStage.connected);
    expect(
      lines,
      containsAllInOrder([
        startsWith(
          'sync_diag ssh_connect start server=srv-1 auth=password '
          'hasJump=false trustFirst=true replace=false interactive=true',
        ),
        contains('ssh_connect server=srv-1 step=tcp_start ms=4'),
        contains('ssh_connect server=srv-1 step=tcp_ok ms=25'),
        contains('ssh_connect server=srv-1 step=handshake_start ms=26'),
        contains('ssh_connect server=srv-1 step=host_key_verify ms=70'),
        contains('ssh_connect server=srv-1 step=host_key_ok ms=72'),
        contains('ssh_connect server=srv-1 step=auth_ok ms=120'),
        contains('ssh_connect server=srv-1 step=privileges_start'),
        contains('ssh_connect server=srv-1 step=privileges_ok'),
        contains('ssh_connect server=srv-1 step=observe_start'),
        contains('ssh_connect server=srv-1 step=observe_ok'),
        contains('ssh_connect connected server=srv-1 ms='),
      ]),
    );
  });

  test('logs TCP refusal and timeout step + safe cause to sync_diag', () async {
    final vault = FakeVault(), connector = FakeConnector();
    final c = controller(vault, connector, serverId: 'srv-net');
    addTearDown(c.dispose);
    addTearDown(c.network.dispose);
    await prepare(c);

    connector.diagOnConnect = (profile) => [
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpStart,
        elapsedMs: 2,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.fail,
        failedStep: SshConnectStep.tcpSocket,
        issue: SshIssue.network,
        cause: 'SocketException',
        osErrorCode: 111,
        elapsedMs: 18,
      ),
    ];
    connector.failWith = (_) => const SshFailure(SshIssue.network);

    await c.connect();

    expect(c.error, SshIssue.network);
    expect(
      lines.any(
        (line) =>
            line.contains('ssh_connect fail server=srv-net step=tcp_socket') &&
            line.contains('issue=network') &&
            line.contains('cause=SocketException') &&
            line.contains('os=111'),
      ),
      isTrue,
    );

    lines.clear();
    connector.diagOnConnect = (profile) => [
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpStart,
        elapsedMs: 2,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpOk,
        elapsedMs: 15,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.handshakeStart,
        elapsedMs: 16,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.fail,
        failedStep: SshConnectStep.handshake,
        issue: SshIssue.timeout,
        cause: 'TimeoutException',
        elapsedMs: 60001,
      ),
    ];
    connector.failWith = (_) => const SshFailure(SshIssue.timeout);

    await c.connect();

    expect(c.error, SshIssue.timeout);
    expect(
      lines.any(
        (line) =>
            line.contains('ssh_connect fail server=srv-net step=handshake') &&
            line.contains('issue=timeout') &&
            line.contains('cause=TimeoutException'),
      ),
      isTrue,
    );
  });

  test('logs authentication failure and cancellation to sync_diag', () async {
    final vault = FakeVault(), connector = FakeConnector();
    final c = controller(vault, connector, serverId: 'srv-auth');
    addTearDown(c.dispose);
    addTearDown(c.network.dispose);
    await prepare(c);

    connector.diagOnConnect = (profile) => [
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpStart,
        elapsedMs: 2,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.tcpOk,
        elapsedMs: 12,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.handshakeStart,
        elapsedMs: 13,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.hostKeyOk,
        elapsedMs: 30,
      ),
      SshConnectDiagEvent(
        serverId: profile.id,
        step: SshConnectStep.fail,
        failedStep: SshConnectStep.auth,
        issue: SshIssue.authentication,
        cause: 'SSHAuthFailError',
        elapsedMs: 65,
      ),
    ];
    connector.failWith = (_) => const SshFailure(SshIssue.authentication);

    await c.connect();

    expect(c.error, SshIssue.authentication);
    expect(
      lines.any(
        (line) =>
            line.contains('ssh_connect fail server=srv-auth step=auth') &&
            line.contains('issue=authentication') &&
            line.contains('cause=SSHAuthFailError'),
      ),
      isTrue,
    );

    // Cancellation
    lines.clear();
    connector.diagOnConnect = null;
    connector.failWith = null;
    connector.hold = Completer<void>();
    final work = c.connect();
    await Future<void>.delayed(Duration.zero);
    c.disconnect();
    await work;

    expect(
      lines.any(
        (line) =>
            line.contains('ssh_connect fail server=srv-auth') &&
            line.contains('issue=cancelled'),
      ),
      isTrue,
    );
  });

  test('logs interactive replaceServer host_key prompt and decision', () async {
    final vault = FakeVault(), connector = FakeConnector();
    final c = controller(vault, connector, serverId: 'srv-replace');
    addTearDown(c.dispose);
    addTearDown(c.network.dispose);
    await prepare(c);
    await c.save();
    vault.saved = vault.saved!.withHostKey(
      const TrustedHostKey('ssh-ed25519', 'SHA256:old-key'),
    );

    await c.connect();
    expect(c.error, SshIssue.hostKeyChanged);

    lines.clear();
    final replacing = c.replaceServer();
    await Future<void>.delayed(Duration.zero);
    expect(c.stage, SshStage.verifying);
    c.decide(true);
    await replacing;

    expect(c.stage, SshStage.connected);
    expect(
      lines,
      containsAllInOrder([
        contains('step=host_key_prompt'),
        contains('step=host_key_decision accepted=true'),
        contains('ssh_connect connected server=srv-replace'),
      ]),
    );
  });

  test(
    'never leaks host, IP, port, username, secrets or arbitrary exception text in sync_diag',
    () async {
      final vault = FakeVault(), connector = FakeConnector();
      final c = controller(vault, connector, serverId: 'srv-canary');
      addTearDown(c.dispose);
      addTearDown(c.network.dispose);
      await c.initialise();

      const canaryHost = '198.51.100.42';
      const canaryPort = '49152';
      const canaryUser = 'secret-admin-99';
      const canaryPassword = 'super-secret-ssh-password';
      const canaryPassphrase = 'super-secret-key-passphrase';
      const canarySudo = 'super-secret-sudo-password';
      const canaryKey = 'CANARY_PRIVATE_KEY_PAYLOAD';
      const canaryBanner = 'SSH-2.0-SecretBanner_9.9';

      c.host.text = canaryHost;
      c.port.text = canaryPort;
      c.username.text = canaryUser;
      c.password.text = canaryPassword;
      c.passphrase.text = canaryPassphrase;
      c.sudoPassword.text = canarySudo;
      await vault.saveProfile(
        SshProfile(
          id: 'srv-canary',
          host: canaryHost,
          port: int.parse(canaryPort),
          username: canaryUser,
          authMethod: SshAuthMethod.password,
          secrets: {
            ServerSecret.sshPassword: canaryPassword,
            ServerSecret.keyPassphrase: canaryPassphrase,
            ServerSecret.sudoPassword: canarySudo,
            ServerSecret.privateKey: canaryKey,
          },
        ),
      );
      c.initialise();
      await Future<void>.delayed(Duration.zero);

      connector.failWith = (_) => Exception(
        '$canaryHost:$canaryPort user=$canaryUser pass=$canaryPassword '
        'key=$canaryKey banner=$canaryBanner',
      );

      await c.connect();

      expect(lines, isNotEmpty);
      final joined = lines.join('\n');
      for (final secret in [
        canaryHost,
        canaryPort,
        canaryUser,
        canaryPassword,
        canaryPassphrase,
        canarySudo,
        canaryKey,
        canaryBanner,
      ]) {
        expect(joined.contains(secret), isFalse);
      }
      expect(joined, contains('cause=UnexpectedError'));
    },
  );
}
