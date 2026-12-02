// rebrand-legacy: stage D removes this file with the scenario.
//
// The app's own runner upgrade on a v94 server that only admits a hardened
// user by password (PermitRootLogin no): real SSH transport, inspect without
// privileges, install and RPC through `sudo -S` with the sudo password.
//
// Driven by `tool/vm_regression.py --only rebrand_v94_sudo`, which boots the
// v94 snapshot and passes the VM directory, the user and the report file.
// Skipped without TUNHUB_VM_DIRECTORY. Never point it at a real server.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_ssh_transport/tunhub_ssh_transport.dart';

void main() {
  final env = Platform.environment;
  final vmDirectory = env['TUNHUB_VM_DIRECTORY'];
  test(
    'runner v94 -> current through sudo as a password-only hardened user',
    () async {
      final vm = Directory(vmDirectory!);
      final port = int.parse(File('${vm.path}/port').readAsStringSync().trim());
      final pinned = File('${vm.path}/fingerprint').readAsStringSync().trim();
      final user = env['TUNHUB_VM_USER']!;
      final password = env['TUNHUB_VM_PASSWORD']!;
      final report = <String, Object?>{};
      final profile = SshProfile(
        id: 'a2' * 16,
        host: '127.0.0.1',
        port: port,
        username: user,
        authMethod: SshAuthMethod.password,
        secrets: {ServerSecret.sshPassword: password},
      );
      Future<SshConnection> connect(CancellationToken token) =>
          const DartSshConnector().connect(
            profile,
            verifyHostKey: (hostKey) async =>
                hostKey.fingerprint == pinned ||
                'SHA256:${hostKey.fingerprint}' == pinned,
            cancellation: token,
          );

      final token = CancellationToken();
      var connection = await connect(token);
      try {
        final privileges = await connection.checkPrivileges(
          token,
          sudoPassword: password,
        );
        report['privilegesBefore'] = privileges.status.name;
        expect(privileges.status, PrivilegeStatus.sudoWithPassword);
        final runner = connection.runner!;
        // As RunnerController._refresh(prepare: true): inspect without
        // privileges, then install with the sudo password.
        final plan = await runner.inspect(token);
        report['planBefore'] = {
          'state': plan.state,
          'upgradable': plan.upgradable,
          'active': plan.active,
        };
        expect(plan.state, 'installed');
        expect(plan.upgradable, isTrue);
        final started = DateTime.now();
        final installed = await runner.install(
          plan,
          token,
          sudoPassword: password,
        );
        report['installSeconds'] = DateTime.now().difference(started).inSeconds;
        expect(installed.release, runner.bundledRelease);
        expect(installed.active, isTrue);
        // The same session keeps serving RPC through sudo after the move.
        final list = await runner.request(
          RunnerRequest.list(),
          token,
          sudoPassword: password,
        );
        report['listAfter'] = list.code;
        expect(list.code, 'ok');
        expect(list.alive, isTrue);
        final discovered = await runner.request(
          RunnerRequest.panelDiscover(),
          token,
          sudoPassword: password,
        );
        final panelId = discovered.panelAccess?.id;
        report['panelDiscovered'] = panelId != null;
        expect(panelId, isNotNull);
        // A managed panel is logged into through this SSH session's forward.
        final verified = await runner.request(
          RunnerRequest.panelVerify(panelId!),
          token,
          sudoPassword: password,
        );
        report['panelVerified'] = verified.panelVerified;
        report['panelIssue'] = verified.panelIssue;
        expect(verified.panelVerified, isTrue);
      } finally {
        connection.close();
      }

      // A new connection, as the app's next visit: same user, same sudo.
      connection = await connect(token);
      try {
        final privileges = await connection.checkPrivileges(
          token,
          sudoPassword: password,
        );
        report['privilegesAfter'] = privileges.status.name;
        expect(privileges.status, PrivilegeStatus.sudoWithPassword);
        final runner = connection.runner!;
        final state = await runner.inspect(token);
        report['planAfter'] = {
          'state': state.state,
          'upgradable': state.upgradable,
          'active': state.active,
          'current': state.release == runner.bundledRelease,
        };
        expect(state.state, 'installed');
        expect(state.upgradable, isFalse);
        expect(state.release, runner.bundledRelease);
        final list = await runner.request(
          RunnerRequest.list(),
          token,
          sudoPassword: password,
        );
        report['listReconnected'] = list.code;
        expect(list.code, 'ok');
      } finally {
        connection.close();
        final file = env['TUNHUB_VM_REPORT'];
        if (file != null) File(file).writeAsStringSync(jsonEncode(report));
      }
    },
    skip: vmDirectory == null ? 'TUNHUB_VM_DIRECTORY is not set' : false,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
