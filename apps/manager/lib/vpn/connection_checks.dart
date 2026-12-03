import 'dart:async';
import 'dart:convert';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_profile_compiler/tunhub_profile_compiler.dart';
import 'package:flutter/foundation.dart';
import '../runner/idempotent_retry.dart';
import 'reality_search_controller.dart';
import 'vpn_controller.dart';

typedef ConnectionTarget = ({String target, String resource});

enum InboundReadinessState {
  ready,
  pendingOperation,
  unconfirmedReadback,
  connectivityFailed,
}

class InboundReadinessResult {
  final InboundReadinessState state;
  final String? diagnosticReason;
  const InboundReadinessResult(this.state, [this.diagnosticReason]);
}

class _Entry {
  _Entry(
    this.signature,
    this.check, {
    this.maybeBlocked = false,
    this.afterSearch = false,
  });
  final String signature;
  final ConnectionCheck check;

  /// A failure a provider's temporary limit may explain: soon after SNI
  /// search checks on the server, or one that looks like it
  /// ([ConnectionCheck.looksLimited]).
  final bool maybeBlocked;

  /// [maybeBlocked] because an SNI search from here used the server just now.
  final bool afterSearch;
}

/// Device-local intentions run only after the exact resource has been read back.
class ConnectionChecks extends ChangeNotifier {
  ConnectionChecks(
    this.owner,
    this.engine,
    this.store, {
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now {
    owner.addListener(_changed);
    unawaited(_restore());
  }
  final VpnController owner;
  final ConnectionProbeEngine? engine;
  final SettingsStore? store;
  final DateTime Function() clock;
  final _pending = <ConnectionTarget>{};

  /// The first check after a change that failed is repeated once after
  /// [postChangeRetry]: the server may still be starting the inbound
  /// (REALITY answers some seconds after Xray restarts). One repeat, not a
  /// series: repeated failed handshakes from one network to the server
  /// address are what a provider may start to block.
  @visibleForTesting
  static Duration postChangeRetry = const Duration(seconds: 20);

  /// Targets whose post-change repeat is due at the time; they stay pending.
  final _retryAt = <ConnectionTarget, DateTime>{};

  /// Pending targets whose first check after the change already ran.
  final _retried = <ConnectionTarget>{};
  Timer? _postChangeTimer;

  /// A post-change repeat of [key] is waiting.
  bool retrying(ConnectionTarget key) =>
      _retryAt.containsKey(key) && !_limitRetried.contains(key);

  /// A failure that looked like a provider's limit is checked once more
  /// after [limitRetry], not after [postChangeRetry]: such a limit was seen
  /// to pass after minutes (owner, 2026-12-03), and checking sooner only
  /// adds handshakes the provider counts.
  @visibleForTesting
  static Duration limitRetry = const Duration(minutes: 5);

  /// Targets whose one repeat after a likely limit is scheduled or ran.
  final _limitRetried = <ConnectionTarget>{};

  /// When the repeat after a likely limit of [key] runs; null if none.
  DateTime? limitRetryAt(ConnectionTarget key) =>
      _limitRetried.contains(key) ? _retryAt[key] : null;

  /// The check tried the server and the traffic did not go through. TCP
  /// that went through with only UDP silent is a warning, not such a
  /// failure: neither an inbound still starting nor a provider's limit
  /// explains it, so it is neither repeated nor named a limit.
  static bool _failed(ConnectionCheck check) =>
      check.status == ConnectionCheckStatus.failed && !check.onlyUdpFailed ||
      check.status == ConnectionCheckStatus.notTested &&
          check.code == 'timeout';

  /// A failure that a server still starting the inbound can explain. An
  /// address that does not answer from this network is not asked again soon
  /// (unless SNI search checks just used its port, see [_afterCandidates]).
  static bool _retriesAfterChange(ConnectionCheck check) =>
      _failed(check) && check.code != 'endpoint_unreachable';

  /// How long after the traffic of an SNI search check the provider may
  /// still limit the server for this network: a burst of REALITY handshakes
  /// with changing SNI and 100 KB transfers is reported to get an address
  /// blocked for about ten minutes, on any of its ports (owner, 2026-12-03).
  @visibleForTesting
  static Duration candidateWindow = realitySearchCooldown;

  /// When an SNI search check last sent traffic to a server, on any port.
  final _candidateTraffic = <String, DateTime>{};

  /// When an SNI search last probed a server's neighbours from here.
  final _searchTraffic = <String, DateTime>{};

  /// An SNI search just probed the neighbours of [serverId] from this
  /// device: the provider may limit TLS to its range for a while (owner's
  /// report, 2026-12-02: VPN fails, SSH works).
  void noteSearch(String serverId) {
    final now = clock();
    _searchTraffic
      ..removeWhere((_, at) => now.difference(at) >= candidateWindow)
      ..[serverId] = now;
  }

  /// SNI search checks sent traffic to the server of [key], or a search
  /// probed its neighbours, within [candidateWindow]: a failure now may be
  /// a temporary block.
  bool _afterCandidates(ConnectionTarget key) {
    if (isAwgTarget(key.target) || isTtTarget(key.target)) return false;
    final now = clock();
    bool recent(DateTime? at) =>
        at != null && !now.isBefore(at) && now.difference(at) < candidateWindow;
    return recent(_searchTraffic[key.target]) ||
        recent(_candidateTraffic[key.target]);
  }

  final _external =
      <ConnectionTarget, ({Map<String, Object?> spec, String identity})>{};
  final _results = <ConnectionTarget, _Entry>{};
  final _busyBackoff = <ConnectionTarget, DateTime>{};
  Timer? _busyRetry;
  final _activeTargets = <ConnectionTarget>{};
  final _activeTokens = <ConnectionTarget, CancellationToken>{};
  CancellationToken? _token;
  ConnectionTarget? _explicitCurrent;
  ConnectionTarget? get current =>
      _explicitCurrent ?? _activeTargets.firstOrNull;
  set current(ConnectionTarget? value) => _explicitCurrent = value;
  bool _disposed = false, _scheduled = false, foreground = true;
  bool get busy =>
      _activeTargets.isNotEmpty || _token != null || current != null;
  bool isTargetRunning(ConnectionTarget key) =>
      _activeTargets.contains(key) || current == key;
  Future<void> _writes = Future.value();
  static const _key = 'mihomo.pendingConnectionChecks';

  Future<void> _restore() async {
    try {
      final text = await store?.readSetting(_key);
      if (text != null) {
        for (final row in (jsonDecode(text) as List).take(256)) {
          if (row is List &&
              row.length == 2 &&
              row[0] is String &&
              row[1] is String) {
            _pending.add((
              target: row[0] as String,
              resource: row[1] as String,
            ));
          }
        }
      }
    } catch (_) {}
    _changed();
  }

  Future<void> _save() {
    if (store == null) return Future.value();
    final value = jsonEncode([
      for (final key in _pending) [key.target, key.resource],
    ]);
    _writes = _writes
        .then((_) async {
          await store?.writeSetting(_key, value);
        })
        .catchError((Object _) {});
    return _writes;
  }

  Map<String, Object?>? spec(ConnectionTarget key) {
    if (_external[key] case final row?) return row.spec;
    final workspace = owner.workspace;
    if (isAwgTarget(key.target)) {
      return workspace.awgInterfaces
          .where(
            (r) =>
                r.serverId == vpnServerId(key.target) && r.id == key.resource,
          )
          .firstOrNull
          ?.spec;
    }
    if (isTtTarget(key.target)) {
      return workspace.ttEndpoints
          .where(
            (r) =>
                r.serverId == vpnServerId(key.target) && r.id == key.resource,
          )
          .firstOrNull
          ?.spec;
    }
    return workspace.inbounds
        .where((r) => r.serverId == key.target && r.id == key.resource)
        .firstOrNull
        ?.spec;
  }

  Map? _observed(ConnectionTarget key) =>
      (owner.workspace.servers[key.target]?['observed'] as List? ?? [])
          .whereType<Map>()
          .where((r) => r['id'] == key.resource)
          .firstOrNull;
  String? _identity(ConnectionTarget key) =>
      _external[key]?.identity ??
      owner.workspace.servers[key.target]?['identity'] as String?;
  ConnectionTarget registerExternal(
    String target,
    Map<String, Object?> spec,
    String identity,
  ) {
    final key = (target: target, resource: spec['id'] as String);
    if (_external.length >= 256 && !_external.containsKey(key)) {
      final evicted = _external.keys.first;
      _external.remove(evicted);
      _signatures.remove(evicted);
      _results.remove(evicted);
      _busyBackoff.remove(evicted);
      _retryAt.remove(evicted);
      _retried.remove(evicted);
    }
    _external[key] = (spec: Map.of(spec), identity: identity);
    _signatures.remove(key);
    return key;
  }

  InboundReadinessResult evaluateReadiness(ConnectionTarget key) {
    if (_external[key] case final row?) {
      if (row.spec['deleted'] == true) {
        return const InboundReadinessResult(
          InboundReadinessState.unconfirmedReadback,
          'vpn_user_deleted',
        );
      }
      if (row.spec['enabled'] != true) {
        return const InboundReadinessResult(
          InboundReadinessState.unconfirmedReadback,
          'vpn_disabled',
        );
      }
      if (owner.remote(key.target)?.identity != row.identity) {
        return const InboundReadinessResult(
          InboundReadinessState.connectivityFailed,
          'target_unavailable',
        );
      }
      return const InboundReadinessResult(InboundReadinessState.ready);
    }

    final wanted = spec(key);
    if (wanted == null || wanted['deleted'] == true) {
      return const InboundReadinessResult(
        InboundReadinessState.unconfirmedReadback,
        'missing_spec',
      );
    }
    if (wanted['enabled'] != true) {
      return const InboundReadinessResult(
        InboundReadinessState.unconfirmedReadback,
        'vpn_disabled',
      );
    }

    final record = owner.workspace.servers[key.target];
    if (record?['error'] != null) {
      return InboundReadinessResult(
        InboundReadinessState.connectivityFailed,
        record!['error'].toString(),
      );
    }
    if (owner.pendingOf(key.target) != null) {
      return const InboundReadinessResult(
        InboundReadinessState.pendingOperation,
        'vpn_pending',
      );
    }

    final observed = _observed(key);
    if (observed == null || observed['confirmed'] != true) {
      // The server state was read and this resource is not there (lost with
      // a reinstalled server or removed outside the app), or nothing was
      // ever sent to this target. Waiting will not help in either case.
      return InboundReadinessResult(
        InboundReadinessState.unconfirmedReadback,
        observed != null
            ? pendingReadbackCode(observed)
            : record?['verifiedAt'] != null
            ? 'vpn_missing'
            : owner.neverSent(key.target)
            ? 'vpn_not_sent'
            : pendingReadbackCode(null),
      );
    }
    if (observed['workspaceId'] !=
        owner.workspace.resourceWorkspaceId(key.target)) {
      return const InboundReadinessResult(
        InboundReadinessState.unconfirmedReadback,
        'vpn_conflict',
      );
    }
    if (canonicalJson(observed['spec']) != canonicalJson(wanted)) {
      final issue = owner.prepareError(key.target);
      if (issue != null &&
          !const {
            'vpn_conflict',
            'vless_conflict',
            'awg_conflict',
            'tt_conflict',
            'vpn_adoption_conflict',
          }.contains(issue)) {
        return InboundReadinessResult(
          InboundReadinessState.connectivityFailed,
          issue,
        );
      }
      return const InboundReadinessResult(
        InboundReadinessState.unconfirmedReadback,
        'vpn_conflict',
      );
    }
    return const InboundReadinessResult(InboundReadinessState.ready);
  }

  bool _ready(ConnectionTarget key) =>
      evaluateReadiness(key).state == InboundReadinessState.ready;

  VpnWorkspace _isolated(ConnectionTarget key) {
    if (_external[key] case final row?) {
      return owner.workspace.copy(
        inbounds: isAwgTarget(key.target) || isTtTarget(key.target)
            ? []
            : [VlessInbound(serverId: key.target, spec: row.spec)],
        awgInterfaces: isAwgTarget(key.target)
            ? [AwgInterface(serverId: vpnServerId(key.target), spec: row.spec)]
            : [],
        ttEndpoints: isTtTarget(key.target)
            ? [
                TrustTunnelEndpoint(
                  serverId: vpnServerId(key.target),
                  spec: row.spec,
                ),
              ]
            : [],
      );
    }
    return owner.workspace.copy(
      inbounds: isAwgTarget(key.target) || isTtTarget(key.target)
          ? []
          : owner.workspace.inbounds
                .where((r) => r.id == key.resource && r.serverId == key.target)
                .toList(),
      awgInterfaces: isAwgTarget(key.target)
          ? owner.workspace.awgInterfaces
                .where(
                  (r) =>
                      r.id == key.resource &&
                      r.serverId == vpnServerId(key.target),
                )
                .toList()
          : [],
      ttEndpoints: isTtTarget(key.target)
          ? owner.workspace.ttEndpoints
                .where(
                  (r) =>
                      r.id == key.resource &&
                      r.serverId == vpnServerId(key.target),
                )
                .toList()
          : [],
    );
  }

  PreparedProxy? _proxy(
    VpnWorkspace workspace,
    String userId,
    ConnectionTarget key,
  ) {
    final nodes = isAwgTarget(key.target)
        ? awgUserAccesses(
            workspace,
            userId,
            serverNames: owner.profileServerNames,
          )
        : isTtTarget(key.target)
        ? ttUserAccesses(
            workspace,
            userId,
            serverNames: owner.profileServerNames,
          )
        : vlessUserAccesses(
            workspace,
            userId,
            serverNames: owner.profileServerNames,
          );
    return nodes.where((node) => node.identity.id == key.resource).firstOrNull;
  }

  /// The access of the service mode test client to [key], once the server
  /// shows it there (see [ServiceModeFlow.serviceTestClient]).
  PreparedProxy? serviceTestProxy(ConnectionTarget key) {
    if (_external.containsKey(key)) return null;
    final test = owner.serviceTestClient(key.target);
    if (test == null) return null;
    try {
      final isolated = _isolated(key);
      return _proxy(
        isolated.copy(users: [...isolated.users, test]),
        test.id,
        key,
      );
    } catch (_) {
      return null;
    }
  }

  /// The share link of the service mode test client to [key]; null until
  /// the server shows the client there or when the resource has no
  /// standard link form.
  ProxyShareLink? serviceTestLink(ConnectionTarget key) {
    final proxy = serviceTestProxy(key);
    return proxy == null ? null : proxyShareLink(proxy.fields, proxy.name);
  }

  PreparedProxy? _existing(ConnectionTarget key) {
    if (_external.containsKey(key)) return null;
    if (serviceTestProxy(key) case final test?) return test;
    for (final user in owner.workspace.users.where(
      (u) => u.enabled && !u.deleted,
    )) {
      try {
        final proxy = _proxy(_isolated(key), user.id, key);
        if (proxy != null) return proxy;
      } catch (_) {}
    }
    return null;
  }

  String signature(ConnectionTarget key) => _signature(key);

  /// Enters the app-wide traffic slot, retrying briefly while it is taken.
  Future<bool> _enterTraffic(CancellationToken token) async {
    var entered = await owner.enterConnectionTraffic!();
    for (var attempt = 0; !entered && attempt < 4; attempt++) {
      if (token.isCancelled) break;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (token.isCancelled) break;
      entered = await owner.enterConnectionTraffic!();
    }
    return entered;
  }

  /// How long a lease end keeps reconnecting and asking again: a lease left
  /// open keeps its test client on the server until it expires (up to
  /// 15 min), and meanwhile the resource looks changed and further checks
  /// and upgrades are refused. probe_end repeats safely (same id).
  @visibleForTesting
  static Duration leaseEndWindow = const Duration(seconds: 60);
  @visibleForTesting
  static Duration leaseEndPause = const Duration(seconds: 2);

  /// Ends a diagnostic lease on [target], each attempt with its own
  /// deadline; a lost connection is reconnected and the end asked again,
  /// as DeviceUpgradeChecks does. Null when the server confirmed cleanup of
  /// an unchanged resource; otherwise the result code.
  Future<String?> _endLease(
    VpnRemote connection,
    String lease,
    String target,
  ) async {
    VpnRemote? current = connection;
    final response = await retryIdempotent<RunnerResponse>(
      attempt: (cleanup) async {
        final remote = current;
        if (remote == null) return null;
        return remote.transport.request(
          RunnerRequest.fromJson({
            'version': 1,
            'action': 'probe_end',
            'id': lease,
          }),
          cleanup,
          sudoPassword: remote.password,
        );
      },
      transient: (response) => response.code == 'probe_busy',
      attemptLimit: const Duration(seconds: 15),
      pause: leaseEndPause,
      until: DateTime.now().add(leaseEndWindow),
      stopped: () => _disposed,
      beforeRetry: () async {
        try {
          await owner.ensureConnected(target);
        } finally {
          current = owner.remote(target);
        }
      },
    );
    if (response == null || response.connectionProbe?['closed'] != true) {
      return 'cleanup_pending';
    }
    if (response.connectionProbe?['stable'] != true) return 'changed';
    return null;
  }

  /// FR-SNI: traffic from this device, including a 100 KB transfer, through a
  /// temporary REALITY inbound with [target] and [sni] on [serverId]. The
  /// lease is always ended; a pending cleanup is the result.
  Future<ConnectionCheck> checkRealityTarget({
    required String serverId,
    required String panelId,
    required String endpoint,
    required String target,
    required String sni,

    /// Port of the inbound being edited: the server opens the temporary
    /// inbound there when the port is free, otherwise on a free high port.
    /// Runner v104 accepts it; [owner.remote] exists only while the installed
    /// runner is the bundled release (an older one is updated first).
    int? port,

    /// transport, path, host, mode and xhttp of the edited inbound: the
    /// temporary inbound has the same transport (runner v111).
    Map<String, Object?> stream = const {},

    /// The saved inbound being edited and its [workspace]: when it holds
    /// [port] itself, the server lends it for the check (runner v111).
    String resource = '',
    String workspace = '',
    CancellationToken? cancellation,

    /// 0 creating the temporary inbound, 1 traffic through it on the port
    /// it got, 2 removing it.
    void Function(int stage, [int? port])? onStage,
  }) async {
    final token = cancellation ?? CancellationToken();
    ConnectionCheck outcome(ConnectionCheckStatus status, String code) =>
        ConnectionCheck(status: status, code: code, at: DateTime.now().toUtc());
    if (_disposed || engine == null) {
      return outcome(ConnectionCheckStatus.notTested, 'runtime_unavailable');
    }
    if (!await owner.ensureConnected(serverId)) {
      return outcome(ConnectionCheckStatus.notTested, 'server_unavailable');
    }
    final connection = owner.remote(serverId);
    if (connection == null) {
      return outcome(ConnectionCheckStatus.notTested, 'server_unavailable');
    }
    final lease = newVpnId();
    var entered = false;
    // The server port the device sent the check's traffic to.
    int? trafficPort;
    // No return inside the try below: the lease end must be able to replace
    // the result.
    Future<ConnectionCheck> attempt() async {
      onStage?.call(0);
      final response = await connection.transport.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': 'probe_begin',
          'id': lease,
          'payload': jsonEncode({
            'protocol': 'reality_target',
            'panel': panelId,
            'target': target,
            'sni': sni,
            if (port != null && port >= 1 && port <= 65535) ...{
              'port': port,
              if (resource.isNotEmpty && workspace.isNotEmpty) ...{
                'resource': resource,
                'workspace': workspace,
              },
            },
            if (stream.isNotEmpty) 'stream': stream,
          }),
        }),
        token,
        sudoPassword: connection.password,
      );
      final observation = response.connectionProbe?['observation'];
      if (response.code != 'ok' || observation is! Map) {
        return outcome(
          ConnectionCheckStatus.notTested,
          response.code == 'ok' ? 'diagnostic_access' : response.code,
        );
      }
      final client = (observation['clients'] as List).single as Map;
      final probed = (observation['spec'] as Map)['port'];
      final fields = vlessProxyFields(
        name: 'reality-target-check',
        spec: {
          ...Map<String, Object?>.from(observation['spec'] as Map),
          'endpoint': endpoint,
        },
        observation: observation,
        uuid: client['uuid'] as String,
      );
      if (owner.enterConnectionTraffic != null) {
        if (!await _enterTraffic(token)) {
          return outcome(ConnectionCheckStatus.notTested, 'busy');
        }
        entered = true;
      }
      onStage?.call(1, probed is int ? probed : null);
      final dialed = fields['port'];
      if (dialed is int) trafficPort = dialed;
      return engine!.check(fields, token, udp: false, download: true);
    }

