import 'dart:async';
import 'dart:convert';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import '../vpn/adopt_resource.dart';
import '../vpn/connection_checks.dart';
import '../vpn/external_connection_check.dart';
import '../vpn/vpn_controller.dart';
import 'runner_controller.dart';

/// The device network as the server stores it: a fixed-size digest. The raw
/// identity (all addresses and route tables) is tens of KiB on a desktop and
/// the runner accepts at most 1024 characters.
@visibleForTesting
String networkTag(String identity) =>
    sha256.convert(utf8.encode(identity)).toString();

/// One connection compared around a change of server software (Xray, 3x-ui,
/// TrustTunnel, AmneziaWG): the device's check before, after and, when the
/// server rolled back, once more.
class UpgradeComparison {
  UpgradeComparison(this.id, this.name, this.enabled);
  final Object id;
  final String name;
  final bool enabled;
  ConnectionCheck? before, after, restored;

  /// Checks made after the change and after a rollback; the last is kept.
  int afterAttempts = 0, restoredAttempts = 0;
}

/// The device side of a checked upgrade, shared by the Xray transaction and
/// component upgrades: a diagnostic lease per connection (`probe_begin`),
/// the check through it before the change, the same check from the same
/// network after it, and the leases' end. Every failure is a
/// [FormatException] with the code to show.
class DeviceUpgradeChecks {
  DeviceUpgradeChecks({
    required this.runner,
    required this.vpn,
    required this.host,
    required this.token,
    this.changed,
    this.requireBoth = false,
  });
  final RunnerController runner;
  final VpnController vpn;
  final String host;
  final CancellationToken token;
  final VoidCallback? changed;

  /// Xray: every connection must carry TCP and UDP before the change.
  /// Otherwise a connection must work, and after the change carry at least
  /// what it carried before.
  final bool requireBoth;

  final leases = <String>[];
  final rows = <UpgradeComparison>[];
  final _fields = <Map<String, Object?>>[];
  final _signatures = <ConnectionTarget, String>{};
  late final Object? _identity = runner.identity();
  bool _entered = false;
  String network = '';

  bool get available => vpn.connections.engine != null;

  /// Connection traffic for the checks; the VPN controller stays busy
  /// meanwhile. Pair with [close].
  Future<void> open() async {
    if (vpn.enterConnectionTraffic != null) {
      _entered = await vpn.enterConnectionTraffic!();
      if (!_entered) throw const FormatException('busy');
    }
    vpn.upgradeBusy = true;
  }

  /// The server and the checked connections are as when checking began.
  void same() {
    token.check();
    if (runner.identity() != _identity ||
        _signatures.entries.any(
          (e) => vpn.connections.signature(e.key) != e.value,
        )) {
      throw const FormatException('xray_check_changed');
    }
  }

  Future<void> sameNetwork() async {
    same();
    final now = await token.bind(vpn.connections.engine!.network.network());
    if (!now.measuresDevice || now.identity != network) {
      throw const FormatException('network_changed');
    }
  }

  String get tag => networkTag(network);

  List<Map<String, Object?>> results(String phase) => [
    for (var i = 0; i < leases.length; i++)
      {
        'lease': leases[i],
        'tcp':
            (phase == 'before' ? rows[i].before : rows[i].after)
                ?.traffic
                ?.tcp ==
            true,
        'udp':
            (phase == 'before' ? rows[i].before : rows[i].after)
                ?.traffic
                ?.udp ==
            true,
      },
  ];

  /// A resource the app manages (or adopted) on this server, ready to check.
  ConnectionTarget resource(ConnectionTarget key) {
    final readiness = vpn.connections.evaluateReadiness(key);
    if (readiness.state != InboundReadinessState.ready) {
      throw FormatException(readiness.diagnosticReason ?? 'xray_check_changed');
    }
    return key;
  }

  /// The connection of a 3x-ui inbound row: the app's own resource, or the
  /// row read from the server and checked like an external one.
  Future<ConnectionTarget> panelInbound(Map row, String panelId) async {
    final id = row['id'] as int;
    final managed = vpn.workspace.inbounds
        .where(
          (r) =>
              r.serverId == runner.serverId &&
              ((r.spec['adoption'] as Map?)?['sourceId'] == '$id' &&
                      (r.spec['adoption'] as Map?)?['panelId'] == panelId ||
                  row['name'] ==
                      'AntiRKN:${vpn.workspace.resourceWorkspaceId(r.serverId)}:${r.id}'),
        )
        .firstOrNull;
    if (managed != null) {
      return resource((target: runner.serverId, resource: managed.id));
    }
    final observed = await runner.readInbound(id);
    if (observed == null) throw const FormatException('diagnostic_access');
    final key = externalConnectionTarget(
      runner.serverId,
      'vless',
      id,
      runner.panelAccess!.port,
    );
    final spec = adoptionSpec('vless', observed, host)..['id'] = key.resource;
    spec['adoption'] = {
      ...Map<String, Object?>.from(spec['adoption'] as Map),
      'panelId': panelId,
      'panelPort': runner.panelAccess!.port,
    };
    final identity = vpn.remote(key.target)?.identity;
    if (identity == null) throw const FormatException('server_unavailable');
    return vpn.connections.registerExternal(key.target, spec, identity);
  }

