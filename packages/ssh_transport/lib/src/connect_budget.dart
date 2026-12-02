import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';

/// Shared pausable connection timeout budget.
///
/// Time spent awaiting interactive user confirmation via [runPaused] does not
/// consume the network/handshake budget.
final class ConnectBudget {
  ConnectBudget(this.total) : _watch = Stopwatch()..start();

  final Duration total;
  final Stopwatch _watch;
  Duration _paused = Duration.zero;
  Stopwatch? _activePause;
  int _pauseDepth = 0;
  Timer? _timer;
  void Function()? _onTimeout;

  Duration get elapsed {
    final currentPause = _activePause?.elapsed ?? Duration.zero;
    final active = _watch.elapsed - _paused - currentPause;
    return active.isNegative ? Duration.zero : active;
  }

  int get totalElapsedMs => _watch.elapsedMilliseconds;

  Duration get remaining {
    final left = total - elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  bool get isExpired => remaining == Duration.zero;

  void check() {
    if (isExpired) {
      throw TimeoutException('SSH connection budget exhausted', total);
    }
  }

  Future<T> runPaused<T>(Future<T> Function() action) async {
    if (_pauseDepth == 0) {
      _activePause = Stopwatch()..start();
      _timer?.cancel();
      _timer = null;
    }
    _pauseDepth++;
    try {
      return await action();
    } finally {
      _pauseDepth--;
      if (_pauseDepth == 0) {
        final pause = _activePause!;
        pause.stop();
        _paused += pause.elapsed;
        _activePause = null;
        _armTimer();
      }
    }
  }

  void _armTimer() {
    _timer?.cancel();
    _timer = null;
    final callback = _onTimeout;
    if (callback == null || _pauseDepth > 0) return;
    final left = remaining;
    if (left == Duration.zero) {
      scheduleMicrotask(callback);
      return;
    }
    _timer = Timer(left, callback);
  }

  Future<T> awaitWithBudget<T>(Future<T> work, CancellationToken cancellation) {
    check();
    final completer = Completer<T>();
    void failTimeout() {
      _onTimeout = null;
      _timer?.cancel();
      _timer = null;
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('SSH connection budget exhausted', total),
        );
      }
    }

    _onTimeout = failTimeout;
    _armTimer();
    unawaited(
      work.then(
        (value) {
          _onTimeout = null;
          _timer?.cancel();
          _timer = null;
          if (!completer.isCompleted) completer.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          _onTimeout = null;
          _timer?.cancel();
          _timer = null;
          if (!completer.isCompleted) completer.completeError(error, stack);
        },
      ),
    );
    return cancellation.bind(completer.future).whenComplete(() {
      _onTimeout = null;
      _timer?.cancel();
      _timer = null;
    });
  }
}

/// Own limit for decoding one private key, outside the connection budget.
///
/// A passphrase-protected key with many bcrypt rounds can take seconds on a
/// slow device; that is local work, not the network the budget measures.
const keyDecodeLimit = Duration(seconds: 30);

Duration watchdogGrace(Duration timeout) {
  final fifth = Duration(microseconds: timeout.inMicroseconds ~/ 5);
  if (fifth < const Duration(milliseconds: 200)) {
    return const Duration(milliseconds: 200);
  }
  if (fifth > const Duration(seconds: 5)) {
    return const Duration(seconds: 5);
  }
  return fifth;
}