    ConnectionCheck result;
    try {
      result = await attempt();
    } catch (_) {
      result = outcome(
        token.isCancelled
            ? ConnectionCheckStatus.cancelled
            : ConnectionCheckStatus.notTested,
        token.isCancelled ? 'cancelled' : 'diagnostic_access',
      );
    }
    if (trafficPort != null) {
      final now = clock();
      _candidateTraffic
        ..removeWhere((_, at) => now.difference(at) >= candidateWindow)
        ..[serverId] = now;
    }
    onStage?.call(2);
    final ended = await _endLease(connection, lease, serverId);
    if (ended != null) result = outcome(ConnectionCheckStatus.notTested, ended);
    if (entered) await owner.leaveConnectionTraffic?.call();
    return result;
  }

  Map<String, Object?> diagnosticPayload(ConnectionTarget key) => {
    'protocol': isAwgTarget(key.target)
        ? 'awg'
        : isTtTarget(key.target)
        ? 'tt'
        : 'vless',
    'resource': key.resource,
    if (_external.containsKey(key)) 'external': true,
    'workspace': owner.workspace.resourceWorkspaceId(key.target),
    'spec': spec(key),
  };

  PreparedProxy? compileDiagnostic(ConnectionTarget key, Map access) {
    final user = VpnUser.fromJson(
      Map<String, dynamic>.from(access['user'] as Map),
    );
    final isolated = _isolated(key);
    final temporary = isolated.copy(
      users: [user],
      servers: {
        ...isolated.servers,
        key.target: {
          ...?isolated.servers[key.target],
          'observed': [access['observation']],
          'pending': null,
          'error': null,
        },
      },
    );
    return _proxy(temporary, user.id, key);
  }

  /// Signatures depend only on the immutable workspace, the profile server
  /// names and [_external]; each is computed once per workspace instance
  /// instead of on every build of every check tile.
  final _signatures = <ConnectionTarget, String>{};
  VpnWorkspace? _signaturesWorkspace;
  Map<String, String> _signaturesNames = const {};

  String _signature(ConnectionTarget key) {
    final names = owner.profileServerNames;
    if (!identical(_signaturesWorkspace, owner.workspace) ||
        !mapEquals(_signaturesNames, names)) {
      _signatures.clear();
      _signaturesWorkspace = owner.workspace;
      _signaturesNames = names;
    }
    return _signatures[key] ??= canonicalJson([
      spec(key),
      _identity(key),
      _observed(key)?['revision'],
      _existing(key)?.fields,
    ]);
  }

  ConnectionCheck? result(ConnectionTarget key) =>
      _result(key, ready: _ready(key));

  /// Everything one check tile shows, with readiness evaluated once.
  ({
    bool running,
    ConnectionCheck? result,
    bool available,
    String? reasonCode,
    bool maybeBlocked,
    bool afterSearch,
  })
  viewState(ConnectionTarget key) {
    final readiness = evaluateReadiness(key);
    final available = readiness.state == InboundReadinessState.ready;
    final running = isTargetRunning(key) || current == key;
    final result = _result(key, ready: available);
    return (
      running: running,
      result: result,
      available: available,
      reasonCode: !running && result == null && !available
          ? readiness.diagnosticReason
          : null,
      maybeBlocked: result != null && _results[key]!.maybeBlocked,
      afterSearch: result != null && _results[key]!.afterSearch,
    );
  }

  ConnectionCheck? _result(ConnectionTarget key, {required bool ready}) {
    final entry = _results[key];
    if (entry == null ||
        !ready ||
        entry.signature != _signature(key) ||
        DateTime.now().difference(entry.check.at) >
            (entry.check.code == 'busy'
                ? const Duration(seconds: 15)
                : const Duration(minutes: 5))) {
      return null;
    }
    return entry.check;
  }

  final skipped = <ConnectionTarget>{};
  int completed = 0, total = 0;
  bool available(ConnectionTarget key) =>
      evaluateReadiness(key).state == InboundReadinessState.ready;

  String? unavailableReasonCode(ConnectionTarget key) {
    final res = evaluateReadiness(key);
    return res.state == InboundReadinessState.ready
        ? null
        : res.diagnosticReason;
  }

  bool _queue = false;
  bool get queueRunning => _queue;
  Future<void> checkAll(Iterable<ConnectionTarget> keys) async {
    if (owner.busy) {
      final idle = Completer<void>();
      void onBusyChanged() {
        if (!owner.busy && !idle.isCompleted) idle.complete();
      }

      owner.addListener(onBusyChanged);
      try {
        await idle.future.timeout(const Duration(seconds: 15));
      } catch (_) {
        if (owner.busy) return;
      } finally {
        owner.removeListener(onBusyChanged);
      }
    }
    if (_queue || busy || _disposed || !foreground) return;
    _queue = true;
    skipped.clear();
    completed = 0;
    final queue = keys.toSet().toList();
    total = queue.length;
    final deadline = Timer(const Duration(minutes: 10), cancel);
    notifyListeners();
    try {
      final items = queue.take(64).toList();
      _queueLeft
        ..clear()
        ..addAll(items);
      var cursor = 0;
      const concurrency = 4;
      Future<void> worker() async {
        var skippedBatch = false;
        while (_queue && foreground && !_disposed) {
          if (cursor >= items.length) break;
          final key = items[cursor++];
          _queueLeft.remove(key);
          if (!_ready(key)) {
            skipped.add(key);
            skippedBatch = true;
          } else {
            if (skippedBatch) {
              notifyListeners();
              skippedBatch = false;
            }
            await check(key, fromQueue: true);
          }
          completed++;
        }
        if (skippedBatch && !_disposed) {
          notifyListeners();
        }
      }

      final workerCount = items.length < concurrency
          ? items.length
          : concurrency;
      await Future.wait(List.generate(workerCount, (_) => worker()));
      skipped.addAll(queue.skip(completed));
    } finally {
      deadline.cancel();
      _queue = false;
      _queueLeft.clear();
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> mark(ConnectionTarget key) async {
    _results.remove(key);
    _busyBackoff.remove(key);
    _retryAt.remove(key);
    _retried.remove(key);
    _limitRetried.remove(key);
    final value = spec(key);
    if (value?['enabled'] == true && value?['deleted'] != true) {
      _pending.add(key);
    } else {
      _pending.remove(key);
    }
    await _save();
  }

  Future<void> forgetServers(Set<String> serverIds) async {
    bool belongs(ConnectionTarget key) =>
        serverIds.contains(vpnServerId(key.target));
    _pending.removeWhere(belongs);
    _external.removeWhere((key, _) => belongs(key));
    _signatures.removeWhere((key, _) => belongs(key));
    _results.removeWhere((key, _) => belongs(key));
    _busyBackoff.removeWhere((key, _) => belongs(key));
    _retryAt.removeWhere((key, _) => belongs(key));
    _retried.removeWhere(belongs);
    _limitRetried.removeWhere(belongs);
    _candidateTraffic.removeWhere((key, _) => serverIds.contains(key));
    _searchTraffic.removeWhere((key, _) => serverIds.contains(key));
    skipped.removeWhere(belongs);
    await _save();
    if (!_disposed) notifyListeners();
  }

  int _inFlight = 0;
  Completer<void>? _idle;

  /// Targets of a running "check all" that have not started yet.
  final _queueLeft = <ConnectionTarget>{};

  /// Interrupts running checks so a workspace change can start, and waits
  /// until their server-side cleanup has finished. Interrupted checks stay
  /// pending and run again once the change completes.
  Future<void> yieldToChange({
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (!busy && _inFlight == 0) return;
    // Interrupted and not yet started checks run again after the change.
    _pending
      ..addAll(_activeTargets)
      ..addAll(_queueLeft);
    _queueLeft.clear();
    unawaited(_save());
    cancel(retryOnResume: true);
    if (_inFlight == 0) return;
    final idle = _idle ??= Completer<void>();
    await idle.future.timeout(timeout, onTimeout: () {});
  }

  void setForeground(bool value) {
    foreground = value;
    if (!value) {
      cancel(retryOnResume: true);
    } else {
      _changed();
    }
  }

  void cancel({bool retryOnResume = false}) {
    if (!retryOnResume && current != null) {
      _pending.remove(current);
      unawaited(_save());
    }
    _queue = false;
    for (final token in _activeTokens.values) {
      token.cancel();
    }
    _activeTokens.clear();
    _activeTargets.clear();
    current = null;
    _token?.cancel();
    _token = null;
  }

  /// Wakes the scheduler at the earliest repeat that is due.
  void _armRetry() {
    final at = clock();
    final due = _retryAt.values.fold<DateTime?>(
      null,
      (a, b) => a == null || b.isBefore(a) ? b : a,
    );
    _postChangeTimer?.cancel();
    if (due == null) return;
    _postChangeTimer = Timer(
      due.isAfter(at) ? due.difference(at) : Duration.zero,
      _changed,
    );
  }

  void _changed() {
    if (_disposed ||
        _scheduled ||
        _queue ||
        busy ||
        !foreground ||
        engine == null ||
        !owner.loaded ||
        owner.busy) {
      return;
    }
    _scheduled = true;
    scheduleMicrotask(() async {
      _scheduled = false;
      if (_disposed || busy || !foreground || owner.busy) {
        return;
      }
      final missing = _pending
          .where((k) => spec(k) == null || spec(k)?['deleted'] == true)
          .toList();
      _pending.removeAll(missing);
      if (missing.isNotEmpty) unawaited(_save());
      final now = DateTime.now(), at = clock();
      final next = _pending.where((k) {
        if (!_ready(k)) return false;
        if (_retryAt[k] case final due? when at.isBefore(due)) return false;
        final last = _busyBackoff[k];
        return last == null ||
            now.difference(last) > const Duration(seconds: 15);
      }).firstOrNull;
      if (next != null) {
        await check(next);
        return;
      }
      // A repeat not due yet by the clock is asked for again when it is.
      final due = _retryAt.entries
          .where((e) => _pending.contains(e.key) && at.isBefore(e.value))
          .map((e) => e.value)
          .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
      if (due != null && _postChangeTimer?.isActive != true) {
        _postChangeTimer = Timer(due.difference(at), _changed);
      }
    });
  }

  Future<ConnectionCheck?> check(
    ConnectionTarget key, {
    bool fromQueue = false,
  }) async {
    if (_disposed ||
        !foreground ||
        !_ready(key) ||
        _activeTargets.contains(key) ||
        (!fromQueue && (_queue || busy)) ||
        owner.busy) {
      return null;
    }
    final token = CancellationToken();
    _inFlight++;
    _token ??= token;
    _activeTokens[key] = token;
    _activeTargets.add(key);
    current = _activeTargets.firstOrNull;
    final signature = _signature(key);
    // The first check of a change; a repeat already ran is the last one.
    final afterChange = _pending.contains(key) && !_retried.contains(key);
    final afterCandidates = _afterCandidates(key);
    _retryAt.remove(key);
    notifyListeners();
    ConnectionCheck outcome(ConnectionCheckStatus status, String code) =>
        ConnectionCheck(status: status, code: code, at: DateTime.now().toUtc());
    var result = outcome(
      ConnectionCheckStatus.notTested,
      'runtime_unavailable',
    );
    bool trafficEntered = false;
    String? lease;
    VpnRemote? connection;
    try {
      if (engine == null) return result;
      var proxy = _existing(key);
      if (proxy == null) {
        if (spec(key)?['internal'] == true) {
          result = outcome(
            ConnectionCheckStatus.notTested,
            'unsupported_route',
          );
          return result;
        }
        if (!await owner.ensureConnected(key.target)) {
          result = outcome(
            ConnectionCheckStatus.notTested,
            'server_unavailable',
          );
          return result;
        }
        token.check();
        connection = owner.remote(key.target);
        if (connection == null || connection.identity != _identity(key)) {
          result = outcome(ConnectionCheckStatus.notTested, 'changed');
          return result;
        }
        lease = newVpnId();
        final response = await connection.transport.request(
          RunnerRequest.fromJson({
            'version': 1,
            'action': 'probe_begin',
            'id': lease,
            'payload': jsonEncode(diagnosticPayload(key)),
          }),
          token,
          sudoPassword: connection.password,
        );
        final access = response.connectionProbe;
        if (response.code != 'ok' || access == null) {
          result = outcome(
            ConnectionCheckStatus.notTested,
            'diagnostic_access',
          );
          return result;
        }
        proxy = compileDiagnostic(key, access);
      }
      if (proxy == null) {
        result = outcome(ConnectionCheckStatus.notTested, 'unsupported');
        return result;
      }
      if (owner.enterConnectionTraffic != null) {
        if (!await _enterTraffic(token)) {
          result = outcome(ConnectionCheckStatus.notTested, 'busy');
          return result;
        }
        trafficEntered = true;
      }
      result = await engine!.check(proxy.fields, token);
    } catch (_) {
      result = outcome(
        token.isCancelled
            ? ConnectionCheckStatus.cancelled
            : ConnectionCheckStatus.notTested,
        token.isCancelled ? 'cancelled' : 'diagnostic_access',
      );
    } finally {
      if (lease != null && connection != null) {
        final ended = await _endLease(connection, lease, key.target);
        if (ended != null) {
          result = outcome(ConnectionCheckStatus.notTested, ended);
        }
      }
      if (trafficEntered) await owner.leaveConnectionTraffic?.call();
      if (!_disposed && signature == _signature(key)) {
        // Soon after SNI search checks on this port the first failure after
        // a change is repeated even when the address did not answer; what
        // fails after that may be the provider's temporary block.
        final repeat =
            afterChange &&
            (_retriesAfterChange(result) || afterCandidates && _failed(result));
        // A server restarting its inbound looks the same as a limit, so the
        // post-change repeat comes first.
        final blocked =
            !repeat &&
            _failed(result) &&
            (afterCandidates || result.looksLimited);
        _results[key] = _Entry(
          signature,
          result,
          maybeBlocked: blocked,
          afterSearch: blocked && afterCandidates,
        );
        if (result.code == 'busy') {
          _busyBackoff[key] = DateTime.now();
          // Nothing else may change afterwards; retry once the backoff ends
          // instead of leaving "busy" on the tile for good.
          _busyRetry?.cancel();
          _busyRetry = Timer(const Duration(seconds: 16), _changed);
        } else {
          _busyBackoff.remove(key);
          if (repeat) {
            // Stays pending; shown as failed with a repeat on the way.
            _retried.add(key);
            _retryAt[key] = clock().add(postChangeRetry);
            _armRetry();
          } else if (blocked && !_limitRetried.contains(key)) {
            // One repeat once such a limit usually passed; not a series.
            _pending.add(key);
            _retried.add(key);
            _limitRetried.add(key);
            _retryAt[key] = clock().add(limitRetry);
            _armRetry();
          } else if (result.status != ConnectionCheckStatus.cancelled) {
            _pending.remove(key);
            _retried.remove(key);
            _limitRetried.remove(key);
          }
        }
        await _save();
      }
      _activeTokens.remove(key);
      _activeTargets.remove(key);
      if (_token == token) {
        _token = _activeTokens.values.firstOrNull;
      }
      current = _activeTargets.firstOrNull;
      if (--_inFlight == 0) {
        _idle?.complete();
        _idle = null;
      }
      if (!_disposed) {
        notifyListeners();
        _changed();
      }
    }
    return result;
  }

  @override
  void dispose() {
    _disposed = true;
    _busyRetry?.cancel();
    _postChangeTimer?.cancel();
    cancel(retryOnResume: true);
    owner.removeListener(_changed);
    super.dispose();
  }
}
