import 'dart:async';
import 'package:antirkn_domain/antirkn_domain.dart';

/// Repeats one idempotent request until it gives an answer that is not
/// transient, [until] passes or [stopped] says so. Each attempt gets its own
/// [CancellationToken] cancelled after [attemptLimit]. A thrown error or a
/// null result (the reply was lost, the connection dropped) counts as no
/// answer, and the request is asked again. Between attempts the call waits
/// [pause], then runs [beforeRetry] (reconnecting); its errors are ignored.
///
/// Returns the first answer for which [transient] is false, or null when no
/// such answer came before the budget ended. A cancelled or exhausted
/// attempt never proves the effect did not happen: the caller reads null as
/// "not confirmed".
Future<T?> retryIdempotent<T extends Object>({
  required Future<T?> Function(CancellationToken cleanup) attempt,
  required bool Function(T answer) transient,
  required Duration attemptLimit,
  required Duration pause,
  required DateTime until,
  bool Function()? stopped,
  Future<void> Function()? beforeRetry,
}) async {
  while (true) {
    final cleanup = CancellationToken();
    final limit = Timer(attemptLimit, cleanup.cancel);
    try {
      final answer = await attempt(cleanup);
      if (answer != null && !transient(answer)) return answer;
    } catch (_) {
      // The connection dropped (the device's VPN or network changed).
    } finally {
      limit.cancel();
    }
    if (stopped?.call() == true || !DateTime.now().isBefore(until)) {
      return null;
    }
    await Future<void>.delayed(pause);
    if (beforeRetry != null) {
      try {
        await beforeRetry();
      } catch (_) {}
    }
  }
}
