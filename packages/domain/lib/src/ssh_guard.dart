import 'runner_contract.g.dart';

/// Where the server's guard against SSH password guessing (fail2ban) is.
enum SshGuardPhase {
  /// Not Ubuntu with systemd and apt: nothing is installed.
  unsupported,

  /// fail2ban was there before the runner: left as it is, only shown.
  foreign,

  /// Waits for an empty job queue, free dpkg locks or the next attempt.
  pending,
  installing,
  configuring,

  /// Checked live: the service runs and the jail guards the SSH ports.
  active,

  /// Ours, but the service or the jail does not answer.
  degraded,

  /// The attempts are used up; waits for an explicit retry.
  failed,

  /// The person removed the package or the jail file; not reinstalled on
  /// its own.
  removed,
}

/// The `ssh_guard_state` / `ssh_guard_retry` answer, read strictly: any
/// field out of its range rejects the whole answer.
final class SshGuardState {
  SshGuardState.fromJson(Map<String, dynamic> json)
    : phase = _phase(json['state']),
      code = _code(json['code']),
      ports = _ports(json['ports']),
      maxRetry = _int(json['maxRetry'], min: 1, max: 1000),
      findTime = Duration(seconds: _int(json['findTime'], min: 1, max: _day)),
      banTime = Duration(seconds: _int(json['banTime'], min: 1, max: _day)),
      banned = json['banned'] == null
          ? null
          : _int(json['banned'], min: 0, max: 1 << 31),
      attempts = _int(json['attempts'], min: 0, max: 1000),
      maxAttempts = _int(json['maxAttempts'], min: 1, max: 1000),
      nextAttempt = json['nextAttempt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              _int(json['nextAttempt'], min: 1, max: 253402300799) * 1000,
              isUtc: true,
            ),
      retryRequested = switch (json['retryRequested']) {
        final bool value => value,
        _ => throw const FormatException('ssh_guard_retry_requested'),
      };

  static const _day = 86400;

  final SshGuardPhase phase;

  /// Why the last attempt failed or the guard is degraded: a runner code
  /// (`apt_*`, `ssh_guard_*`), null when there is none.
  final String? code;

  /// The SSH ports the jail guards; empty before the first configuration.
  final List<int> ports;

  /// [maxRetry] failed logins within [findTime] ban the address for
  /// [banTime] on the SSH ports.
  final int maxRetry;
  final Duration findTime, banTime;

  /// Addresses banned now; only for an [SshGuardPhase.active] or
  /// [SshGuardPhase.degraded] guard whose jail answered.
  final int? banned;
  final int attempts, maxAttempts;

  /// When a [SshGuardPhase.pending] install tries again.
  final DateTime? nextAttempt;

  /// A retry was accepted and waits for the daemon's next look.
  final bool retryRequested;

  /// The runner works on the guard on its own: worth watching closely.
  bool get settling =>
      retryRequested ||
      phase == SshGuardPhase.pending ||
      phase == SshGuardPhase.installing ||
      phase == SshGuardPhase.configuring;

  /// A retry or install the person may ask for (Retry / Install); also a
  /// failed attempt waiting for the next one, to try now instead.
  bool get retryable =>
      !retryRequested &&
      (phase == SshGuardPhase.failed ||
          phase == SshGuardPhase.degraded ||
          phase == SshGuardPhase.removed ||
          waitsAfterFailure);

  /// A failed attempt waits for [nextAttempt].
  bool get waitsAfterFailure =>
      phase == SshGuardPhase.pending && attempts > 0 && nextAttempt != null;
}

SshGuardPhase _phase(Object? raw) =>
    SshGuardPhase.values.where((p) => p.name == raw).firstOrNull ??
    (throw const FormatException('ssh_guard_state'));

String? _code(Object? raw) {
  if (raw == null) return null;
  if (raw is String &&
      raw != 'ok' &&
      (runnerSchema['codes'] as List).contains(raw)) {
    return raw;
  }
  throw const FormatException('ssh_guard_code');
}

List<int> _ports(Object? raw) {
  if (raw is! List || raw.length > 64) {
    throw const FormatException('ssh_guard_ports');
  }
  final ports = [for (final port in raw) _int(port, min: 1, max: 65535)];
  if (ports.toSet().length != ports.length) {
    throw const FormatException('ssh_guard_ports');
  }
  return List.unmodifiable(ports);
}

int _int(Object? raw, {required int min, required int max}) {
  if (raw is! int || raw < min || raw > max) {
    throw const FormatException('ssh_guard_field');
  }
  return raw;
}
