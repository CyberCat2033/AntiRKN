import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

/// The server's guard against SSH password guessing, kept by the runner's
/// daemon in the background. Reading and retrying it are synchronous RPCs,
/// never jobs: they do not block the person's actions or the job queue.
class SshGuardController extends ChangeNotifier {
  SshGuardController({
    required this.transport,
    required this.identity,
    required this.password,
    required this.ready,
    this.accessFailure,
  });

  final RunnerTransport? Function() transport;

  /// The server the state belongs to (host and host key); a state read for
  /// another one is never shown.
  final String? Function() identity;
  final String? Function() password;

  /// The bundled runner is installed: older runners and a missing one do
  /// not know the guard's actions.
  final bool Function() ready;
  final void Function(SshIssue)? accessFailure;

  /// How often a settling guard is read again while a page watches it.
  @visibleForTesting
  Duration pollInterval = const Duration(seconds: 5);

  /// How often a failed attempt waiting for a later one is read: nothing
  /// changes on the server before then.
  @visibleForTesting
  Duration slowPollInterval = const Duration(minutes: 1);

  /// Time source of the poll interval; replaced only in tests.
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  SshGuardState? _state;
  String? _stateIdentity;

  /// The last read state of this server; null when unknown or when the
  /// runner does not offer the guard (an older runner): the row is hidden.
  SshGuardState? get state =>
      _stateIdentity != null && _stateIdentity == identity() ? _state : null;

  /// The last read failed for a passing reason (busy runner, lost
  /// connection): [state] is the last known one.
  bool readFailed = false;

  /// Why the last retry was refused (`conflict`, `ssh_guard_foreign`…, an
  /// SSH or runner failure as `ssh:<issue>` / `runner:<issue>`).
  String? retryIssue;
  bool retrying = false;
  bool get reading => _read != null;

  CancellationToken? _read;
  int _watchers = 0;
  Timer? _poll;
  Duration? _pollEvery;
  bool _disposed = false;

  /// A page shows the guard: it is read now and, while the runner works on
  /// it, every [pollInterval]. Call the returned function when the page
  /// goes away.
  VoidCallback watch() {
    _watchers++;
    unawaited(refresh());
    _schedule();
    var active = true;
    return () {
      if (!active) return;
      active = false;
      _watchers--;
      _schedule();
    };
  }

  bool get watched => _watchers > 0;

  void _schedule() {
    final every = _interval();
    if (every == _pollEvery && (_poll != null) == (every != null)) return;
    _poll?.cancel();
    _poll = every == null
        ? null
        : Timer.periodic(every, (_) => unawaited(refresh()));
    _pollEvery = every;
  }

  /// How often to read while watched: often while the runner works on the
  /// guard, rarely while a failed attempt waits for a later one.
  Duration? _interval() {
    final current = state;
    if (_disposed ||
        _watchers == 0 ||
        current == null ||
        !current.settling ||
        transport() == null) {
      return null;
    }
    final next = current.nextAttempt;
    return current.waitsAfterFailure &&
            !current.retryRequested &&
            next!.difference(clock()) > slowPollInterval
        ? slowPollInterval
        : pollInterval;
  }

  /// The poll in place, if any, and how often it reads.
  @visibleForTesting
  Duration? get polling => _poll == null ? null : _pollEvery;

  Future<void> refresh() async {
    final remote = transport();
    final current = identity();
    if (_disposed ||
        _read != null ||
        remote == null ||
        current == null ||
        !ready()) {
      return;
    }
    final token = CancellationToken();
    _read = token;
    try {
      final response = await remote.request(
        RunnerRequest.sshGuardState(),
        token,
        sudoPassword: password(),
      );
      if (token.isCancelled || _disposed) return;
      _accept(response, current);
    } on SshFailure catch (failure) {
      if (!token.isCancelled && !_disposed) {
        accessFailure?.call(failure.issue);
        readFailed = true;
      }
    } catch (_) {
      if (!token.isCancelled && !_disposed) readFailed = true;
    } finally {
      if (_read == token) _read = null;
      _schedule();
      _notify();
    }
  }

  void _accept(RunnerResponse response, String current) {
    final value = response.sshGuard;
    if (response.code == 'ok' && value != null) {
      // A refusal stays while it still explains the state: the guard still
      // waits for a retry, or turned out to be foreign or unsupported. A
      // conflict (the state moved on) and an SSH or runner failure say
      // nothing more once the server answers again.
      if (retryIssue case final issue?
          when issue == 'conflict' ||
              issue.contains(':') ||
              !value.retryable &&
                  value.phase != SshGuardPhase.foreign &&
                  value.phase != SshGuardPhase.unsupported) {
        retryIssue = null;
      }
      _state = value;
      _stateIdentity = current;
      readFailed = false;
    } else if (response.code == 'invalid' || response.code == 'ok') {
      // An older runner refuses the unknown action; an "ok" without the
      // state is one that answers in a shape it does not know.
      _state = null;
      _stateIdentity = null;
      readFailed = false;
    } else {
      readFailed = true;
    }
  }

  /// Install or repair the guard anew (Retry / Install). Not a job.
  Future<void> retry() async {
    final remote = transport();
    final current = identity();
    if (_disposed ||
        retrying ||
        remote == null ||
        current == null ||
        !ready() ||
        state?.retryable != true) {
      return;
    }
    retrying = true;
    retryIssue = null;
    _notify();
    final token = CancellationToken();
    try {
      final response = await remote.request(
        RunnerRequest.sshGuardRetry(),
        token,
        sudoPassword: password(),
      );
      if (_disposed) return;
      if (response.code == 'ok' && response.sshGuard != null) {
        _state = response.sshGuard;
        _stateIdentity = current;
        readFailed = false;
      } else {
        retryIssue = response.code == 'ok' ? 'ssh_guard_failed' : response.code;
        // The refusal may say the guard changed (foreign, unsupported).
        unawaited(refresh());
      }
    } on SshFailure catch (failure) {
      if (!_disposed) {
        accessFailure?.call(failure.issue);
        retryIssue = 'ssh:${failure.issue.name}';
      }
    } on RunnerFailure catch (failure) {
      if (!_disposed) retryIssue = 'runner:${failure.issue.name}';
    } catch (_) {
      if (!_disposed) retryIssue = 'ssh_guard_failed';
    } finally {
      retrying = false;
      _schedule();
      _notify();
    }
  }

  /// The session ended: a read in flight is dropped, the last state stays
  /// known (it still tells whether a refused connection may be a ban).
  void disconnected() {
    _read?.cancel();
    _read = null;
    _schedule();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _read?.cancel();
    _poll?.cancel();
    super.dispose();
  }
}
