import 'dart:convert';
import 'dart:io';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:path_provider/path_provider.dart';

/// A bounded per-device journal independent of the workspace and backups.
final class LocalAppFailureStore {
  LocalAppFailureStore(Directory directory)
    : _journal = File('${directory.path}/app-failures-v1.json'),
      _guard = File('${directory.path}/app-failures-v1.lock');

  static Future<LocalAppFailureStore> open() async {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    return LocalAppFailureStore(directory);
  }

  static const _maxFileBytes = 8192;
  final File _journal;
  final File _guard;

  AppFailureHistory read() {
    if (!_regularFileOrMissing(_journal)) return const AppFailureHistory();
    final reader = _journal.openSync();
    try {
      if (reader.lengthSync() > _maxFileBytes) return const AppFailureHistory();
      final bytes = reader.readSync(_maxFileBytes + 1);
      if (bytes.length > _maxFileBytes) return const AppFailureHistory();
      try {
        return AppFailureHistory.fromJson(
          jsonDecode(utf8.decode(bytes)) as Map<String, Object?>,
        );
      } on FormatException {
        return const AppFailureHistory();
      } on TypeError {
        return const AppFailureHistory();
      } on ArgumentError {
        return const AppFailureHistory();
      }
    } finally {
      reader.closeSync();
    }
  }

  AppFailureHistory append(List<AppFailure> failures) => _update((current) {
    final entries = [...current.entries];
    for (final failure in failures) {
      appendAppFailure(entries, failure);
    }
    return AppFailureHistory(
      revision: current.revision + 1,
      reviewed: current.reviewed,
      entries: entries,
    );
  });

  AppFailureHistory review(int revision) => _update((current) {
    final reviewed = revision.clamp(current.reviewed, current.revision);
    if (reviewed == current.reviewed) return current;
    return AppFailureHistory(
      revision: current.revision,
      reviewed: reviewed,
      entries: current.entries,
    );
  });

  AppFailureHistory _update(
    AppFailureHistory Function(AppFailureHistory) change,
  ) {
    _regularFileOrMissing(_guard);
    final guard = _guard.openSync(mode: FileMode.append);
    try {
      guard.lockSync(FileLock.exclusive);
      final current = read();
      final next = change(current);
      if (!identical(next, current)) {
        final temporary = File('${_journal.path}.tmp');
        _regularFileOrMissing(temporary);
        temporary.writeAsStringSync(jsonEncode(next.toJson()), flush: true);
        temporary.renameSync(_journal.path);
      }
      return next;
    } finally {
      guard.closeSync();
    }
  }
}

// Do not read from or write through a substituted journal or scratch file.
bool _regularFileOrMissing(File file) =>
    switch (FileSystemEntity.typeSync(file.path, followLinks: false)) {
      FileSystemEntityType.file => true,
      FileSystemEntityType.notFound => false,
      _ => throw const FileSystemException('app_failure_file_type'),
    };
