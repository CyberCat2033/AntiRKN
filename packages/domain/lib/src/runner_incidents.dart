import 'dart:convert';

import 'runner_contract.g.dart';

final _spec = runnerSchema['incidents'] as Map<String, dynamic>;
final _version = RegExp(r'^v[1-9][0-9]{0,4}$');
final _appVersion = RegExp(
  r'^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]{1,35})?$',
);

final class RunnerIncident {
  RunnerIncident._(Map<String, dynamic> json)
    : at = _readTime(json['at']),
      result = _allowed('results', json['result']),
      version = _readVersion(json['version']),
      exitStatus = json['exitStatus'] as int?,
      signal = _optional('signals', json['signal']) {
    if (exitStatus case final status?) {
      if (status < 0 || status > 255 || signal != null) {
        throw const FormatException('incident_exit_status');
      }
    }
  }

  final DateTime at;
  final String result;
  final String? version;
  final int? exitStatus;
  final String? signal;

  Map<String, Object?> get _export => {
    'at': at.toIso8601String(),
    'result': result,
    if (version != null) 'runnerVersion': version,
    if (exitStatus != null) 'exitStatus': exitStatus,
    if (signal != null) 'signal': signal,
  };
}

/// One observed systemd state and the server's retained history.
final class RunnerIncidentReport {
  RunnerIncidentReport.fromJson(Map<String, dynamic> json)
    : state = _allowed('states', json['state']),
      history = _allowed('history', json['history']),
      version = _readVersion(json['version']),
      result = _optional('results', json['result']),
      events = _readEvents(json['events']);

  const RunnerIncidentReport.unobserved()
    : state = 'unknown',
      history = 'unavailable',
      version = null,
      result = null,
      events = const [];

  final String state;
  final String history;
  final String? version;
  final String? result;

  /// Newest recorded first, even if the server clock changed.
  final List<RunnerIncident> events;

  static String? validatedAppVersion(String? value) =>
      value != null && _appVersion.hasMatch(value) ? value : null;

  /// Only explicitly typed fields cross the export boundary.
  String export({
    required DateTime observedAt,
    required bool stale,
    required bool sshConnected,
    String? appVersion,
  }) {
    final payload = <String, Object?>{
      'formatVersion': 1,
      'appVersion': ?validatedAppVersion(appVersion),
      'observedAt': observedAt.toUtc().toIso8601String(),
      'stale': stale,
      'sshConnected': sshConnected,
      'runnerState': state,
      'history': history,
      if (version != null) 'runnerVersion': version,
      if (result != null) 'systemdResult': result,
      'incidents': events.map((event) => event._export).toList(),
    };
    return '${const JsonEncoder.withIndent('  ').convert(payload)}\n';
  }
}

String _allowed(String field, Object? raw) {
  if (raw is! String || !(_spec[field] as List).contains(raw)) {
    throw const FormatException('incident_field');
  }
  return raw;
}

String? _optional(String field, Object? raw) =>
    raw == null ? null : _allowed(field, raw);

String? _readVersion(Object? raw) {
  if (raw == null || raw is String && _version.hasMatch(raw)) {
    return raw as String?;
  }
  throw const FormatException('incident_version');
}

DateTime _readTime(Object? raw) {
  if (raw is! int || raw < 1 || raw > 253402300799) {
    throw const FormatException('incident_timestamp');
  }
  return DateTime.fromMillisecondsSinceEpoch(raw * 1000, isUtc: true);
}

List<RunnerIncident> _readEvents(Object? raw) {
  if (raw is! List || raw.length > (_spec['limit'] as int)) {
    throw const FormatException('incident_count');
  }
  return List.unmodifiable(
    raw.reversed.map(
      (value) => RunnerIncident._(value as Map<String, dynamic>),
    ),
  );
}
