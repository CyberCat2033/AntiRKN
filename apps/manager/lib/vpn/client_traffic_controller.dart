import 'dart:async';
import 'dart:convert';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

/// Reads one server's counted traffic; [connect] may open its connection.
typedef ServerTrafficReader =
    Future<ServerTrafficReading> Function(
      String serverId,
      CancellationToken token, {
      bool connect,
    });

/// Per-client traffic from the servers' runners, cached on this device only
/// (never synchronised: every device reads the servers itself).
class ClientTrafficController extends ChangeNotifier {
  ClientTrafficController({
    required this.servers,
    required this.read,
    this.store,
    this.timeout = const Duration(seconds: 45),
  });

  static const settingKey = 'clientTraffic';

  /// Physical servers holding client resources.
  final Set<String> Function() servers;
  final ServerTrafficReader read;
  final SettingsStore? store;
  final Duration timeout;

  Map<String, ServerTrafficReading> readings = {};

  /// Why a server's latest read failed (`traffic_not_connected`,
  /// `traffic_runner_outdated`, `traffic_failed`); cleared by a good read.
  final Map<String, String> issues = {};
  final Set<String> refreshing = {};

  /// When this device last read each server successfully.
  final Map<String, DateTime> _readLocally = {};
  bool _loaded = false, _disposed = false;

  /// Cancellation tokens and timeout timers of reads in flight: [dispose]
  /// must reach them, a local variable of the read would hide them.
  final Set<CancellationToken> _tokens = {};
  final Set<Timer> _timers = {};
  Future<void>? _loading;

  bool get busy => refreshing.isNotEmpty;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final source = await store?.readSetting(settingKey);
      if (source != null && source.isNotEmpty) {
        final json = jsonDecode(source) as Map;
        if (json['version'] == 1) {
          readings = {
            for (final e in (json['servers'] as Map).entries)
              e.key as String: ServerTrafficReading.fromRunner(
                Map<String, dynamic>.from(e.value as Map),
              ),
          };
        }
      }
    } catch (_) {
      readings = {}; // A damaged cache is only a cache: read the servers again.
    }
    _loaded = true;
    _notify();
  }

  ClientTrafficSummary summary(String userId) {
    final live = servers();
    return ClientTrafficSummary.of(userId, {
      for (final e in readings.entries)
        if (live.contains(e.key)) e.key: e.value,
    });
  }

  /// Reads every server again, in parallel. [connect]: open connections
  /// that are not open yet (a person's explicit refresh). [maxAge]: skip
  /// servers this device read more recently, so reopening a sheet does not
  /// read the same counters again.
  Future<void> refresh({bool connect = false, Duration? maxAge}) async {
    await load();
    final now = DateTime.now();
    final ids = servers().difference(refreshing).where((id) {
      final at = _readLocally[id];
      return maxAge == null || at == null || now.difference(at) >= maxAge;
    }).toSet();
    if (ids.isEmpty || _disposed) return;
    refreshing.addAll(ids);
    _notify();
    final read = await Future.wait(ids.map((id) => _readOne(id, connect)));
    if (read.contains(true)) await _save();
  }

  Future<bool> _readOne(String id, bool connect) async {
    if (_disposed) return false;
    final token = CancellationToken();
    final timer = Timer(timeout, token.cancel);
    _tokens.add(token);
    _timers.add(timer);
    try {
      final reading = await read(id, token, connect: connect);
      if (_disposed) return false; // A late answer is dropped.
      readings[id] = reading;
      _readLocally[id] = DateTime.now();
      issues.remove(id);
      return true;
    } on FormatException catch (e) {
      if (_disposed) return false;
      issues[id] = e.message.startsWith('traffic_')
          ? e.message
          : 'traffic_failed';
    } catch (_) {
      if (!_disposed) issues[id] = 'traffic_failed';
    } finally {
      timer.cancel();
      _timers.remove(timer);
      _tokens.remove(token);
      refreshing.remove(id);
      _notify();
    }
    return false;
  }

  Future<void> _save() async {
    if (!_loaded || _disposed || store == null) return;
    final live = servers();
    readings.removeWhere((id, _) => !live.contains(id));
    try {
      await store!.writeSetting(
        settingKey,
        jsonEncode({
          'version': 1,
          'servers': {
            for (final e in readings.entries) e.key: e.value.toJson(),
          },
        }),
      );
    } catch (_) {
      // The figures stay on screen; the next read saves them again.
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    for (final token in List.of(_tokens)) {
      token.cancel();
    }
    _tokens.clear();
    super.dispose();
  }
}
