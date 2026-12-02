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

  /// The person turned it off in the app: the jail is disabled, the package
  /// stays, nothing repairs it.
  disabled,
}

/// The runner lists at most this many of the [SshGuardState.banned] addresses.
const maxListedBans = 100;

/// One address the jail bans now.
final class SshGuardBan {
  const SshGuardBan(this.address, this.left);

  /// Canonical IPv4 or IPv6 text, as the runner wrote it.
  final String address;

  /// What is left of the ban as the server reported it; null when its
  /// fail2ban does not tell.
  final Duration? left;
}

/// The `ssh_guard_state` / `ssh_guard_retry` / `ssh_guard_unban` answer, read strictly: any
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
      bans = _bans(json['bans']),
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
      },
      enabled = switch (json['enabled']) {
        final bool value => value,
        _ => throw const FormatException('ssh_guard_enabled'),
      };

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

  /// The banned addresses, at most [maxListedBans] of [banned]; null when
  /// [banned] is.
  final List<SshGuardBan>? bans;
  final int attempts, maxAttempts;

  /// When a [SshGuardPhase.pending] install tries again.
  final DateTime? nextAttempt;

  /// A retry was accepted and waits for the daemon's next look.
  final bool retryRequested;

  /// The person wants the guard on (the default) or off.
  final bool enabled;

  /// The person may turn it on or off: the app's own guard, not a foreign or
  /// unsupported one.
  bool get switchable =>
      phase != SshGuardPhase.foreign && phase != SshGuardPhase.unsupported;

  /// Turned on or off, and the daemon has not got there yet.
  bool get switching =>
      switchable && enabled == (phase == SshGuardPhase.disabled);

  /// The runner works on the guard on its own: worth watching closely.
  bool get settling =>
      switching ||
      retryRequested ||
      phase == SshGuardPhase.pending ||
      phase == SshGuardPhase.installing ||
      phase == SshGuardPhase.configuring;

  /// A retry or install the person may ask for (Retry / Install); also a
  /// failed attempt waiting for the next one, to try now instead.
  bool get retryable =>
      !retryRequested &&
      enabled &&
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

List<SshGuardBan>? _bans(Object? raw) {
  if (raw == null) return null;
  if (raw is! List || raw.length > maxListedBans) {
    throw const FormatException('ssh_guard_bans');
  }
  final bans = <SshGuardBan>[];
  for (final item in raw) {
    if (item is! Map ||
        item.length != 2 ||
        item['address'] is! String ||
        !_address.hasMatch(item['address'] as String) ||
        !item.containsKey('left')) {
      throw const FormatException('ssh_guard_bans');
    }
    final left = item['left'] == null
        ? null
        : Duration(seconds: _int(item['left'], min: 0, max: 366 * _day));
    bans.add(SshGuardBan(item['address'] as String, left));
  }
  if (bans.map((b) => b.address).toSet().length != bans.length) {
    throw const FormatException('ssh_guard_bans');
  }
  return List.unmodifiable(bans);
}

const _day = 86400;

/// The characters and length of an IPv4 or IPv6 address, as the runner's
/// `address` request field allows them.
final _address = RegExp(r'^[0-9A-Fa-f.:]{2,45}$');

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
