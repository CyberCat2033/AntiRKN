import 'dart:async';
import 'dart:convert';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

import '../runner/runner_controller.dart';

/// Keeps the client exit of a server on the current link of the catalog
/// inbound it was issued from.
///
/// The exit stores the link as it was at setup. An edit of that inbound
/// (port, SNI, REALITY keys, transport) changes the link while the service
/// client keeps its UUID, so the exit would keep the old settings. After
/// such an edit the exit servers that came from it are updated; one that
/// cannot be reached without asking the user is marked [stale] and its exit
/// card offers the update.
class EgressFollower extends ChangeNotifier {
  EgressFollower({
    required this.servers,
    required this.connect,
    required this.cachedEgress,
    required this.destination,
    this.store,
    this.pollDelay = const Duration(seconds: 1),
    this.pollAttempts = 30,
  });

  /// Catalog server ids.
  final Iterable<String> Function() servers;

  /// The ready runner of a catalog server, connected with what is saved;
  /// null when that needs the user or fails.
  final Future<RunnerController?> Function(String serverId) connect;

  /// The exit state last read on this device, without connecting.
  final Future<Map<String, dynamic>?> Function(String serverId) cachedEgress;

  /// Address and port of an inbound row of [serverId] for links.
  final ({String host, int port}) Function(String serverId, Map row)
  destination;

  final SettingsStore? store;
  final Duration pollDelay;
  final int pollAttempts;

  static const _key = 'egressFollowStale';

  /// Exit server id → code of why its exit could not be updated.
  final Map<String, String> stale = {};

  /// Exit server id → the server with the inbound it goes through, for the
  /// exits in [stale] whose origin was read.
  final Map<String, String> sources = {};

  /// Exits through an inbound of [serverId] that are still behind it;
  /// servers gone from the catalog are left out.
  Iterable<String> behindOn(String serverId) {
    final known = servers().toSet();
    return stale.keys.where(
      (exitId) => sources[exitId] == serverId && known.contains(exitId),
    );
  }

  final Set<String> _running = {};

