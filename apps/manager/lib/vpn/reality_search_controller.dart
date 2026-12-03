import 'dart:async';
import 'dart:convert';

import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:flutter/foundation.dart';

import 'server_check_log.dart';

/// The target a search proposes for the REALITY form: the verified name as
/// Target (owner's choice, 2026-11-28; the server resolves it itself) and SNI.
typedef RealityTargetChoice = ({String target, String sni});

/// Where a connection check of a REALITY target runs (owner, 2026-12-03):
/// providers may pass the inbound's port (443) and high ports differently.
enum RealityCheckPort {
  /// The port of the edited inbound, as clients will connect.
  inbound,

  /// A temporary inbound on a free high port; nothing else changes.
  high,
}

/// The edited inbound a connection check stands in for.
final class RealityCheckInbound {
  const RealityCheckInbound({
    this.port,
    this.stream = const {},
    this.resource = '',
    this.lends = false,
  });

  /// The form's listen port; null while it is not a port.
  final int? port;

  /// transport, path, host, mode and xhttp of the form: the check opens
  /// the same transport as the inbound will have.
  final Map<String, Object?> stream;

  /// The saved inbound; '' for a new one.
  final String resource;

  /// The saved inbound holds [port] now, so a check there lends it: its
  /// connections drop for the check.
  final bool lends;

  /// What the check asks the server for at [place]: a high port keeps the
  /// transport and names no port or inbound.
  RealityCheckInbound at(RealityCheckPort place) =>
      place == RealityCheckPort.inbound && port != null
      ? this
      : RealityCheckInbound(stream: stream);
}

/// What a connection check of this session ended with, as shown in place.
/// [blocked]: the provider's limit may be the reason, so the pair is not
/// rejected: it failed within [realitySearchCooldown] of the search, while
/// the window of a likely limit is open for the server from this network
/// ([ServerCheckLog]: a series of checks or a failure like a limit), or the
/// way it failed looks like a limit ([ConnectionCheck.looksLimited]).
enum RealityConnectOutcome {
  works,
  fails,
  blocked,
  unknown,
  cancelled,
  cleanupPending,
}

/// How long after a search the provider may keep TLS from this network to
/// the server's range limited (owner's report, Aeza, 2026-12-02: VPN from
/// the home network fails for a while, SSH keeps working). Reports put such
/// a TSPU limit at minutes; 15 is a margin, not a measurement.
const realitySearchCooldown = Duration(minutes: 15);

/// The code a Mihomo check failed within the cooldown is saved with.
const realityCooldownCode = 'search_cooldown';

/// One finished connection check, for a notice when its details are closed.
typedef RealityConnectFinished = ({
  String key,
  String sni,
  RealityConnectOutcome outcome,
  int serial,
});

RealityTargetChoice realityChoice(RealityCandidate c) =>
    (target: '${c.target.sni}:${c.target.port}', sni: c.target.sni);

/// The address the device verified, shown for reference only.
String realityVerifiedAddress(RealityCandidate c) =>
    c.target.ip.family == IpFamily.ipv6
    ? '[${c.target.ip.canonical}]:${c.target.port}'
    : '${c.target.ip.canonical}:${c.target.port}';

/// Typical length of a search: most closed addresses answer at once, about
/// four in ten wait for the connect timeout; batches wait out their pause,
/// in the discovery and in the name check of up to 48 pairs. The server
/// pauses after every round of [TlsScanLimits.concurrency] connections.
Duration realitySearchEstimate(
  int addresses,
  RealitySearchPacing pacing, {
  RealitySearchSite site = RealitySearchSite.device,
}) {
  final limits = pacing.limits;
  final perAddress =
      limits.connect.inMilliseconds * .4 + 300 * .6; // ms, observed mix
  final size = site == RealitySearchSite.server
      ? limits.concurrency
      : limits.batchSize.clamp(1, 1 << 16);
  final batches = (addresses / size).ceil() + (48 / size).ceil();
  final pause = (pacing.pause + pacing.jitter ~/ 2).inMilliseconds;
  final ms =
      addresses * perAddress / limits.concurrency +
      48 * 300 / limits.concurrency +
      batches * pause +
      2000;
  return Duration(milliseconds: ms.round());
}

