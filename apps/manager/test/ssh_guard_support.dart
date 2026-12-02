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
