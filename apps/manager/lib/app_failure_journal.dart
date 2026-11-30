import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_storage/antirkn_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Installs capture before loading the workspace and preserves existing handlers.
void installAppFailureHandlers(
  AppFailureJournal journal,
  PlatformDispatcher dispatcher,
) {
  final flutterHandler = FlutterError.onError;
  final dartHandler = dispatcher.onError;
  FlutterError.onError = (details) {
    journal.record(AppFailureSource.flutter, details.exception, details.stack);
    flutterHandler?.call(details);
  };
  dispatcher.onError = (error, stack) {
    journal.record(AppFailureSource.dart, error, stack);
    return dartHandler?.call(error, stack) ?? false;
  };
}

class AppFailureScope extends InheritedNotifier<AppFailureJournal> {
  const AppFailureScope({
    required AppFailureJournal journal,
    required super.child,
    super.key,
  }) : super(notifier: journal);

  static AppFailureJournal? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppFailureScope>()?.notifier;

  static AppFailureJournal? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppFailureScope>()?.notifier;
}

final class AppFailureJournal extends ChangeNotifier {
  AppFailureJournal({
    Future<LocalAppFailureStore> Function() openStore =
        LocalAppFailureStore.open,
  }) : _openStore = openStore;

  final Future<LocalAppFailureStore> Function() _openStore;
  LocalAppFailureStore? _store;
  AppFailureHistory _cached = const AppFailureHistory();
  final _pending = <AppFailure>[];
  Timer? _writeCooldown;
  bool _wroteDartDuringCooldown = false;
  int? _startupRevision;
  bool _started = false;
  bool _disposed = false;
  String? appVersion;

  bool get hasStartupNotice => _startupRevision != null;

  Future<void> initialise() async {
    if (_started || _disposed) return;
    _started = true;
    try {
      final store = await _openStore();
      if (_disposed) return;
      _store = store;
      _cached = store.read();
      if (_cached.hasUnreviewed) _startupRevision = _cached.revision;
    } catch (_) {
      // Storage failure must not hold up normal startup.
    }
    flush();
    if (!_disposed) notifyListeners();
  }

  void record(AppFailureSource source, Object error, StackTrace? stack) {
    if (_disposed) return;
    try {
      final location = _location(stack);
      appendAppFailure(
        _pending,
        AppFailure(
          source: source,
          code: _code(error),
          area: location?.area,
          line: location?.line,
          lastSeen: DateTime.now().toUtc(),
          appVersion: appVersion,
        ),
      );
      final urgent =
          source == AppFailureSource.dart && !_wroteDartDuringCooldown;
      if (_store == null || (_writeCooldown != null && !urgent)) return;

      // Save the first report immediately, including a Dart error that
      // follows a build error. Batch further errors during the same interval.
      flush();
      _wroteDartDuringCooldown |= source == AppFailureSource.dart;
      _writeCooldown ??= Timer(const Duration(seconds: 2), () {
        _writeCooldown = null;
        _wroteDartDuringCooldown = false;
        flush();
      });
    } catch (_) {
      // Even a failing diagnostic handler must leave the app's handler intact.
    }
  }

  void flush() {
    if (_pending.isEmpty || _store == null) return;
    try {
      _cached = _store!.append(_pending);
      _pending.clear();
    } catch (_) {
      // Keep the bounded in-memory batch for the next write attempt.
    }
  }

  AppFailureHistory history() {
    flush();
    try {
      _cached = _store?.read() ?? _cached;
    } catch (_) {}
    if (_pending.isEmpty) return _cached;
    final entries = [..._cached.entries];
    for (final failure in _pending) {
      appendAppFailure(entries, failure);
    }
    return AppFailureHistory(
      revision: _cached.revision,
      reviewed: _cached.reviewed,
      entries: entries,
    );
  }

  void dismissStartupNotice() {
    if (_startupRevision case final revision?) review(revision);
  }

  void review(int revision) {
    try {
      _cached = _store?.review(revision) ?? _cached;
    } catch (_) {}
    if (_startupRevision case final int pending when pending <= revision) {
      _startupRevision = null;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _writeCooldown?.cancel();
    flush();
    super.dispose();
  }
}

AppFailureCode _code(Object error) => switch (error) {
  FlutterError() => AppFailureCode.flutter,
  AssertionError() => AppFailureCode.assertion,
  RangeError() => AppFailureCode.range,
  ArgumentError() => AppFailureCode.argument,
  StateError() => AppFailureCode.state,
  TypeError() => AppFailureCode.type,
  FormatException() => AppFailureCode.format,
  TimeoutException() => AppFailureCode.timeout,
  PlatformException() => AppFailureCode.platform,
  MissingPluginException() => AppFailureCode.missingPlugin,
  UnsupportedError() => AppFailureCode.unsupported,
  _ => AppFailureCode.unclassified,
};

final _packageFrame = RegExp(
  r'\(package:antirkn_(manager|domain|design_system|storage|ssh_transport|mihomo_runtime|sync|app_update|profile_compiler)/'
  r'([a-z0-9_/]+)\.dart:([1-9][0-9]{0,5})(?::[0-9]+)?\)',
);

({AppFailureArea area, int line})? _location(StackTrace? stack) {
  if (stack == null) return null;
  final String text;
  try {
    text = stack.toString();
  } catch (_) {
    return null;
  }
  final frame = _packageFrame.firstMatch(
    text.length > 8192 ? text.substring(0, 8192) : text,
  );
  if (frame == null) return null;
  final area = switch (frame[1]) {
    'storage' => AppFailureArea.storage,
    'ssh_transport' => AppFailureArea.ssh,
    'mihomo_runtime' || 'profile_compiler' => AppFailureArea.mihomo,
    'sync' => AppFailureArea.sync,
    'app_update' => AppFailureArea.updates,
    'manager' => switch (frame[2]!.split('/').first) {
      'main' => AppFailureArea.shell,
      'ssh' => AppFailureArea.ssh,
      'runner' => AppFailureArea.runner,
      'vpn' => AppFailureArea.vpn,
      'sync' => AppFailureArea.sync,
      'update' => AppFailureArea.updates,
      'network' => AppFailureArea.network,
      'backup' => AppFailureArea.backup,
      'publication' => AppFailureArea.publication,
      _ => AppFailureArea.interface,
    },
    _ => AppFailureArea.interface,
  };
  return (area: area, line: int.parse(frame[3]!));
}