/// [value] when it is a TCP port, else null: a saved result must load again.
int? _port(int? value) =>
    value != null && value >= 1 && value <= 65535 ? value : null;

/// One search per server, alive while its VLESS panel is. Its checkpoint and
/// result stay on this device (settings store), never in sync.
class RealitySearchController extends ChangeNotifier {
  RealitySearchController({
    required this.serverId,
    required this.search,
    this.serverSearch,
    this.store,
    this.checkFromServer,
    this.checkConnection,
    this.onProbes,
    this.log,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now {
    ready = _load();
  }
  final String serverId;
  final RealityTargetSearch search;

  /// The search run by the server itself; null offers only this device.
  final ServerRealitySearch? serverSearch;
  final SettingsStore? store;

  /// The 3x-ui check of one target and SNI made by the server; null when the
  /// panel is not reachable now.
  final Future<Map<String, dynamic>?> Function(String target, String sni)?
  checkFromServer;

  /// Traffic from this device through a temporary inbound with the chosen
  /// Target and SNI (FR-SNI, level 4); null without a server connection.
  /// [inbound] is the edited inbound as asked for (no port = a high one);
  /// the traffic stage reports the port the check got.
  final Future<ConnectionCheck> Function(
    RealityTargetChoice choice,
    CancellationToken cancellation,
    void Function(int stage, [int? port]) onStage,
    RealityCheckInbound? inbound,
  )?
  checkConnection;

  /// The place chosen for the last connection check, offered first next.
  RealityCheckPort place = RealityCheckPort.inbound;

  /// Checks that sent traffic to servers from this device, by network:
  /// [checkConnection] notes its own there. Null: no window, no pause.
  final ServerCheckLog? log;

  /// The least pause after a check of this server before a connection
  /// check of the next pair: a series of handshakes from one network is
  /// what a provider was seen to limit (owner, 2026-12-03). With it three
  /// checks take two and a half minutes or more instead of one.
  @visibleForTesting
  static Duration checkPause = const Duration(seconds: 60);

  /// When the next connection check may start; null when it may now.
  DateTime? get nextCheckAt {
    final last = log?.lastCheck(serverId);
    if (last == null) return null;
    final at = last.add(checkPause);
    return clock().isBefore(at) ? at : null;
  }

  /// Told after every batch of probes from this device, so other checks
  /// of this server know the provider may limit it for a while.
  final void Function()? onProbes;
  final DateTime Function() clock;

  /// When the last probe of a search left this device; with the network
  /// of the saved state it marks [cooldownUntil].
  DateTime? probedAt;

  /// Until when VPN from this network to the server may fail because of
  /// the search; null when that time passed or the network is another.
  DateTime? get cooldownUntil {
    final at = probedAt;
    if (at == null || otherNetwork) return null;
    final until = at.add(realitySearchCooldown);
    return clock().isBefore(until) ? until : null;
  }

  /// Pairs whose connection check runs now, with its stage (0 create,
  /// 1 traffic, 2 remove).
  final connecting = <String, int>{};

  /// Pairs whose running check was asked to stop.
  final cancelling = <String>{};

  /// Results of this session, including a cancel; saved ones are in state.
  final outcomes = <String, RealityConnectOutcome>{};

  /// The last finished check; its serial grows with every check.
  RealityConnectFinished? finished;
  final _connectTokens = <String, CancellationToken>{};
  var _serial = 0;

  /// Pairs whose server check runs now.
  final checking = <String>{};

  /// The last server check could not run: no connection or panel sign-in.
  bool serverUnavailable = false;

  /// Generation of the automatic finalist checks; [cancelFinalists] moves
  /// it on, which ends a queue that runs (its check in flight finishes).
  var _finalists = 0;

  /// The finalist queue was cancelled (a target was chosen, the page
  /// closed): a search that ends later does not start it. A new search, a
  /// resumed one or the page opened again ([allowFinalists]) lifts it.
  bool _finalistsHeld = false;
  late final Future<void> ready;

  RealitySearchState? state;

  /// The pace of the saved or running search; a resume keeps it.
  RealitySearchPace pace = RealitySearchPace.gentle;

  /// The pace a new search starts with without asking, on every server of
  /// this device; null asks each time (owner, 2026-12-02).
  RealitySearchPace? rememberedPace;
  static const _paceKey = 'realitySearch.pace';

  /// Where the saved or running search probes from.
  RealitySearchSite site = RealitySearchSite.server;

  /// Where a new search probes from without asking; null asks each time.
  RealitySearchSite? rememberedSite;
  static const _siteKey = 'realitySearch.site';

  /// The id of the server's search being followed or saved.
  String? remoteId;

  /// The running server search was stopped by the user, not detached.
  bool _stopping = false;

  /// The server search is followed now but the runner cannot be reached:
  /// it goes on there, and its results come at the next connection.
  bool get waitingForServer => running && state?.code == 'server_waiting';
  bool running = false;

  /// The device network differs from the one the saved results come from.
  bool otherNetwork = false;
  bool storeFailed = false;
  CancellationToken? _token;
  Future<void> _writes = Future.value();
  bool _disposed = false;

  String get _key => 'realitySearch.$serverId';
  List<RealityCandidate> get candidates =>
      state?.candidates(clock()) ?? const [];
  List<RealityCandidate> get recommended => [
    for (final c in candidates)
      if (c.suitable) c,
  ];

  /// Best finished candidate, offered to the next inbound of this server.
  RealityCandidate? get best =>
      state?.phase == RealitySearchPhase.done && recommended.isNotEmpty
      ? recommended.first
      : null;

  /// A stopped search that can continue on the same network. A stopped
  /// server search starts anew: the server keeps no checkpoint to resume.
  bool get resumable =>
      !running &&
      site == RealitySearchSite.device &&
      !otherNetwork &&
      state != null &&
      const {
        RealitySearchPhase.cancelled,
        RealitySearchPhase.failed,
        RealitySearchPhase.networkChanged,
      }.contains(state!.phase);

  Future<void> _load() async {
    try {
      final saved = await store?.readSetting(_paceKey);
      rememberedPace ??= RealitySearchPace.values.asNameMap()[saved];
      final where = await store?.readSetting(_siteKey);
      rememberedSite ??= RealitySearchSite.values.asNameMap()[where];
    } catch (_) {
      // Unreadable: the pace is asked for, as before it was remembered.
    }
    _notify();
    try {
      final raw = await store?.readSetting(_key);
      if (raw == null) return;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final checkpoint = json['checkpoint'] as Map<String, dynamic>;
      final saved = checkpoint['plan'] as Map<String, dynamic>;
      final plan = RealitySearchPlan.explicit(
        (saved['addresses'] as List).cast<String>(),
        server: saved['server'] as String,
        port: saved['port'] as int,
        limit: RealitySearchPlan.hardLimit,
      );
      final restored = RealitySearchState.fromJson(checkpoint, plan);
      probedAt ??= DateTime.tryParse('${json['probedAt']}');
      restored
        ..phase = RealitySearchPhase.values.byName(json['phase'] as String)
        ..code = json['code'] as String;
      final savedSite =
          RealitySearchSite.values.asNameMap()[json['site']] ??
          RealitySearchSite.device;
      final savedRemote = json['remote'];
      // The server goes on with its search while the app is closed: it is
      // followed again. One from this device was stopped by the closing.
      final attach =
          !restored.finished &&
          savedSite == RealitySearchSite.server &&
          savedRemote is String &&
          serverSearch != null;
      if (!restored.finished && !attach) {
        restored.phase = RealitySearchPhase.cancelled;
      }
      if (state != null) return;
      state = restored;
      site = savedSite;
      remoteId = savedRemote is String ? savedRemote : null;
      pace =
          RealitySearchPace.values.asNameMap()[json['pace']] ??
          RealitySearchPace.gentle;
      _notify();
      if (attach) unawaited(_run(plan, null, attach: true));
    } catch (_) {
      // A damaged or older entry is ignored; a new search replaces it.
    }
  }

  /// Marks saved results that were observed on another device network.
  Future<void> checkNetwork() async {
    final saved = state;
    if (saved == null || running) return;
    if (saved.networkIdentity == realityServerNetwork) {
      otherNetwork = false;
      _notify();
      return;
    }
    try {
      final now = await search.network();
      otherNetwork = now.identity != saved.networkIdentity;
    } catch (_) {
      otherNetwork = false;
    }
    _notify();
  }

  Future<void> start(
    RealitySearchPlan plan, {
    RealitySearchPace pace = RealitySearchPace.gentle,
    RealitySearchSite site = RealitySearchSite.server,
  }) async {
    if (running) return;
    this.pace = pace;
    this.site = serverSearch == null ? RealitySearchSite.device : site;
    await _run(plan, null);
  }

  /// Remembers [site] for new searches, or asks again when it is null.
  Future<void> rememberSite(RealitySearchSite? site) async {
    rememberedSite = site;
    _notify();
    try {
      await store?.writeSetting(_siteKey, site?.name ?? 'ask');
    } catch (_) {
      storeFailed = true;
      _notify();
    }
  }

  /// Remembers [pace] for new searches, or asks again when it is null.
  Future<void> rememberPace(RealitySearchPace? pace) async {
    rememberedPace = pace;
    _notify();
    try {
      await store?.writeSetting(_paceKey, pace?.name ?? 'ask');
    } catch (_) {
      storeFailed = true;
      _notify();
    }
  }

  Future<void> resume() async {
    final saved = state;
    if (!resumable || saved == null) return;
    await _run(saved.plan, saved.toJson());
  }

  Future<void> _run(
    RealitySearchPlan plan,
    Map<String, dynamic>? checkpoint, {
    bool attach = false,
  }) async {
    if (running) return;
    running = true;
    otherNetwork = false;
    _finalistsHeld = false;
    _stopping = false;
    final token = _token = CancellationToken();
    _notify();
    void update(RealitySearchState s) {
      if (site == RealitySearchSite.device && s.processed > 0 && !s.finished) {
        probedAt = clock();
        onProbes?.call();
      }
      state = s;
      _save(s);
      _notify();
    }

    try {
      final server = serverSearch;
      final RealitySearchState result;
      if (site == RealitySearchSite.server && server != null) {
        final id = attach ? remoteId! : server.newId();
        remoteId = id;
        if (!attach) {
          // Saved before the start, so a closed app finds the search again.
          update(
            RealitySearchState(plan, realityServerNetwork, clock())
              ..total = plan.addresses.length,
          );
        }
        result = await server.run(
          id,
          plan,
          token,
          update,
          attach: attach,
          pace: pace,
          last: state,
        );
        if (_stopping) {
          result
            ..phase = RealitySearchPhase.cancelled
            ..code = 'cancelled';
        }
      } else {
        result = await search.run(
          plan,
          token,
          update,
          checkpoint: checkpoint,
          pace: pace,
        );
      }
      state = result;
      _save(result);
    } catch (_) {
      // A checkpoint that no longer matches starts nothing; offer a new run.
      state = RealitySearchState(plan, '', clock())
        ..phase = RealitySearchPhase.failed
        ..code = 'search_checkpoint';
    } finally {
      running = false;
      _token = null;
      _notify();
    }
    if (state?.phase == RealitySearchPhase.done && !_finalistsHeld) {
      await checkFinalists();
    }
  }

  /// The best suitable pairs not yet checked by the server, one at a time.
  /// [cancelFinalists] ends the queue after the check in flight.
  Future<void> checkFinalists({int top = 3}) async {
    final queue = _finalists;
    for (final c in recommended.take(top).toList()) {
      if (_disposed || running || serverUnavailable || queue != _finalists) {
        return;
      }
      if (state?.serverChecks[c.target.key] == null) {
        await _checkOnServer(c, queue);
      }
    }
  }

  /// Ends the automatic finalist checks: a chosen target is checked by the
  /// form, and saving it must not race the next one for the runner
  /// (RU 2026-12-01: a VLESS inbound saved during them was never sent). A
  /// check in flight finishes; its answer is kept, but an empty one no
  /// longer marks the server unavailable.
  void cancelFinalists() {
    _finalists++;
    _finalistsHeld = true;
  }

  /// The page is open again: a search that ends while it is open checks
  /// its finalists, as one started there does.
  void allowFinalists() => _finalistsHeld = false;

  Future<void> checkOnServer(RealityCandidate candidate) =>
      _checkOnServer(candidate, null);

  Future<void> _checkOnServer(RealityCandidate candidate, int? queue) async {
    final check = checkFromServer, s = state, key = candidate.target.key;
    if (check == null || s == null || running || checking.contains(key)) {
      return;
    }
    checking.add(key);
    _notify();
    Map<String, dynamic>? answer;
    try {
      final choice = realityChoice(candidate);
      answer = await check(choice.target, choice.sni);
    } catch (_) {
      answer = null;
    }
    checking.remove(key);
    if (_disposed || state != s) return;
    // A cancelled queue's check found the runner taken by the form's own
    // check or the save: that says nothing about the server.
    if (answer != null || queue == null || queue == _finalists) {
      serverUnavailable = answer == null;
    }
    if (answer != null) {
      final ms = answer['latencyMs'];
      s.serverChecks[key] = RealityServerCheck(
        feasible: answer['feasible'] == true,
        at: clock(),
        latency: ms is int && ms >= 0 && ms <= 60000
            ? Duration(milliseconds: ms)
            : null,
      );
      _save(s);
    }
    _notify();
  }

  /// Stops the search; a server search is cancelled on the server too.
  void stop() {
    final id = remoteId;
    if (running && site == RealitySearchSite.server && id != null) {
      _stopping = true;
      unawaited(serverSearch?.server.cancel(id));
    }
    _token?.cancel();
  }

  void _save(RealitySearchState s) {
    final encoded = jsonEncode({
      'version': 1,
      'phase': s.phase.name,
      'code': s.code,
      'pace': pace.name,
      'site': site.name,
      'remote': ?remoteId,
      if (probedAt != null) 'probedAt': probedAt!.toUtc().toIso8601String(),
      'checkpoint': s.toJson(),
    });
    _writes = _writes.then((_) async {
      try {
        await store?.writeSetting(_key, encoded);
      } catch (_) {
        storeFailed = true;
        _notify();
      }
    });
  }

  /// Failures that a provider's limit does not explain: the server answered
  /// as REALITY or TLS does to wrong keys, SNI or target.
  static const _definiteFailures = {'reality_auth', 'certificate'};

  /// The window of a likely limit is open for this server from the network
  /// of [result] (a series of checks on any port of the server, or a failure
  /// like a limit), so a failure now proves nothing about the pair.
  bool _inLimitWindow(ConnectionCheck result) =>
      !_definiteFailures.contains(result.traffic?.failure) &&
      log?.windowUntil(serverId, result.networkIdentity) != null;

  /// Runs only on request: it adds and removes an inbound on the server,
  /// on the port of [inbound] when it names one and the port is free there
  /// (or lent by that inbound), otherwise on a high one. Closing its details
  /// does not stop it; [cancelConnection] does. Not before [nextCheckAt].
  Future<void> checkWithMihomo(
    RealityCandidate candidate, {
    RealityCheckInbound? inbound,
  }) async {
    final port = inbound?.port;
    final check = checkConnection, s = state, key = candidate.target.key;
    if (check == null ||
        s == null ||
        running ||
        connecting.isNotEmpty ||
        checking.contains(key) ||
        nextCheckAt != null) {
      return;
    }
    final token = _connectTokens[key] = CancellationToken();
    connecting[key] = 0;
    outcomes.remove(key);
    _notify();
    ConnectionCheck? result;
    DateTime? trafficStarted, trafficEnded;
    int? probedPort;
    try {
      result = await check(realityChoice(candidate), token, (stage, [probed]) {
        if (stage == 1) {
          trafficStarted = clock();
          probedPort = probed;
        }
        if (stage == 2) trafficEnded = clock();
        if (connecting.containsKey(key)) {
          connecting[key] = stage;
          _notify();
        }
      }, inbound);
    } catch (_) {
      result = null;
    }
    connecting.remove(key);
    cancelling.remove(key);
    _connectTokens.remove(key);
    if (_disposed || state != s) return;
    final outcome = switch (result) {
      null => RealityConnectOutcome.unknown,
      _ when result.code == 'cleanup_pending' =>
        RealityConnectOutcome.cleanupPending,
      _
          when token.isCancelled ||
              result.status == ConnectionCheckStatus.cancelled =>
        RealityConnectOutcome.cancelled,
      // TCP and the transfer went through: the pair works; UDP that the
      // server's network does not let out is no reason to reject it.
      _
          when result.status == ConnectionCheckStatus.working ||
              result.onlyUdpFailed =>
        RealityConnectOutcome.works,
      _
          when result.status == ConnectionCheckStatus.failed &&
              (cooldownUntil != null ||
                  result.looksLimited ||
                  _inLimitWindow(result)) =>
        RealityConnectOutcome.blocked,
      _ when result.status == ConnectionCheckStatus.failed =>
        RealityConnectOutcome.fails,
      _ => RealityConnectOutcome.unknown,
    };
    outcomes[key] = outcome;
    if (result != null &&
        outcome != RealityConnectOutcome.cancelled &&
        outcome != RealityConnectOutcome.cleanupPending) {
      final started = trafficStarted, ended = trafficEnded;
      s.mihomoChecks[key] = RealityMihomoCheck(
        status: switch (outcome) {
          RealityConnectOutcome.works => RealityMihomoStatus.working,
          RealityConnectOutcome.fails => RealityMihomoStatus.failed,
          _ => RealityMihomoStatus.inconclusive,
        },
        code: outcome == RealityConnectOutcome.blocked
            ? realityCooldownCode
            : RegExp(r'^[a-z_]{1,40}$').hasMatch(result.code)
            ? result.code
            : 'failed',
        at: clock(),
        networkIdentity: result.networkIdentity,
        duration: started != null && ended != null
            ? ended.difference(started)
            : null,
        step: result.failedStep,
        failure:
            result.status != ConnectionCheckStatus.working &&
                RegExp(
                  r'^[a-z_]{1,40}$',
                ).hasMatch(result.traffic?.failure ?? '')
            ? result.traffic!.failure
            : '',
        port: _port(probedPort),
        formPort: _port(port),
      );
      _save(s);
    }
    finished = (
      key: key,
      sni: candidate.target.sni,
      outcome: outcome,
      serial: ++_serial,
    );
    _notify();
  }

  /// Stops the traffic; the temporary inbound is still removed.
  void cancelConnection(String key) {
    final token = _connectTokens[key];
    if (token == null || cancelling.contains(key)) return;
    cancelling.add(key);
    token.cancel();
    _notify();
  }

  /// Observations without secrets: one row per probed IP + SNI pair.
  String exportJson() => const JsonEncoder.withIndent('  ').convert({
    'startedAt': state?.startedAt.toUtc().toIso8601String(),
    'network': state?.network?.kind,
    'deviceVpn': state?.network?.vpn,
    'bypassedVpn': state?.network?.direct,
    'addresses': state?.plan.addresses.length,
    'server': state?.plan.server?.canonical,
    'candidates': [
      for (final c in candidates)
        {
          ...tlsProbeJson(c.confirmation),
          'level': c.level.name,
          'score': c.score,
          'serverFeasible': c.fromServer?.feasible,
          'serverMs': c.fromServer?.latency?.inMilliseconds,
          'connection': c.fromMihomo?.status.name,
          'reasons': [for (final r in c.reasons) r.name],
        },
    ],
  });

  String exportCsv() {
    String cell(Object? v) {
      final text = '${v ?? ''}';
      // Certificate fields are untrusted: quote, and keep spreadsheets from
      // reading them as formulas.
      final safe = RegExp(r'^[=+\-@]').hasMatch(text) ? "'$text" : text;
      return '"${safe.replaceAll('"', '""')}"';
    }

    final rows = [
      [
        'ip',
        'port',
        'sni',
        'level',
        'score',
        'tls',
        'alpn',
        'group',
        'dns',
        'tls_ms',
        'server_ms',
        'issuer',
        'not_after',
        'reasons',
      ],
      for (final c in candidates)
        [
          c.target.ip.canonical,
          c.target.port,
          c.target.sni,
          c.level.name,
          c.score,
          c.confirmation.version,
          c.confirmation.alpn,
          c.confirmation.group,
          c.confirmation.dns.name,
          c.confirmation.tls.inMilliseconds,
          c.fromServer?.latency?.inMilliseconds,
          c.confirmation.certificate?.issuer,
          c.confirmation.certificate?.notAfter.toUtc().toIso8601String(),
          c.reasons.map((r) => r.name).join(' '),
        ],
    ];
    return '${rows.map((r) => r.map(cell).join(',')).join('\r\n')}\r\n';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _token?.cancel();
    for (final token in _connectTokens.values) {
      token.cancel();
    }
    super.dispose();
  }
}
