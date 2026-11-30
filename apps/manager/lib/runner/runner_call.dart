/// One runner request and its own outcome. The code belongs to this call,
/// not to whatever the controller ran last, so a dialog reading it after
/// `await` cannot see another call's refusal.
final class RunnerCall<T extends Object> {
  const RunnerCall.ok(T this.data) : code = 'ok';
  const RunnerCall.failed(this.code) : data = null;

  /// Present only when [code] is `ok`.
  final T? data;

  /// `ok`, the runner's own refusal code, the protocol's failure code for a
  /// malformed reply, or one of the local codes below.
  final String code;

  bool get ok => data != null;

  /// No connection to the server: nothing was sent.
  static const notConnected = 'vpn_connection';

  /// Another runner operation holds the controller: nothing was sent.
  static const busy = 'vpn_runner_busy';

  /// Stopped while waiting for the reply: the server may have acted.
  static const cancelled = 'vpn_cancelled';
}