  /// Exits whose inbound changed again while their pass was running.
  final Set<String> _again = {};
  bool running(String exitId) => _running.contains(exitId);
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final saved = jsonDecode(await store?.readSetting(_key) ?? '{}');
      if (saved is Map) {
        for (final MapEntry(:key, :value) in saved.entries) {
          if (key is! String || value is! Map || value['code'] is! String) {
            continue;
          }
          if (stale.containsKey(key)) continue;
          stale[key] = value['code'] as String;
          if (value['server'] case final String server) sources[key] = server;
        }
      }
    } on FormatException {
      // An unreadable marker list is only a lost hint.
    }
    _notify();
  }

  /// [serverId]'s inbounds changed: update every exit issued from them.
  Future<void> inboundsChanged(String serverId) async {
    await load();
    for (final exitId in servers().toList()) {
      if (exitId == serverId) continue;
      final egress =
          await cachedEgress(exitId).catchError((_) => null) ?? const {};
      final origin = egress['origin'];
      if (egress['enabled'] == true &&
          origin is Map &&
          origin['server'] == serverId) {
        await follow(exitId);
      }
    }
  }

  /// Updates the exit of [exitId] to the current link of its inbound. Only
  /// an update the user asked for passes [login], which may ask for a panel
  /// login. True when the exit is current.
  Future<bool> follow(
    String exitId, {
    Future<bool> Function(RunnerController runner)? login,
  }) async {
    await load();
    if (!_running.add(exitId)) {
      // The pass under way may have read the inbound before this edit.
      _again.add(exitId);
      return false;
    }
    _notify();
    String? issue;
    try {
      do {
        _again.remove(exitId);
        try {
          issue = await _follow(exitId, login);
        } catch (_) {
          issue = 'egress_failed';
        }
      } while (_again.contains(exitId) && !_disposed);
    } finally {
      _running.remove(exitId);
      _again.remove(exitId);
    }
    if (issue == null) {
      stale.remove(exitId);
      sources.remove(exitId);
    } else {
      stale[exitId] = issue;
    }
    await _save();
    _notify();
    return issue == null;
  }

  Future<String?> _follow(
    String exitId,
    Future<bool> Function(RunnerController)? login,
  ) async {
    // The exit server is reached only when its link is behind: most edits
    // of the inbound server change clients alone. An update the user asked
    // for reads it first, as another device may have changed it.
    Map<String, dynamic>? info = login == null
        ? await cachedEgress(exitId).catchError((_) => null)
        : null;
    RunnerController? exit;
    if (info == null) {
      exit = await _ready(exitId, login);
      if (exit == null) return 'egress_follow_unreachable';
      await exit.refreshEgress();
      info = exit.egress;
      if (info == null) return 'egress_follow_unreachable';
    }
    final origin = info['origin'];
    // A turned off exit or a pasted link has nothing to follow.
    if (info['enabled'] != true || origin is! Map) return null;
    if (origin['server'] case final String server) sources[exitId] = server;
    final current = await _currentLink(exitId, origin, login);
    final uri = current.uri;
    if (uri == null) return current.issue;
    bool behind(Map? state) =>
        withoutName(uri) != withoutName(state?['uri'] as String? ?? '');
    if (!behind(info)) return null;
    if (exit == null) {
      exit = await _ready(exitId, login);
      if (exit == null) return 'egress_follow_unreachable';
      await exit.refreshEgress();
      info = exit.egress;
      // Changed since this device last read it: not an exit to follow now.
      final now = info?['origin'];
      if (info?['enabled'] != true || now is! Map || !mapEquals(now, origin)) {
        return null;
      }
      if (!behind(info)) return null;
    }
    if (!await _idle(exit)) return 'busy';
    // Accepted is not applied: the probe on the exit may still refuse the
    // new settings and roll back. Only the exit read back counts.
    final applied = await exit.applyEgress(
      enabled: true,
      uri: namedShareLink(uri, info!['name'] as String? ?? ''),
      origin: Map<String, Object?>.from(origin),
      wait: true,
    );
    if (applied && !behind(exit.egress)) return null;
    final code = exit.responseCode;
    return code == null || code == 'ok' ? 'egress_failed' : code;
  }

  /// The link of the service client issued to [exitId] on the [origin]
  /// inbound as it is now, issued again if the client is gone.
  Future<({String? uri, String? issue})> _currentLink(
    String exitId,
    Map origin,
    Future<bool> Function(RunnerController)? login,
  ) async {
    const unreachable = (uri: null, issue: 'egress_follow_unreachable');
    const missing = (uri: null, issue: 'egress_follow_missing');
    final sourceId = origin['server'];
    final inboundId = origin['inboundId'];
    if (sourceId is! String || inboundId is! int) return missing;
    if (!servers().contains(sourceId)) return missing;
    final source = await _ready(sourceId, login);
    if (source == null) return unreachable;
    // The inbound as it is now: its port may be what changed. A read that
    // was skipped or failed says nothing about the inbound.
    final before = source.panelDiscovery;
    await source.discoverPanel();
    if (identical(source.panelDiscovery, before) ||
        source.panelDiscovery?['failed'] == true) {
      return unreachable;
    }
    if (!await _idle(source)) return (uri: null, issue: 'busy');
    if (source.panelAccess?.id != origin['panelId']) return missing;
    final row = source.panels
        .where((p) => p['port'] == source.panelAccess!.port)
        .expand((p) => p['inbounds'] as List? ?? const [])
        .whereType<Map>()
        .where((r) => r['id'] == inboundId)
        .firstOrNull;
    if (row == null) return missing;
    final to = destination(sourceId, row);
    var uri = await source.egressAccessLink(
      source: exitId,
      inboundId: inboundId,
      endpoint: to.host,
      externalPort: to.port,
    );
    if (uri == null && source.responseCode == 'missing') {
      // The service client is gone from the inbound. Issuing it again
      // restarts Xray there, dropping its clients: only when the user asks.
      if (login == null) return missing;
      if (!await _idle(source)) return (uri: null, issue: 'busy');
      uri = await source.createEgressAccess(
        source: exitId,
        inboundId: inboundId,
        endpoint: to.host,
        externalPort: to.port,
      );
    }
    final code = source.responseCode;
    return (
      uri: uri,
      issue: uri != null
          ? null
          : code == null || code == 'ok'
          ? 'egress_failed'
          : code,
    );
  }

  Future<RunnerController?> _ready(
    String id,
    Future<bool> Function(RunnerController)? login,
  ) async {
    final runner = await connect(id);
    if (runner == null || !await _idle(runner)) return null;
    if ((runner.panelLoginRequired || runner.panelAccess == null) &&
        (login == null || !await login(runner) || !await _idle(runner))) {
      return null;
    }
    return runner;
  }

  /// The exit of [exitId] was set by hand: an earlier marker is void.
  Future<void> clear(String exitId) async {
    await load();
    sources.remove(exitId);
    if (stale.remove(exitId) == null) return;
    await _save();
    _notify();
  }

  /// Waits for jobs that just finished on [runner] to settle: an edit that
  /// triggered the update may still be ending there.
  Future<bool> _idle(RunnerController runner) async {
    bool free() => runner.canRequestAction && !runner.backgroundBusy;
    for (var i = 0; i < pollAttempts; i++) {
      if (free()) return true;
      await Future<void>.delayed(pollDelay);
    }
    return free();
  }

  /// [uri] without its name, normalised as [namedShareLink] stores it
  /// (Dart lowercases the host).
  static String withoutName(String uri) {
    try {
      return Uri.parse(uri).removeFragment().toString();
    } on FormatException {
      return uri.split('#').first;
    }
  }

  bool _disposed = false;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _save() async {
    try {
      await store?.writeSetting(
        _key,
        jsonEncode({
          for (final MapEntry(:key, :value) in stale.entries)
            key: {'code': value, 'server': ?sources[key]},
        }),
      );
    } catch (_) {
      // The marker stays in memory for this run.
    }
  }
}
