import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';

import 'runner_support.dart';

Map<String, dynamic> guardFixture([String state = 'active']) => {
  'state': state,
  'code': null,
  'ports': [22],
  'maxRetry': 5,
  'findTime': 600,
  'banTime': 1800,
  'banned': state == 'active' ? 2 : null,
  'bans': state == 'active'
      ? [
          {'address': '203.0.113.7', 'left': 1620},
          {'address': '2001:db8::42', 'left': 30},
        ]
      : null,
  'attempts': 0,
  'maxAttempts': 4,
  'nextAttempt': null,
  'retryRequested': false,
  'enabled': state != 'disabled',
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
  String unbanCode = 'ok';
  String switchCode = 'ok';
  final switches = <bool>[];
  Object? guardThrows;
  int reads = 0, retries = 0;
  final unbans = <String>[];
  Completer<void>? readGate, unbanGate;

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'];
    if (action != 'ssh_guard_state' &&
        action != 'ssh_guard_retry' &&
        action != 'ssh_guard_unban' &&
        action != 'ssh_guard_enable' &&
        action != 'ssh_guard_disable') {
      return super.request(request, cancellation, sudoPassword: sudoPassword);
    }
    requests.add(request);
    if (action == 'ssh_guard_enable' || action == 'ssh_guard_disable') {
      final enabled = action == 'ssh_guard_enable';
      switches.add(enabled);
      if (guardThrows case final error?) throw error;
      // As the runner: the phase changes at the daemon's next look.
      if (switchCode == 'ok') guard = {...guard, 'enabled': enabled};
      return RunnerResponse.fromJson({
        'version': 1,
        'code': switchCode,
        'alive': true,
        'jobs': <Object?>[],
        if (switchCode == 'ok') 'sshGuard': guard,
      });
    }
    final retry = action == 'ssh_guard_retry';
    if (action == 'ssh_guard_unban') {
      final address = request.json['address'] as String;
      unbans.add(address);
      await unbanGate?.future;
      if (guardThrows case final error?) throw error;
      if (unbanCode == 'ok') {
        final bans = [
          for (final ban in (guard['bans'] as List? ?? const []))
            if ((ban as Map)['address'] != address) ban,
        ];
        guard = {...guard, 'bans': bans, 'banned': bans.length};
      }
      return RunnerResponse.fromJson({
        'version': 1,
        'code': unbanCode,
        'alive': true,
        'jobs': <Object?>[],
        if (unbanCode == 'ok') 'sshGuard': guard,
      });
    }
    if (retry) {
      retries++;
    } else {
      reads++;
      await readGate?.future;
    }
    if (guardThrows case final error?) throw error;
    final code = retry && retryCode != 'ok' ? retryCode : guardCode;
    if (retry && code == 'ok') {
      // As the runner: the phase stays until its daemon looks again.
      guard = {...guard, 'retryRequested': true};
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
