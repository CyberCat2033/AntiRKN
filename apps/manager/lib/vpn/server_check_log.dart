import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:tunhub_domain/tunhub_domain.dart';

/// Connection checks from this device that sent traffic to a server, by the
/// network they left from. It says when a failure may be a provider's
/// temporary limit and when a server was last checked from here. Kept on
/// this device (settings store), never in sync, so a restart of the app
/// does not forget a series of checks.
///
/// A provider was seen to limit VPN from one network to a server for
/// minutes after a series of handshakes, and the limit passed by itself
/// (owner, 2026-12-03). The window of such a limit opens only on a failure
/// that looks like one ([ConnectionCheck.looksLimited]) or on a series of
/// checks ([burstChecks] within [burstWindow]); a check that worked opens
/// nothing by itself.
class ServerCheckLog {
  ServerCheckLog(this.store, {DateTime Function()? clock})
    : clock = clock ?? DateTime.now {
    ready = _load();
  }
  final SettingsStore? store;
  final DateTime Function() clock;
  late final Future<void> ready;

  /// So many checks of one server from one network within [burstWindow]
  /// open the window, whatever they ended with.
  @visibleForTesting
  static int burstChecks = 3;
  @visibleForTesting
  static Duration burstWindow = const Duration(minutes: 3);

  /// How long the window stays open after the check that opened it: such a
  /// limit was reported to last about ten minutes; 15 is a margin, as after
  /// an SNI search from here.
  @visibleForTesting
  static Duration limitWindow = const Duration(minutes: 15);

  static const _key = 'connectionChecks.serverTraffic';
  final _rows = <(String, String), _Row>{};
  Future<void> _writes = Future.value();

  /// A check sent traffic to [server] from [network] just now; [limited]:
  /// it failed the way a provider's limit does.
  void note(String server, String network, {bool limited = false}) {
    final at = clock();
    final row = _rows.remove((server, network)) ?? _Row();
    // The latest row last: the oldest goes first when there are too many.
    _rows[(server, network)] = row;
    row.checks
      ..removeWhere((c) => at.difference(c) >= burstWindow)
      ..add(at);
    if (limited || row.checks.length >= burstChecks) row.opened = at;
    _prune(at);
    _save();
  }

  /// Until when a failure of [server] from [network] may be a provider's
  /// temporary limit; null when the window is closed.
  DateTime? windowUntil(String server, String network) {
    final opened = _rows[(server, network)]?.opened;
    if (opened == null) return null;
    final until = opened.add(limitWindow);
    return clock().isBefore(until) ? until : null;
  }

  /// The soonest end of an open window, to refresh what shows it.
  DateTime? nextWindowEnd() {
    final now = clock();
    DateTime? next;
    for (final row in _rows.values) {
      final until = row.opened?.add(limitWindow);
      if (until != null &&
          now.isBefore(until) &&
          (next == null || until.isBefore(next))) {
        next = until;
      }
    }
    return next;
  }

  /// When a check last sent traffic to [server], from any network.
  DateTime? lastCheck(String server) {
    DateTime? last;
    for (final MapEntry(key: (s, _), value: row) in _rows.entries) {
      if (s != server || row.checks.isEmpty) continue;
      if (last == null || row.checks.last.isAfter(last)) {
        last = row.checks.last;
      }
    }
    return last;
  }

  void forget(Set<String> servers) {
    final before = _rows.length;
    _rows.removeWhere((key, _) => servers.contains(key.$1));
    if (_rows.length != before) _save();
  }

  /// Rows that neither count for a series nor keep a window open go; at
  /// most 64 servers and networks are kept.
  void _prune(DateTime now) {
    _rows.removeWhere((_, row) {
      final last = row.checks.isEmpty ? null : row.checks.last;
      final until = row.opened?.add(limitWindow);
      return (last == null || now.difference(last) >= burstWindow) &&
          (until == null || !now.isBefore(until));
    });
    while (_rows.length > 64) {
      _rows.remove(_rows.keys.first);
    }
  }

  Future<void> _load() async {
    try {
      final raw = await store?.readSetting(_key);
      if (raw == null) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      for (final item in (json['rows'] as List).take(64)) {
        if (item is! Map) continue;
        final server = item['server'], network = item['network'];
        if (server is! String || network is! String) continue;
        final checks = [
          for (final c in (item['checks'] as List? ?? const []).take(16))
            ?DateTime.tryParse('$c'),
        ]..sort();
        final opened = DateTime.tryParse('${item['opened']}');
        // A check noted before the saved rows were read stays too.
        final row = _rows[(server, network)];
        if (row == null) {
          _rows[(server, network)] = _Row()
            ..checks.addAll(checks)
            ..opened = opened;
        } else {
          row.checks
            ..insertAll(0, checks)
            ..sort();
          if (opened != null &&
              (row.opened == null || opened.isAfter(row.opened!))) {
            row.opened = opened;
          }
        }
      }
      _prune(clock());
    } catch (_) {
      // A damaged entry is ignored: the log starts empty, as on first use.
    }
  }

  void _save() {
    if (store == null) return;
    final value = jsonEncode({
      'version': 1,
      'rows': [
        for (final MapEntry(key: (server, network), value: row)
            in _rows.entries)
          {
            'server': server,
            'network': network,
            'checks': [for (final c in row.checks) c.toUtc().toIso8601String()],
            if (row.opened case final opened?)
              'opened': opened.toUtc().toIso8601String(),
          },
      ],
    });
    _writes = _writes
        .then((_) async => store?.writeSetting(_key, value))
        .catchError((Object _) {});
  }

  /// Saved writes have finished.
  @visibleForTesting
  Future<void> get written => _writes;
}

class _Row {
  final checks = <DateTime>[];

  /// When the window of a likely limit opened last.
  DateTime? opened;
}