  /// How long one request keeps reconnecting and asking again when the
  /// connection is lost: the switch restarts the server's Xray and the
  /// device's VPN or network can change meanwhile (RU 2026-11-28). Every
  /// request sent here repeats safely (same id: begin, status, commit,
  /// abort, lease begin and end).
  @visibleForTesting
  static Duration reachWindow = const Duration(seconds: 60);
  @visibleForTesting
  static Duration reachPause = const Duration(seconds: 2);

  Future<RunnerResponse> request(
    String action,
    String id, [
    Map<String, Object?>? payload,
    CancellationToken? cancel,
  ]) async {
    final using = cancel ?? token;
    final until = DateTime.now().add(reachWindow);
    final built = RunnerRequest.fromJson({
      'version': 1,
      'action': action,
      'id': id,
      if (payload != null) 'payload': jsonEncode(payload),
    });
    while (true) {
      try {
        final transport = runner.transport() ?? await _reconnect(using, until);
        return await transport.request(
          built,
          using,
          sudoPassword: runner.password(),
        );
      } on Object {
        using.check();
        if (!DateTime.now().isBefore(until)) rethrow;
        await using.bind(Future<void>.delayed(reachPause));
      }
    }
  }

  /// The server connection again, no later than [until].
  Future<RunnerTransport> _reconnect(
    CancellationToken using,
    DateTime until,
  ) async {
    final bounded = CancellationToken();
    final timer = Timer(until.difference(DateTime.now()), bounded.cancel);
    final linked = Completer<void>();
    unawaited(
      using.bind(linked.future).then((_) {}, onError: (_) => bounded.cancel()),
    );
    try {
      return await runner.reconnected(bounded);
    } on SshFailure catch (error) {
      if (error.issue != SshIssue.cancelled) rethrow;
      using.check();
      throw const FormatException('server_unavailable');
    } finally {
      timer.cancel();
      if (!linked.isCompleted) linked.complete();
    }
  }

  /// Leases [key] and checks it before the change: it must work (with
  /// [requireBoth], over TCP and UDP) from the same network as the others.
  Future<void> before(ConnectionTarget key, UpgradeComparison row) async {
    same();
    _signatures[key] = vpn.connections.signature(key);
    final lease = newVpnId();
    leases.add(lease);
    rows.add(row);
    final access = await request(
      'probe_begin',
      lease,
      vpn.connections.diagnosticPayload(key),
    );
    if (access.code != 'ok' || access.connectionProbe == null) {
      throw const FormatException('diagnostic_access');
    }
    final proxy = vpn.connections.compileDiagnostic(
      key,
      access.connectionProbe!,
    );
    if (proxy == null) throw const FormatException('unsupported_route');
    _fields.add(proxy.fields);
    final check = await vpn.connections.engine!.check(proxy.fields, token);
    row.before = check;
    changed?.call();
    final tcp = check.traffic?.tcp == true, udp = check.traffic?.udp == true;
    if (check.status != ConnectionCheckStatus.working ||
        (requireBoth ? !(tcp && udp) : !(tcp || udp))) {
      throw FormatException(check.code);
    }
    if (network.isEmpty) network = check.networkIdentity;
    if (check.networkIdentity != network) {
      throw const FormatException('network_changed');
    }
  }

  /// How long the checks after the change, and again after a rollback, keep
  /// trying a connection that fails. The server opens the window (and ends a
  /// rollback) only once its own traffic through the restarted version
  /// passes; what still fails here is this device's path, so it is retried
  /// instead of judged on one attempt (a false failure rolls back and
  /// restarts the server once more). Shared by all connections of one pass.
  @visibleForTesting
  static Duration retryWindow = const Duration(seconds: 60);
  @visibleForTesting
  static Duration retryPause = const Duration(seconds: 3);

