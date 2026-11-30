import 'runner_incidents.dart';

enum AppFailureSource { flutter, dart }

enum AppFailureCode {
  flutter,
  assertion,
  range,
  argument,
  state,
  type,
  format,
  timeout,
  platform,
  missingPlugin,
  unsupported,
  unclassified,
}

enum AppFailureArea {
  shell,
  interface,
  ssh,
  runner,
  vpn,
  sync,
  updates,
  network,
  backup,
  publication,
  storage,
  mihomo,
}

const appFailureJournalLimit = 16;
const _maxOccurrences = 9999;

final class AppFailure {
  AppFailure({
    required this.source,
    required this.code,
    required this.lastSeen,
    this.area,
    this.line,
    String? appVersion,
    this.occurrences = 1,
  }) : appVersion = RunnerIncidentReport.validatedAppVersion(appVersion);

  factory AppFailure.fromJson(Map<String, Object?> json) {
    final milliseconds = json['lastSeen'] as int;
    final line = json['line'] as int?;
    final occurrences = json['occurrences'] as int;
    final area = json['area'] as String?;
    if (milliseconds < 0 ||
        milliseconds > 253402300799999 ||
        occurrences < 1 ||
        occurrences > _maxOccurrences ||
        (line != null && (area == null || line < 1 || line > 999999))) {
      throw const FormatException('app_failure');
    }
    return AppFailure(
      source: AppFailureSource.values.byName(json['source'] as String),
      code: AppFailureCode.values.byName(json['code'] as String),
      lastSeen: DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true),
      area: area == null ? null : AppFailureArea.values.byName(area),
      line: line,
      appVersion: json['appVersion'] as String?,
      occurrences: occurrences,
    );
  }

  final AppFailureSource source;
  final AppFailureCode code;
  final DateTime lastSeen;
  final AppFailureArea? area;
  final int? line;
  final String? appVersion;
  final int occurrences;

  // Public diagnostics omit timestamps. The local journal adds its own time.
  Map<String, Object?> get summary => {
    'source': source.name,
    'code': code.name,
    'area': ?area?.name,
    'line': ?line,
    'appVersion': ?appVersion,
    'occurrences': occurrences,
  };

  Map<String, Object?> toJson() => {
    ...summary,
    'lastSeen': lastSeen.millisecondsSinceEpoch,
  };

  AppFailure? merge(AppFailure newer) {
    final interval = newer.lastSeen.difference(lastSeen);
    if (source != newer.source ||
        code != newer.code ||
        area != newer.area ||
        line != newer.line ||
        appVersion != newer.appVersion ||
        interval.isNegative ||
        interval > const Duration(minutes: 5)) {
      return null;
    }
    return AppFailure(
      source: source,
      code: code,
      area: area,
      line: line,
      appVersion: appVersion,
      lastSeen: newer.lastSeen,
      occurrences: (occurrences + newer.occurrences).clamp(1, _maxOccurrences),
    );
  }
}

void appendAppFailure(List<AppFailure> entries, AppFailure failure) {
  final merged = entries.lastOrNull?.merge(failure);
  if (merged != null) {
    entries[entries.length - 1] = merged;
  } else {
    entries.add(failure);
    if (entries.length > appFailureJournalLimit) entries.removeAt(0);
  }
}

final class AppFailureHistory {
  const AppFailureHistory({
    this.revision = 0,
    this.reviewed = 0,
    this.entries = const [],
  });

  factory AppFailureHistory.fromJson(Map<String, Object?> json) {
    final revision = json['revision'] as int;
    final reviewed = json['reviewed'] as int;
    final entries = json['entries'] as List<Object?>;
    if (json['version'] != 1 ||
        reviewed < 0 ||
        revision < reviewed ||
        entries.length > appFailureJournalLimit) {
      throw const FormatException('app_failure_history');
    }
    return AppFailureHistory(
      revision: revision,
      reviewed: reviewed,
      entries: List.unmodifiable(
        entries.map(
          (entry) => AppFailure.fromJson(entry as Map<String, Object?>),
        ),
      ),
    );
  }

  final int revision;
  final int reviewed;

  /// Oldest to newest by capture order, including across clock changes.
  final List<AppFailure> entries;

  bool get hasUnreviewed => entries.isNotEmpty && revision > reviewed;

  Map<String, Object?> toJson() => {
    'version': 1,
    'revision': revision,
    'reviewed': reviewed,
    'entries': entries.map((entry) => entry.toJson()).toList(),
  };
}
