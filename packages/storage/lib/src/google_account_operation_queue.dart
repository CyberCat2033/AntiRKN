import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';

/// Serializes account operations and rejects interactive calls while busy.
final class GoogleAccountOperationQueue {
  Future<void>? _pending;

  /// The completion of the last queued operation, if any.
  Future<void>? get pending => _pending;

  Future<T> run<T>(
    Future<T> Function() action, {
    bool interactive = false,
  }) async {
    final previous = _pending;
    if (interactive && previous != null) {
      throw const GoogleAccountFailure(GoogleAccountIssue.busy);
    }
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      return await action();
    } on GoogleAccountFailure {
      rethrow;
    } on SyncTransportFailure catch (error) {
      throw GoogleAccountFailure(switch (error.issue) {
        SyncTransportIssue.unauthorized => GoogleAccountIssue.reauthorize,
        SyncTransportIssue.forbidden => GoogleAccountIssue.denied,
        _ => GoogleAccountIssue.network,
      });
    } catch (_) {
      throw const GoogleAccountFailure(GoogleAccountIssue.storage);
    } finally {
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }
}