  /// Checks connection [i] until [passes] or [retryWindow] from [until] is
  /// over; every attempt is recorded by [record].
  Future<ConnectionCheck> _retried(
    int i,
    CancellationToken using,
    DateTime until,
    bool Function(ConnectionCheck) passes,
    void Function(ConnectionCheck) record, {
    bool sameNetworkFirst = true,
  }) async {
    while (true) {
      if (sameNetworkFirst) await sameNetwork();
      final check = await vpn.connections.engine!.check(_fields[i], using);
      record(check);
      changed?.call();
      if (passes(check) ||
          using.isCancelled ||
          check.status == ConnectionCheckStatus.cancelled ||
          !DateTime.now().isBefore(until)) {
        return check;
      }
      await using.bind(Future<void>.delayed(retryPause));
    }
  }

  /// The same checks after the change; none may carry less than before.
  Future<List<Map<String, Object?>>> after() async {
    final until = DateTime.now().add(retryWindow);
    for (var i = 0; i < _fields.length; i++) {
      final row = rows[i];
      bool carried(bool? before, bool? now) => before != true || now == true;
      bool passes(ConnectionCheck check) =>
          check.status == ConnectionCheckStatus.working &&
          carried(row.before?.traffic?.tcp, check.traffic?.tcp) &&
          carried(row.before?.traffic?.udp, check.traffic?.udp);
      final check = await _retried(
        i,
        token,
        until,
        (check) => check.networkIdentity == network && passes(check),
        (check) => row
          ..after = check
          ..afterAttempts += 1,
      );
      if (check.networkIdentity != network) {
        throw const FormatException('network_changed');
      }
      if (!passes(check)) throw FormatException(check.code);
    }
    await sameNetwork();
    return results('after');
  }

  /// After a rollback, once more (retried like [after]): a restored version
  /// alone is not a claim that traffic has recovered too.
  /// [cancel] replaces [token] when that one was cancelled (a stopped
  /// upgrade is still compared after its rollback).
  Future<void> restore([CancellationToken? cancel]) async {
    final using = cancel ?? token;
    final until = DateTime.now().add(retryWindow);
    for (var i = 0; i < _fields.length; i++) {
      if (using.isCancelled) return;
      final row = rows[i];
      await _retried(
        i,
        using,
        until,
        (check) => check.status == ConnectionCheckStatus.working,
        (check) => row
          ..restored = check
          ..restoredAttempts += 1,
        sameNetworkFirst: false,
      );
    }
  }

  /// The name the app shows for a TrustTunnel endpoint or AmneziaWG
  /// interface of this server, else its id.
  String nameOf(String component, String id) {
    final spec = component == 'trusttunnel'
        ? vpn.workspace.ttEndpoints.where((e) => e.id == id).firstOrNull?.spec
        : vpn.workspace.awgInterfaces
              .where((i) => i.id == id)
              .firstOrNull
              ?.spec;
    return switch (spec?['name']) {
      final String name when name.isNotEmpty => name,
      _ => id,
    };
  }

  /// How long [close] asks again while the server still holds a lease for
  /// an upgrade whose rollback runs (`probe_busy`, `xray_check_busy`). A
  /// lease left open keeps its test client in the connection until its own
  /// expiry, and the resource meanwhile looks changed on the server.
  @visibleForTesting
  static Duration closeWait = const Duration(minutes: 3);
  @visibleForTesting
  static Duration closeRetry = const Duration(seconds: 3);

  /// Ends the leases (the server refuses while an upgrade still needs them;
  /// their own expiry stays armed) and the connection traffic. A lost
  /// connection is reconnected and the end asked again: a lease left open
  /// keeps its test client for up to 15 min, and meanwhile the resource
  /// looks changed and further checks and upgrades are refused (RU
  /// 2026-11-28: the network dropped right after a confirmed upgrade).
  Future<void> close() async {
    final until = DateTime.now().add(closeWait);
    for (final lease in leases) {
      while (true) {
        final cleanup = CancellationToken();
        final limit = Timer(const Duration(seconds: 20), cleanup.cancel);
        String? code;
        try {
          await runner.reconnected(cleanup);
          code = (await request('probe_end', lease, null, cleanup)).code;
        } catch (_) {
        } finally {
          limit.cancel();
        }
        final again =
            code == null ||
            const {'probe_busy', 'xray_check_busy'}.contains(code);
        if (!again || !DateTime.now().isBefore(until)) break;
        await Future<void>.delayed(closeRetry);
      }
    }
    vpn.upgradeBusy = false;
    if (_entered) await vpn.leaveConnectionTraffic?.call();
    _entered = false;
  }
}
