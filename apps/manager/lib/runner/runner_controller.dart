import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

export 'runner_call.dart';
export 'ssh_guard_controller.dart';

import 'device_upgrade_checks.dart';
import 'runner_call.dart';
import 'ssh_guard_controller.dart';
import 'update_check_schedule.dart';

/// One controller per server. Connection setup prepares the runner; polling
/// observes jobs. Persist each job request before submitting it.
/// The one way to change the Xray core (UI-45): the safe transaction of the
/// server's `XrayUpgradeView`. Connections are compared before and after the
/// switch and the app must still work with 3x-ui; otherwise the server keeps
/// or restores the current core.
class XrayVersionChoice {
  const XrayVersionChoice({
    required this.install,
    required this.update,
    required this.ready,
    required this.previous,
    this.runningPhase = _idle,
    this.stoppable = _never,
    this.cancel = _nothing,
  });
  static String? _idle() => null;
  static bool _never() => false;
  static void _nothing() {}

  /// Installs a release asset (`ComponentReleaseSource.resolveAsset`).
  final Future<void> Function(Map<String, Object?> asset) install;

  /// Updates to [version], the release the caller shows as the update; the
  /// core only moves forward.
  final Future<void> Function(String version) update;

  /// Whether a transaction can start now (connection checks are available).
  final bool Function() ready;

  /// The version that ran before the last committed core change.
  final String? Function() previous;

  /// Phase of the transaction in progress (`baseline`, `replacing`…), null
  /// when none runs; the 3x-ui / Xray card draws it.
  final String? Function() runningPhase;

  /// Whether this device drives the run, so Stop can abort it.
  final bool Function() stoppable;

  /// Aborts the run; the server rolls the core back.
  final void Function() cancel;
}

class RunnerController extends ChangeNotifier {
  RunnerController({
    required this.serverId,
    required this.transport,
    required this.identity,
    required this.password,
    required this.accessFailure,
    this.store,
    this.software,
    this.refreshSoftware,
    this.connectForAction,
  }) {
    sshGuard = SshGuardController(
      transport: transport,
      identity: identity,
      password: password,
      ready: () => installed,
      accessFailure: accessFailure,
    )..addListener(_notify);
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!pollingPaused &&
          !busy &&
          !backgroundBusy &&
          transport() != null &&
          (error == null || watchesUpgrade) &&
          hasUnfinishedJob) {
        unawaited(pollActiveJob());
      }
    });
  }
  final String serverId;
  final Future<bool> Function()? connectForAction;

  /// The fail2ban guard the runner keeps in the background; not a job, so
  /// it never touches [canRequestAction] or [hasUnfinishedJob].
  late final SshGuardController sshGuard;

  /// An edit of this server's panel inbounds succeeded: a client exit of
  /// another server issued from one of them may need the new link.
  void Function()? onInboundsChanged;
  Completer<void>? _idle;
  bool actionPending = false;

  bool get canRequestAction =>
      !busy &&
      !actionPending &&
      pending == null &&
      (!connected ||
          !jobs.any(
            (job) =>
                !job.terminal &&
                job.kind != 'apt_update' &&
                job.kind != 'apt_upgrade',
          ));

  Future<void> waitUntilIdle() async {
    while (_idle != null && !_disposed) {
      await _idle!.future;
    }
  }

  /// Explicit UI actions reconnect, then reuse the normal trust and sudo checks.
  Future<bool> ensureReady() async {
    if (_disposed) return false;
    if (!connected && await connectForAction?.call() != true) return false;
    await waitUntilIdle();
    if (!connected || _disposed) return false;
    if (!installed ||
        !alive ||
        error != null ||
        installation?.upgradable == true ||
        (bundledRelease != null && installation?.release != bundledRelease)) {
      await refresh(prepare: true);
    }
    return connected && installed && alive && error == null;
  }

  /// [ensureReady] for VLESS work, which also needs a verified 3x-ui panel.
  /// A dropped session clears the verification but keeps the access
  /// ([disconnected]); it is verified again here, otherwise VPN work refuses
  /// the unverified panel (RU 2026-12-01: an inbound saved after the SSH
  /// session dropped during the SNI search never left the phone). AmneziaWG,
  /// TrustTunnel and system actions use [ensureReady] and never log in to
  /// the panel. True when the runner is ready; the panel's own state is
  /// [panelVerifiedAt], [panelLoginRequired] and [panelIssue].
  Future<bool> ensurePanelReady() async {
    if (!await ensureReady()) return false;
    if ((panelAccess != null || _installedPanelId != null) &&
        panelVerifiedAt == null &&
        !panelLoginRequired) {
      await verifyPanel();
      // A refused or failed check is [panelIssue], not an unready runner;
      // only a connection lost during it is.
      return connected && error == null;
    }
    return true;
  }

  Future<void> requestAction(Future<void> Function() action) async {
    if (!canRequestAction) return;
    actionPending = true;
    _notify();
    try {
      if (await ensureReady()) await action();
    } finally {
      actionPending = false;
      _notify();
    }
  }

  /// Install/Update is consent; preflight and fingerprint checks stay internal.
  /// Installs confirmed while the server was busy, in confirmation order.
  /// The server runs one job at a time; dropping the request silently made
  /// a confirmed install look like it never happened.
  final queuedInstalls = <String>[];
  String? _installing;

  /// Pause before a queued install retries after the server said busy.
  @visibleForTesting
  Duration busyRetryDelay = const Duration(seconds: 10);

  /// A confirmed install of [component] is not finished: it waits its turn,
  /// is being sent, or its server job runs. Read from the journal, so it
  /// holds after leaving the server page and after a restart.
  bool installing(String component) {
    if (queuedInstalls.contains(component) || _installing == component) {
      return true;
    }
    final kind = selected?.terminal == false
        ? selected!.kind
        : pending?.json['kind'];
    return component == 'panel'
        ? kind == 'panel_install'
        : componentKinds.contains(kind) && activeComponent == component;
  }

  /// The install of [component] succeeded and its job is still the shown
  /// one: until the server's software is read again, the inventory may not
  /// list the component yet.
  bool installSucceeded(String component) =>
      component != 'panel' &&
      selected?.kind == 'component_install' &&
      selected?.status == 'succeeded' &&
      activeComponent == component;

  Future<void> installOrUpdate(String component) async {
    // A repeated confirmation of the same install is not a second install.
    if (installing(component)) return;
    queuedInstalls.add(component);
    _notify();
    try {
      final deadline = DateTime.now().add(const Duration(hours: 1));
      while (!_disposed && DateTime.now().isBefore(deadline)) {
        await _turn(component, deadline);
        // Resuming after the wait is a later microtask: the controller may
        // have become busy again (a refresh or poll). Starting is checked in
        // the same synchronous step as the start itself.
        if (_disposed ||
            !canRequestAction ||
            queuedInstalls.first != component) {
          continue;
        }
        final before = selected?.id;
        // Marked as installing before it leaves the queue: listeners never
        // see the gap while the plan is read and the job is sent over SSH.
        _installing = component;
        try {
          queuedInstalls.remove(component);
          responseCode = null;
          // The outcome of an earlier checked update is not this one's.
          if (!upgradeChecking) dismissUpgradeChecks();
          _notify();
          await requestAction(() => _installNow(component));
        } finally {
          _installing = null;
        }
        // Done only when a job really went to the server or the server gave
        // a reason the person sees (plan refused, error). The server runs one
        // job at a time, including jobs this controller does not track (the
        // app's own VPN sync, another device): "busy" or a silent stop
        // because such a job appeared admits no effect, so wait and retry.
        final submitted = selected != null && selected!.id != before;
        // A checked update that ended before or after its job (a failed
        // check, a rollback) shows its own outcome: never tried again here.
        final refused =
            error != null ||
            upgradeCheckPhase != null ||
            (component == 'panel'
                ? panelPlan?.canApply == false
                : componentPlan?.component == component &&
                      componentPlan?.canApply == false) ||
            (responseCode != null &&
                responseCode != 'ok' &&
                responseCode != 'busy');
        if (_disposed) return;
        if (submitted || refused) {
          // Sent: the job keeps [installing] true. Refused: the person sees
          // why, and the install is no longer in progress.
          _notify();
          return;
        }
        queuedInstalls.insert(0, component);
        _notify();
        await Future<void>.delayed(busyRetryDelay);
      }
    } finally {
      if (queuedInstalls.remove(component)) _notify();
    }
  }

  /// Completes when [component] heads the queue and the server is free, or
  /// at [deadline]. Job status arrives by polling; a timer also looks, so a
  /// missed notification cannot strand the queue.
  Future<void> _turn(String component, DateTime deadline) async {
    final turn = Completer<void>();
    void check() {
      if (_disposed ||
          !DateTime.now().isBefore(deadline) ||
          (canRequestAction && queuedInstalls.first == component)) {
        if (!turn.isCompleted) turn.complete();
      }
    }

    addListener(check);
    final ticker = Timer.periodic(const Duration(seconds: 2), (_) => check());
    try {
      check();
      await turn.future;
    } finally {
      ticker.cancel();
      removeListener(check);
    }
  }

  Future<void> _installNow(String component) async {
    if (component == 'panel') {
      if (panelDetected) {
        await preparePanelUpdate();
        await applyPanelUpdate();
      } else {
        await openPanelPlan();
        await applyPanel();
      }
    } else {
      await installComponent(component);
    }
  }

  final void Function()? refreshSoftware;

  /// Registered while the server's `XrayUpgradeView` is mounted.
  XrayVersionChoice? xrayVersionChoice;

  /// Bumped when the transaction of [xrayVersionChoice] changes, so the
  /// 3x-ui / Xray software card redraws its progress.
  final xrayRevision = ValueNotifier<int>(0);

  /// The device's connection checks around a 3x-ui, TrustTunnel or
  /// AmneziaWG upgrade; registered while the server's page is open
  /// (`ServerDetailView`), which has the VPN side they need.
  DeviceUpgradeChecks Function(CancellationToken token, VoidCallback changed)?
  deviceChecks;

  /// The connections compared around the last checked component upgrade
  /// and its stage: `baseline`, `upgrading`, `comparison`, `committed`,
  /// `rolling_back`, `rolled_back` or `failed` (with [upgradeCheckCode]).
  final upgradeChecks = <UpgradeComparison>[];
  String? upgradeCheckPhase;
  String upgradeCheckCode = '';
  CancellationToken? _upgradeCheckToken;

  /// Stops a checked upgrade: before the switch nothing changes, after it
  /// the server rolls back.
  void cancelUpgradeChecks() => _upgradeCheckToken?.cancel();

  /// A checked upgrade runs (its card shows progress and Stop).
  bool get upgradeChecking => _upgradeCheckToken != null;

  /// Closes the outcome of a finished checked upgrade.
  void dismissUpgradeChecks() {
    if (upgradeChecking) return;
    upgradeCheckPhase = null;
    upgradeCheckCode = '';
    upgradeChecks.clear();
    _notify();
  }

  bool _softwareRefreshPending = false;

  /// A certificate job finished: the certificate list is read again once the
  /// current request ends (an added, changed or deleted certificate shows).
  bool _certificatesRefreshPending = false;
  final ServerSoftwareInventory? Function()? software;
  final RunnerTransport? Function() transport;
  final String? Function() identity;
  final String? Function() password;
  final void Function(SshIssue) accessFailure;
  final RunnerJournalStore? store;
  Timer? _timer;
  CancellationToken? _token;
  bool _disposed = false;
  bool _loaded = false;
  String? _identity;
  String? _journalSource;
  String? _deviceId;
  ServerOperation? operation;
  bool get observesOperation =>
      operation != null && operation!.executorDeviceId != _deviceId;
  bool busy = false;
  bool backgroundBusy = false;
  bool pollingPaused = false;
  bool alive = false;
  bool connectionLost = false;
  RunnerIssue? error;
  String? responseCode;
  RunnerInstallation? installation;
  RunnerInstallation? installPlan;
  RunnerInstallation? panelRunnerPlan;
  PanelPlan? panelPlan;
  PanelUpdatePlan? panelUpdatePlan;
  bool panelLoginRequired = false;
  ComponentPlan? componentPlan;

  /// JSON of the upstream release chosen for [componentPlan] ('' = pinned).
  String componentChoice = '';
  Map<String, dynamic>? componentUpgradePlan;
  RunnerInstallation? componentRunnerPlan;
  String? activeComponent;

  /// Version the last component or 3x-ui job started on this device moves
  /// to: the title of its progress card. Not stored; null after a restart.
  String? componentTarget, panelTarget;

  Map<String, dynamic>? egress;

  /// Public relay state of this server: `{inbounds: [{panelId, inboundId,
  /// tag, stale}], observedHash}`. The service link is read on request and
  /// never kept here or in the journal.
  Map<String, dynamic>? relay;

  /// The code of the last failed `relay_state`; [relay] keeps the last known
  /// state then.
  String? relayStateIssue;

  /// Relay inbounds of the connected panel.
  List<Map<String, dynamic>> get relayInbounds => [
    for (final entry in relay?['inbounds'] as List? ?? const [])
      if (entry is Map && entry['panelId'] == panelAccess?.id)
        Map<String, dynamic>.from(entry),
  ];
  Map<String, dynamic>? relayEntry(int inboundId) =>
      relayInbounds.where((e) => e['inboundId'] == inboundId).firstOrNull;
  Map<String, dynamic>? panelDiscovery;
  PanelAccess? panelAccess;
  ComponentPresence presence(VpnComponent component) =>
      software
          ?.call()
          ?.components
          .where((c) => c.component == component)
          .firstOrNull
          ?.presence ??
      ComponentPresence.unknown;
  bool get panelDetected =>
      panelAccess != null ||
      panels.isNotEmpty ||
      presence(VpnComponent.panel) == ComponentPresence.detected;
  List<Map<String, dynamic>> get panels =>
      (panelDiscovery?['panels'] as List? ?? [])
          .map((p) => Map<String, dynamic>.from(p as Map))
          .toList();
  DateTime? panelVerifiedAt;

  /// Why the last panel verification failed (`panel_auth_failed`,
  /// `panel_login_limited`, `panel_unreachable`, `panel_not_ready`); null
  /// after a success, before any check and after the session ends.
  String? panelIssue;
  bool choosingPanel = false;
  bool panelSelected = false;
  String? resumePlan;
  int? panelPort = 0;

  /// The last read Ubuntu upgrade plan (`{packages, fingerprint,
  /// rebootRequired}`), read at [aptCheckedAt]: the card's status. Kept in
  /// the journal, so it survives leaving the page and a restart; preparing
  /// other software does not clear it.
  Map<String, dynamic>? aptPlan;
  DateTime? aptCheckedAt;
  DateTime? _aptAttemptedAt;
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  /// A connection reads the plan again when it is older than this;
  /// read-only, without refreshing the package lists (no job).
  static const aptSchedule = UpdateCheckSchedule();

  /// Update with a plan older than this reads it again first: the runner
  /// refuses a fingerprint the package state has moved on from.
  static const aptPlanFresh = Duration(minutes: 2);
  bool choosingAptUpdate = false;
  bool _systemUpdate = false;

  /// The system update installs the refreshed package set at once; without
  /// it (Check), the plan is only shown.
  bool _systemUpgrade = true;
  bool _applySystemUpgrade = false;

  /// The finished job this device closed, as of its event [_dismissedAt].
  /// Kept in the local journal only, so a closed failure does not come back
  /// with the next refresh or start; a resumed job's new events show again.
  String? dismissedJobId;
  int? _dismissedAt;
  bool isDismissed(RunnerJob job) =>
      dismissedJobId == job.id &&
      (_dismissedAt == null || job.sequence <= _dismissedAt!);
  void _dismiss(RunnerJob job) {
    dismissedJobId = job.id;
    _dismissedAt = job.sequence;
  }

  List<RunnerJob> jobs = [];
  RunnerJob? selected;

  /// The selected job when it ended in a failure that was not closed here.
  RunnerJob? get failedJob {
    final job = selected;
    return job != null &&
            const {
              'failed',
              'partially_applied',
              'needs_attention',
            }.contains(job.status) &&
            !isDismissed(job)
        ? job
        : null;
  }

  RunnerRequest? pending;
  bool get hasUnfinishedJob =>
      pending != null ||
      selected?.terminal == false ||
      jobs.any((job) => !job.terminal) ||
      watchesUpgrade;

  /// A component upgrade that succeeded but is not settled yet: the server
  /// waits for this device's confirmation and rolls back on its own when
  /// none arrives. The job stays watched (and the confirmation retried)
  /// until it is confirmed or rolled back, at most [upgradeWatchLimit].
  String? _upgradeWatchId;
  DateTime? _upgradeWatchUntil;
  String? _upgradeConfirmedId;
  @visibleForTesting
  Duration upgradeWatchLimit = const Duration(minutes: 15);
  bool get watchesUpgrade =>
      _upgradeWatchId != null && DateTime.now().isBefore(_upgradeWatchUntil!);
  int cursor = 0;
  bool eventsTruncated = false;
  bool get connected => transport() != null;
  String? get bundledRelease => transport()?.bundledRelease;
  bool get installed =>
      installation?.state == 'installed' &&
      installation?.release == transport()?.bundledRelease;
  bool get canStart =>
      installed &&
      alive &&
      !busy &&
      pending == null &&
      !jobs.any((j) => !j.terminal);

  void _notify() {
    _completeSettled();
    if (!_disposed) notifyListeners();
  }

  Future<void> restoreLocal() async {
    if (_disposed || identity() == null) return;
    try {
      await _load();
    } catch (_) {
      error = RunnerIssue.storage;
    }
    _notify();
  }

  bool _pendingConnectionReady = false;

  void connectionReady() {
    if (_disposed || transport() == null) return;
    if (busy) {
      _pendingConnectionReady = true;
      return;
    }
    _pendingConnectionReady = false;
    if (error == RunnerIssue.unavailable) error = null;
    unawaited(
      refresh(prepare: true).then((_) {
        unawaited(sshGuard.refresh());
        return _autoCheckApt();
      }),
    );
  }

  /// Ubuntu packages are checked on their own like the other components: on
  /// a connection, at most every [UpdateCheckSchedule.interval], by the
  /// read-only `apt_plan` on the current package lists. A failure keeps the
  /// last status and shows nothing; Check still refreshes the lists.
  Future<void> _autoCheckApt() async {
    if (_disposed ||
        store == null ||
        !canStart ||
        backgroundBusy ||
        error != null ||
        choosingAptUpdate ||
        _systemUpdate) {
      return;
    }
    final now = clock();
    if (!aptSchedule.due(
      now,
      checkedAt: aptCheckedAt,
      attemptedAt: _aptAttemptedAt,
    )) {
      return;
    }
    _aptAttemptedAt = now;
    await _run((remote, token) async {
      try {
        final plan = await _readAptPlan(remote, token);
        token.check();
        _takeAptPlan(plan);
        await _save();
      } catch (_) {
        responseCode = null;
      }
    }, background: true);
  }

  /// The current upgrade plan; refusals map to the runner issues.
  Future<Map<String, dynamic>> _readAptPlan(
    RunnerTransport remote,
    CancellationToken token,
  ) async {
    final response = await remote.request(
      RunnerRequest.aptPlan(),
      token,
      sudoPassword: password(),
    );
    token.check();
    responseCode = response.code;
    if (response.code != 'ok' || response.aptPlan == null) {
      if (response.code == 'apt_conflict' || response.code == 'conflict') {
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      if (response.code == 'apt_prerequisites') {
        throw const RunnerFailure(RunnerIssue.prerequisites);
      }
      throw const RunnerFailure(RunnerIssue.invalidResponse);
    }
    return response.aptPlan!;
  }

  void _takeAptPlan(Map<String, dynamic> plan) {
    aptPlan = plan;
    aptCheckedAt = clock();
  }

  /// A stored plan, or null when it is not one (an old or damaged record
  /// only loses the status).
  static Map<String, dynamic>? _storedAptPlan(Object? value) {
    if (value
        case {
          'packages': final List packages,
          'fingerprint': final String fingerprint,
        }
        when packages.every(
          (p) => p is Map && p['name'] is String && p['version'] is String,
        )) {
      return {
        'packages': [
          for (final p in packages) Map<String, dynamic>.from(p as Map),
        ],
        'fingerprint': fingerprint,
        'rebootRequired': (value as Map)['rebootRequired'] == true,
      };
    }
    return null;
  }

  /// A saved panel access, or null when this version no longer accepts it
  /// (a backup of the app before its rename keeps the old managed login).
  /// It is only a copy of what the runner reports: the next panel discovery
  /// reads it again, so an old record must not stop every runner action.
  static PanelAccess? _storedPanelAccess(Map value) {
    try {
      return PanelAccess.fromJson(Map<String, dynamic>.from(value));
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  void disconnected() {
    if (busy && installPlan != null) error = RunnerIssue.installFailed;
    _token?.cancel();
    _token = null;
    busy = false;
    backgroundBusy = false;
    installPlan = null;
    panelPlan = null;
    panelUpdatePlan = null;
    componentPlan = null;
    componentRunnerPlan = null;
    panelRunnerPlan = null;
    choosingPanel = false;
    resumePlan = null;
    panelVerifiedAt = null;
    panelIssue = null;
    choosingAptUpdate = false;
    connectionLost = hasUnfinishedJob;
    sshGuard.disconnected();
    _notify();
  }

  Future<void> _load() async {
    final current = identity();
    if (current == null) throw const RunnerFailure(RunnerIssue.unavailable);
    if (_loaded && current == _identity) return;
    if (_loaded && current != _identity) {
      resumePlan = null;
      panelPlan = null;
      panelUpdatePlan = null;
      componentPlan = null;
      componentRunnerPlan = null;
      panelRunnerPlan = null;
      installPlan = null;
      choosingPanel = false;
      panelSelected = false;
    }
    _deviceId = store is WorkspaceIdentityStore
        ? (await (store as WorkspaceIdentityStore).readWorkspaceIdentity())
              .deviceId
        : null;
    final raw = await store?.readRunnerJournal(serverId);
    final keepCertificateInventory =
        current == _identity &&
        ttCertificates != null &&
        jsonEncode(ttCertificates) != jsonEncode(_savedTtCertificates);
    operation = null;
    selected = null;
    dismissedJobId = null;
    _dismissedAt = null;
    jobs = [];
    pending = null;
    cursor = 0;
    installation = null;
    panelAccess = null;
    panelDiscovery = null;
    egress = null;
    relay = null;
    relayStateIssue = null;
    panelVerifiedAt = null;
    panelIssue = null;
    activeComponent = null;
    aptPlan = null;
    aptCheckedAt = null;
    if (!keepCertificateInventory) ttCertificates = null;
    _identity = current;
    if (raw != null) {
      final json = decodeRunnerObject(raw);
      if (json['version'] != 1) throw const RunnerFailure(RunnerIssue.storage);
      if (json['identity'] == current) {
        if (json['activeComponent'] case final String comp) {
          activeComponent = comp;
        }
        if (json['operation'] case final Map metadata) {
          operation = ServerOperation.fromJson(metadata);
          operation!.validatePending(json['pending'] as Map?);
        }
        if (json['egress'] case final Map savedEgress) {
          egress = Map<String, dynamic>.from(savedEgress);
        }
        if (json['relay'] case final Map savedRelay) {
          relay = _publicRelay(savedRelay);
        }
        if (json['panelDiscovery'] case final Map discovery) {
          panelDiscovery = Map<String, dynamic>.from(discovery);
        }
        if (json['ttCertificates'] case final Map certificates
            when !keepCertificateInventory) {
          ttCertificates = Map<String, dynamic>.from(certificates);
        }
        if (json['apt'] case {
          'plan': final Object plan,
          'checkedAt': final String at,
        }) {
          aptCheckedAt = DateTime.tryParse(at);
          aptPlan = aptCheckedAt == null ? null : _storedAptPlan(plan);
          if (aptPlan == null) aptCheckedAt = null;
        }
        if (json['panelAccess'] case final Map access) {
          panelAccess = _storedPanelAccess(access);
          panelVerifiedAt = panelAccess == null
              ? null
              : DateTime.tryParse(json['panelVerifiedAt'] as String? ?? '');
        }
        if (json['selected'] case final Map job) {
          selected = RunnerJob.fromJson(Map<String, dynamic>.from(job));
        }
        if (json['dismissedJob'] case {
          'id': final String id,
          'sequence': final int sequence,
        }) {
          dismissedJobId = id;
          _dismissedAt = sequence;
        }
        if (json['pending'] case final Map request) {
          pending = RunnerRequest.fromJson(Map<String, Object?>.from(request));
          if (pending?.json['component'] case final String comp) {
            activeComponent ??= comp;
          } else if (pending?.json['kind'] == 'component_upgrade_apply') {
            try {
              final payload = jsonDecode(
                pending!.json['payload'] as String? ?? '{}',
              );
              if (payload['component'] case final String comp) {
                activeComponent ??= comp;
              }
            } catch (_) {}
          }
        }
        cursor = json['cursor'] as int;
        if (cursor < 0 || cursor > (selected?.sequence ?? 0)) {
          throw const RunnerFailure(RunnerIssue.storage);
        }
      }
    }
    _journalSource = raw;
    _loaded = true;
  }

  Future<void> _save({Map<String, dynamic>? certificateInventory}) async {
    if (store == null) throw const RunnerFailure(RunnerIssue.storage);
    final previous = _journalSource == null
        ? null
        : decodeRunnerObject(_journalSource!);
    // Only a newly approved ID establishes ownership here. Loading an old
    // pending request (including legacy records) grants no automatic authority.
    if (_deviceId != null &&
        pending != null &&
        pending!.id != operation?.operationId &&
        pending!.id != (previous?['pending'] as Map?)?['id']) {
      operation = ServerOperation(
        operationId: pending!.id!,
        executorDeviceId: _deviceId!,
        expectedRevision: pending!.json['fingerprint'] as String?,
      );
    }
    final certificates = certificateInventory ?? ttCertificates;
    final source = jsonEncode({
      'version': 1,
      'identity': _identity,
      'pending': observesOperation ? (previous?['pending']) : pending?.json,
      'selected': observesOperation
          ? (previous?['selected'])
          : selected?.toJson(),
      'cursor': observesOperation ? (previous?['cursor'] ?? 0) : cursor,
      if (operation != null) 'operation': operation!.toJson(),
      if (activeComponent != null) 'activeComponent': activeComponent,
      if (dismissedJobId != null)
        'dismissedJob': {'id': dismissedJobId, 'sequence': _dismissedAt},
      'egress': egress,
      'relay': relay,
      'panelDiscovery': panelDiscovery,
      'ttCertificates': ?certificates,
      'panelAccess': panelAccess?.toJson(),
      'panelVerifiedAt': panelVerifiedAt?.toUtc().toIso8601String(),
      if (aptPlan != null && aptCheckedAt != null)
        'apt': {
          'plan': aptPlan,
          'checkedAt': aptCheckedAt!.toUtc().toIso8601String(),
        },
    });
    if (store case final ConditionalRunnerJournalStore conditional) {
      await conditional.writeRunnerJournalIfUnchanged(
        serverId,
        source,
        expectedSource: _journalSource,
      );
    } else {
      await store!.writeRunnerJournal(serverId, source);
    }
    _journalSource = source;
  }

  Future<void> _checkCurrentOperation() async {
    if (store is ConditionalRunnerJournalStore &&
        await store!.readRunnerJournal(serverId) != _journalSource) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
  }

  Future<void> _claimOperation(RunnerRequest request) async {
    if (_deviceId != null) {
      operation = ServerOperation(
        operationId: request.id!,
        executorDeviceId: _deviceId!,
        expectedRevision: request.json['fingerprint'] as String?,
      );
    }
    await _save();
    await _checkCurrentOperation();
  }

  /// Stops waiting for the request in flight. The server may already have
  /// acted on it, so callers read the state again instead of assuming none.
  void cancelAction() => _token?.cancel();

  Future<void> _run(
    Future<void> Function(RunnerTransport, CancellationToken) action, {
    bool background = false,
  }) {
    final remote = transport();
    if (remote == null) return Future.value();
    return _exclusive(
      (token) => action(remote, token),
      background: background,
      reachesServer: true,
    );
  }

  /// Runs [action] alone against the journal: one runner operation at a
  /// time, with the journal loaded and failures mapped to [error]. A local
  /// action ([reachesServer] false) needs no connection.
  Future<void> _exclusive(
    Future<void> Function(CancellationToken) action, {
    bool background = false,
    bool reachesServer = false,
  }) async {
    if (busy || backgroundBusy || _disposed) return;
    if (background) {
      backgroundBusy = true;
    } else {
      busy = true;
    }
    final idle = Completer<void>();
    _idle = idle;
    error = null;
    responseCode = null;
    final token = CancellationToken();
    _token = token;
    _notify();
    try {
      await _load();
      token.check();
      await action(token);
      token.check();
      if (reachesServer) connectionLost = false;
    } on SshFailure catch (e) {
      if (!token.isCancelled && !_disposed) {
        accessFailure(e.issue);
        connectionLost = true;
        error = RunnerIssue.unavailable;
      }
    } on RunnerFailure catch (e) {
      if (!token.isCancelled && !_disposed) error = e.issue;
    } on SyncMergeFailure {
      if (!token.isCancelled && !_disposed) {
        error = RunnerIssue.conflict;
        responseCode = 'sync_conflict';
        _loaded = false;
      }
    } on VaultFailure {
      if (!token.isCancelled && !_disposed) error = RunnerIssue.storage;
    } catch (_) {
      if (!token.isCancelled && !_disposed) {
        error = (connectionLost || !connected)
            ? RunnerIssue.unavailable
            : RunnerIssue.invalidResponse;
      }
    } finally {
      if (_token == token) {
        if (background) {
          backgroundBusy = false;
        } else {
          busy = false;
        }
        _token = null;
      }
      if (_idle == idle) _idle = null;
      idle.complete();
      _notify();
      if (_pendingConnectionReady && !_disposed && transport() != null) {
        _pendingConnectionReady = false;
        connectionReady();
      }
      if (_softwareRefreshPending && !_disposed) {
        _softwareRefreshPending = false;
        refreshSoftware?.call();
      }
      if (_certificatesRefreshPending && !_disposed) {
        _certificatesRefreshPending = false;
        unawaited(ttRequest('tt_certificates', background: true));
      }
      if (_applySystemUpgrade && !_disposed) {
        _applySystemUpgrade = false;
        await applyApt();
      }
    }
  }

  Future<void> refresh({bool prepare = false}) async {
    // The background job poll runs every few seconds. An explicit refresh
    // waits for it instead of being dropped, so the button and
    // pull-to-refresh always do something.
    if (backgroundBusy && !busy) await waitUntilIdle();
    return _refresh(prepare);
  }

  Future<void> _refresh(bool prepare) => _run((remote, token) async {
    installation = await remote.inspect(token);
    token.check();
    if (installation!.state == 'conflict') {
      throw const RunnerFailure(RunnerIssue.conflict);
    }
    if (prepare &&
        installation!.supported &&
        (installation!.release == null ||
            installation!.upgradable ||
            installation!.release == remote.bundledRelease) &&
        (!installed ||
            installation!.active == false ||
            installation!.upgradable)) {
      installation = await remote.install(
        installation!,
        token,
        sudoPassword: password(),
      );
      token.check();
    }
    if (installation!.release != null &&
        installation!.release != remote.bundledRelease) {
      if (installation!.upgradable) return;
      throw const RunnerFailure(RunnerIssue.incompatible);
    }
    if (installation!.state != 'installed') return;
    final list = await remote.request(
      RunnerRequest.list(),
      token,
      sudoPassword: password(),
    );
    token.check();
    responseCode = list.code;
    alive = list.alive;
    jobs = list.jobs;
    final id =
        pending?.id ??
        jobs.where((j) => !j.terminal).firstOrNull?.id ??
        // A closed job gives way to the newest one (the list is newest first).
        switch (selected) {
          final job? when !isDismissed(job) => job.id,
          _ => null,
        } ??
        jobs.firstOrNull?.id;
    if (id != null) await _readJob(remote, token, id);
    if (prepare) await _discoverPanel(remote, token);
  });

  /// A live job already has a durable ID. Poll only its incremental status;
  /// explicit refresh and a new connection still inspect and list the runner.
  Future<void> pollActiveJob() => _run((remote, token) async {
    final id =
        pending?.id ??
        (selected?.terminal == false ? selected?.id : null) ??
        jobs.where((job) => !job.terminal).firstOrNull?.id ??
        (watchesUpgrade ? _upgradeWatchId : null);
    if (id != null) await _readJob(remote, token, id);
  }, background: true);

  /// The full event timeline of one job, for its details sheet: the list
  /// carries only each job's last event. Reading an old job is not acting
  /// on it, so [selected], [jobs], the cursor and the error state stay as
  /// they are. Null when offline, the runner forgot the job or the read
  /// failed.
  Future<RunnerJob?> readJobHistory(String id) async {
    final remote = transport();
    if (remote == null || _disposed) return null;
    try {
      final response = await remote.request(
        RunnerRequest.status(id, 0),
        CancellationToken(),
        sudoPassword: password(),
      );
      final job = response.jobs.firstOrNull;
      return response.code == 'ok' && job?.id == id ? job : null;
    } catch (_) {
      return null;
    }
  }

  /// A `tls_search_*` call of a server-side REALITY target search. It is a
  /// short read of the search's own files, so like [readJobHistory] it does
  /// not take the operation slot: the server page stays usable while the
  /// search is followed. Null when offline, the runner is not this release
  /// yet or the call failed; a refusal is answered as a failed search.
  Future<Map<String, dynamic>?> tlsSearch(
    String action,
    CancellationToken token, {
    String? id,
    Map<String, Object?>? payload,
  }) async {
    final remote = transport();
    if (remote == null || _disposed || !installed) return null;
    try {
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': action,
          'id': ?id,
          if (payload != null) 'payload': jsonEncode(payload),
        }),
        token,
        sudoPassword: password(),
      );
      return response.code == 'ok'
          ? response.tlsSearch
          : {'phase': 'failed', 'code': 'server_refused'};
    } catch (_) {
      return null;
    }
  }

  Future<bool> connectPanel(int port, String username, String password) async {
    var success = false;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': 'panel_connect',
          'payload': jsonEncode({
            'port': port,
            'username': username,
            'password': password,
          }),
        }),
        token,
        sudoPassword: this.password(),
      );
      token.check();
      responseCode = response.code;
      if (response.code != 'ok' || response.panelAccess == null) {
        throw const RunnerFailure(RunnerIssue.invalidResponse);
      }
      panelAccess = response.panelAccess;
      panelLoginRequired = false;
      panelVerifiedAt = DateTime.now();
      panelIssue = null;
      await _save();
      success = true;
    });
    return success;
  }

  Future<Map<String, dynamic>?> readInbound(int id) async {
    if (panelAccess == null) return null;
    Map<String, dynamic>? result;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': 'inbound_read',
          'id': panelAccess!.id,
          'payload': jsonEncode({'inboundId': id}),
        }),
        token,
        sudoPassword: password(),
      );
      token.check();
      responseCode = response.code;
      result = response.inboundSnapshot;
    });
    return result;
  }

  Future<Map<String, dynamic>?> planInbound(
    Map<String, Object?> payload,
  ) async {
    if (panelAccess == null || !canPlan) return null;
    Map<String, dynamic>? result;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': 'inbound_plan',
          'id': panelAccess!.id,
          'payload': jsonEncode(payload),
        }),
        token,
        sudoPassword: password(),
      );
      token.check();
      responseCode = response.code;
      result = response.inboundPlan;
    });
    return result;
  }

  Future<bool> applyInbound(
    Map<String, Object?> payload,
    String fingerprint, {
    bool remove = false,
  }) async {
    if (panelAccess == null || !canStart) return false;
    var success = false;
    await _run((remote, token) async {
      final id = List.generate(
        16,
        (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      pending = RunnerRequest.fromJson({
        'version': 1,
        'action': 'submit',
        'id': id,
        'kind': remove ? 'inbound_remove' : 'inbound_update',
        'count': 3,
        'interval': 1,
        'payload': jsonEncode({...payload, 'panelId': panelAccess!.id}),
        'fingerprint': fingerprint,
      });
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      await _submit(remote, token);
      success = responseCode == 'ok';
    });
    return success;
  }

  Future<void> setInboundEnabled(int id, bool enabled) =>
      requestAction(() async {
        final snapshot = await readInbound(id);
        if (snapshot == null) return;
        final payload = <String, Object?>{
          'inboundId': id,
          'observedHash': snapshot['fingerprint'],
          'patch': {'enable': enabled},
        };
        final plan = await planInbound(payload);
        if (plan != null) {
          await applyInbound(payload, plan['fingerprint'] as String);
        }
      });

  Future<void> _readEgress(
    RunnerTransport remote,
    CancellationToken token,
  ) async {
    final result = await remote.request(
      RunnerRequest.fromJson({'version': 1, 'action': 'egress_state'}),
      token,
      sudoPassword: password(),
    );
    token.check();
    if (result.code == 'ok' && result.egress != null) egress = result.egress;
  }

  Future<void> refreshEgress() => requestAction(() async {
    await _run((remote, token) async {
      await _readEgress(remote, token);
      await _save();
    });
  });

  /// [origin] names the catalog inbound the link was issued from
  /// (`server`, `panelId`, `inboundId`), so later edits of it can follow.
  /// With [wait], true only once the job succeeded and [egress] is read
  /// again; a failed job leaves its last event code in [responseCode].
  Future<bool> applyEgress({
    required bool enabled,
    required String uri,
    int socksPort = 0,
    String? observedHash,
    Map<String, Object?>? origin,
    bool wait = false,
  }) async {
    final expected = observedHash ?? egress?['observedHash'];
    var success = false;
    await requestAction(() async {
      if (panelAccess == null || panelLoginRequired) return;
      await _run((remote, token) async {
        // The editor's observation is retained; a concurrent change is a conflict.
        if (egress == null) await _readEgress(remote, token);
        if (egress == null) return;
        final payload = <String, Object?>{
          'panelId': panelAccess!.id,
          'enabled': enabled,
          'uri': uri,
          'socksPort': socksPort,
          'observedHash': expected ?? egress!['observedHash'],
          'origin': ?origin,
        };
        success = await _submitEgress(
          remote,
          token,
          payload,
          'egress_apply',
          'egress_plan',
        );
        if (!success || !wait) return;
        success = false;
        final id = selected!.id;
        final deadline = DateTime.now().add(const Duration(seconds: 180));
        while (DateTime.now().isBefore(deadline)) {
          token.check();
          await _readJob(remote, token, id);
          if (selected?.id != id || selected!.terminal) break;
          await Future<void>.delayed(const Duration(milliseconds: 750));
        }
        final job = selected?.id == id ? selected : null;
        if (job?.status != 'succeeded') {
          const progress = {
            'egress_preparing',
            'egress_applying',
            'egress_checking',
          };
          responseCode =
              job?.events
                  .map((e) => e.code)
                  .lastWhere(
                    (c) => c.startsWith('egress_') && !progress.contains(c),
                    orElse: () => 'egress_failed',
                  ) ??
              'egress_failed';
          return;
        }
        await _readEgress(remote, token);
        await _save();
        success = true;
      });
    });
    return success;
  }

  Future<bool> _submitEgress(
    RunnerTransport remote,
    CancellationToken token,
    Map<String, Object?> payload,
    String kind,
    String action, {
    Map<String, dynamic>? Function(RunnerResponse) result = _egressResult,
  }) async {
    final plan = await remote.request(
      RunnerRequest.fromJson({
        'version': 1,
        'action': action,
        'payload': jsonEncode(payload),
      }),
      token,
      sudoPassword: password(),
    );
    token.check();
    responseCode = plan.code;
    if (plan.code == 'panel_auth_failed') panelLoginRequired = true;
    final fingerprint = result(plan)?['fingerprint'];
    if (plan.code != 'ok' || fingerprint is! String) return false;
    pending = RunnerRequest.fromJson({
      'version': 1,
      'action': 'submit',
      'id': newVpnId(),
      'kind': kind,
      'count': 3,
      'interval': 1,
      'payload': jsonEncode(payload),
      'fingerprint': fingerprint,
    });
    selected = null;
    cursor = 0;
    await _save();
    token.check();
    await _submit(remote, token);
    return responseCode == 'ok';
  }

  static Map<String, dynamic>? _egressResult(RunnerResponse r) => r.egress;

  /// Only the public fields: nothing secret reaches the journal even if a
  /// runner answered with more.
  static Map<String, dynamic> _publicRelay(Map value) => {
    'inbounds': [
      for (final e in value['inbounds'] as List? ?? const [])
        if (e is Map &&
            e['panelId'] is String &&
            e['inboundId'] is int &&
            e['tag'] is String)
          {
            'panelId': e['panelId'],
            'inboundId': e['inboundId'],
            'tag': e['tag'],
            'stale': e['stale'] == true,
          },
    ],
    'observedHash': value['observedHash'] as String,
  };

  Future<void> _readRelay(
    RunnerTransport remote,
    CancellationToken token,
  ) async {
    final result = await remote.request(
      RunnerRequest.fromJson({'version': 1, 'action': 'relay_state'}),
      token,
      sudoPassword: password(),
    );
    token.check();
    if (result.code == 'panel_auth_failed') panelLoginRequired = true;
    if (result.code != 'ok') {
      // An unreachable panel says nothing about relay: keep the last state.
      relayStateIssue = result.code;
    } else if (result.relay?['observedHash'] is String) {
      relay = _publicRelay(result.relay!);
      relayStateIssue = null;
    }
  }

  Future<void> refreshRelay() => requestAction(() async {
    await _run((remote, token) async {
      await _readRelay(remote, token);
      await _save();
    });
  });

  /// Turns the direct exit of [inboundId] on the connected panel on or off.
  /// [observedHash] defaults to the state the caller showed; a change since
  /// then is a conflict, as for egress.
  Future<bool> applyRelay({
    required int inboundId,
    required bool enabled,
    String? observedHash,
  }) async {
    final expected = observedHash ?? relay?['observedHash'] as String?;
    var success = false;
    await requestAction(() async {
      if (panelAccess == null || panelLoginRequired) return;
      await _run((remote, token) async {
        if (relay == null) await _readRelay(remote, token);
        if (relay == null) {
          responseCode = relayStateIssue ?? 'relay_failed';
          return;
        }
        final payload = <String, Object?>{
          'panelId': panelAccess!.id,
          'inboundId': inboundId,
          'enabled': enabled,
          'observedHash': expected ?? relay!['observedHash'],
        };
        success = await _submitEgress(
          remote,
          token,
          payload,
          'relay_apply',
          'relay_plan',
          result: (r) => r.relay,
        );
      });
    });
    return success;
  }

  /// The service link of a relay inbound, named "[label]" in its fragment.
  /// It is returned only to the caller: never stored or logged.
  Future<String?> relayLink({
    required int inboundId,
    required String endpoint,
    required int externalPort,
    required String label,
  }) async {
    String? uri;
    await requestAction(() async {
      if (panelAccess == null || panelLoginRequired) return;
      await _run((remote, token) async {
        final result = await remote.request(
          RunnerRequest.fromJson({
            'version': 1,
            'action': 'relay_link',
            'payload': jsonEncode({
              'panelId': panelAccess!.id,
              'inboundId': inboundId,
              'endpoint': endpoint,
              'externalPort': externalPort,
            }),
          }),
          token,
          sudoPassword: password(),
        );
        token.check();
        responseCode = result.code;
        if (result.code == 'panel_auth_failed') panelLoginRequired = true;
        if (result.code == 'ok' && result.relay?['uri'] is String) {
          uri = namedShareLink(result.relay!['uri'] as String, label);
        }
      });
    });
    return uri;
  }

  /// The link of the service client issued to [source] on [inboundId], for
  /// the inbound as it is now, without a name. Read-only: Xray keeps its
  /// connections. null with [responseCode] `missing` when no such client is
  /// in the inbound any more.
  Future<String?> egressAccessLink({
    required String source,
    required int inboundId,
    required String endpoint,
    required int externalPort,
  }) async {
    String? uri;
    await requestAction(() async {
      if (panelAccess == null || panelLoginRequired) return;
      await _run((remote, token) async {
        final result = await remote.request(
          RunnerRequest.fromJson({
            'version': 1,
            'action': 'egress_access_link',
            'payload': jsonEncode({
              'panelId': panelAccess!.id,
              'source': source,
              'inboundId': inboundId,
              'endpoint': endpoint,
              'externalPort': externalPort,
            }),
          }),
          token,
          sudoPassword: password(),
        );
        token.check();
        responseCode = result.code;
        if (result.code == 'panel_auth_failed') panelLoginRequired = true;
        if (result.code == 'ok' && result.egress?['uri'] is String) {
          uri = result.egress!['uri'] as String;
        }
      });
    });
    return uri;
  }

  Future<String?> createEgressAccess({
    required String source,
    required int inboundId,
    required String endpoint,
    required int externalPort,
  }) async {
    String? uri;
    await requestAction(() async {
      if (panelAccess == null || panelLoginRequired) return;
      await _run((remote, token) async {
        final payload = <String, Object?>{
          'panelId': panelAccess!.id,
          'source': source,
          'inboundId': inboundId,
          'endpoint': endpoint,
          'externalPort': externalPort,
        };
        if (!await _submitEgress(
          remote,
          token,
          payload,
          'egress_access',
          'egress_access_plan',
        )) {
          return;
        }
        final id = selected!.id;
        final deadline = DateTime.now().add(const Duration(seconds: 90));
        while (DateTime.now().isBefore(deadline)) {
          token.check();
          await _readJob(remote, token, id);
          if (selected!.terminal) break;
          await Future<void>.delayed(const Duration(milliseconds: 750));
        }
        if (selected?.status != 'succeeded') return;
        final result = await remote.request(
          RunnerRequest.fromJson({
            'version': 1,
            'action': 'egress_access_read',
            'id': id,
          }),
          token,
          sudoPassword: password(),
        );
        token.check();
        responseCode = result.code;
        if (result.code == 'ok') uri = result.egress?['uri'] as String?;
      });
    });
    return uri;
  }

  Map<String, dynamic>? ttDiscovery;

  /// The last certificate inventory read from the server, kept in the runner
  /// journal so a card shows it at once and refreshes it in the background.
  /// A failed cache write still leaves the observed inventory available.
  /// Public fields only: the runner never returns keys or PEM.
  Map<String, dynamic>? ttCertificates;

  Object? get _savedTtCertificates {
    final source = _journalSource;
    if (source == null) return null;
    final journal = decodeRunnerObject(source);
    return journal['identity'] == _identity ? journal['ttCertificates'] : null;
  }

  /// With [background] the read does not mark the runner [busy]: the
  /// card's own refresh must not disable its actions; an action waits for
  /// it in [ensureReady].
  Future<RunnerCall<Map<String, dynamic>>> ttRequest(
    String action, {
    String? id,
    Map<String, Object?>? payload,
    bool background = false,
  }) => _protocolRead(
    action,
    id: id,
    payload: payload,
    background: background,
    failed: 'tt_failed',
    pick: (response) => response.tt,
    accepted: (result, token) async {
      if (action == 'tt_discover') ttDiscovery = result;
      if (action != 'tt_certificates') return;
      final current = _identity;
      if (identity() != current) return;
      try {
        if (store != null &&
            jsonEncode(result) != jsonEncode(_savedTtCertificates)) {
          await _save(certificateInventory: result);
        }
      } on SyncMergeFailure {
        // Reload the concurrent journal before the next write.
        _loaded = false;
      } catch (_) {}
      token.check();
      if (identity() == current && _identity == current) {
        ttCertificates = result;
      }
    },
  );

  Map<String, dynamic>? awgDiscovery;
  Future<RunnerCall<Map<String, dynamic>>> awgRequest(
    String action, {
    String? id,
    Map<String, Object?>? payload,
  }) => _protocolRead(
    action,
    id: id,
    payload: payload,
    failed: 'awg_failed',
    pick: (response) => response.awgExternal,
    accepted: (result, _) async {
      if (action == 'awg_discover') awgDiscovery = result;
    },
  );

  /// The plan of a TT change, checked before anything can be applied.
  Future<RunnerCall<ProtocolPlan>> ttPlan(
    String action,
    Map<String, Object?> payload,
  ) async => _plan(await ttRequest(action, payload: payload), 'tt_failed');

  /// The plan of a change to an AWG interface found on the server.
  Future<RunnerCall<ProtocolPlan>> awgPlan(
    Map<String, Object?> payload,
  ) async => _plan(
    await awgRequest('awg_external_plan', payload: payload),
    'awg_failed',
  );

  static RunnerCall<ProtocolPlan> _plan(
    RunnerCall<Map<String, dynamic>> read,
    String failed,
  ) {
    final data = read.data;
    if (data == null) return RunnerCall.failed(read.code);
    try {
      return RunnerCall.ok(ProtocolPlan.fromJson(data));
    } on FormatException {
      return RunnerCall.failed(failed);
    }
  }

  /// One TT/AWG read whose outcome belongs to the call: not sent (no
  /// connection, another operation), cancelled, refused with the runner's
  /// code, malformed ([failed]) or the data.
  Future<RunnerCall<Map<String, dynamic>>> _protocolRead(
    String action, {
    String? id,
    Map<String, Object?>? payload,
    bool background = false,
    required String failed,
    required Map<String, dynamic>? Function(RunnerResponse) pick,
    required Future<void> Function(Map<String, dynamic>, CancellationToken)
    accepted,
  }) async {
    if (transport() == null) {
      return const RunnerCall.failed(RunnerCall.notConnected);
    }
    RunnerCall<Map<String, dynamic>>? outcome;
    CancellationToken? used;
    await _run((remote, token) async {
      used = token;
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': action,
          'id': ?id,
          if (payload != null) 'payload': jsonEncode(payload),
        }),
        token,
        sudoPassword: password(),
      );
      token.check();
      responseCode = response.code;
      final data = response.code == 'ok' ? pick(response) : null;
      if (data == null) {
        outcome = RunnerCall.failed(
          response.code == 'ok' ? failed : response.code,
        );
        return;
      }
      await accepted(data, token);
      outcome = RunnerCall.ok(data);
    }, background: background);
    return outcome ??
        RunnerCall.failed(switch (used) {
          null =>
            transport() == null ? RunnerCall.notConnected : RunnerCall.busy,
          final token when token.isCancelled => RunnerCall.cancelled,
          _ when connectionLost => RunnerCall.notConnected,
          _ => failed,
        });
  }

  /// Submits a TT job for [plan]. Success is the job's acceptance by the
  /// runner, not its effect: [settled] tells how the job ended.
  Future<RunnerCall<RunnerJob>> applyTtJob(
    Map<String, Object?> payload,
    ProtocolPlan plan, {
    String kind = 'tt_external_edit',
    int count = 3,
  }) => _submitPlanned(kind, count, payload, plan, 'tt_failed');

  /// Submits the edit of an AWG interface found on the server; accepted only.
  Future<RunnerCall<RunnerJob>> applyExternalAwg(
    Map<String, Object?> payload,
    ProtocolPlan plan,
  ) => _submitPlanned('awg_external_edit', 3, payload, plan, 'awg_failed');

  Future<RunnerCall<RunnerJob>> _submitPlanned(
    String kind,
    int count,
    Map<String, Object?> payload,
    ProtocolPlan plan,
    String failed,
  ) async {
    if (!canStart || !installed) {
      return const RunnerCall.failed(RunnerCall.busy);
    }
    if (transport() == null) {
      return const RunnerCall.failed(RunnerCall.notConnected);
    }
    String? id;
    CancellationToken? used;
    await _run((remote, token) async {
      used = token;
      pending = RunnerRequest.fromJson({
        'version': 1,
        'action': 'submit',
        'id': id = newVpnId(),
        'kind': kind,
        'count': count,
        'interval': 1,
        'payload': jsonEncode(payload),
        'fingerprint': plan.fingerprint,
      });
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      await _submit(remote, token);
    });
    if (used == null) {
      return RunnerCall.failed(
        transport() == null ? RunnerCall.notConnected : RunnerCall.busy,
      );
    }
    final job = selected;
    if (job != null && job.id == id) return RunnerCall.ok(job);
    if (used!.isCancelled) return const RunnerCall.failed(RunnerCall.cancelled);
    final code = responseCode;
    return RunnerCall.failed(
      connectionLost
          ? RunnerCall.notConnected
          : code == null || code == 'ok'
          ? failed
          : code,
    );
  }

  final _settledWaiters = <String, List<Completer<RunnerJob?>>>{};

  /// The job [id] once it ends, as the ordinary status reads see it; null if
  /// it is not seen ending within [within] or the controller closes. A job
  /// accepted by the runner is not yet a job done.
  Future<RunnerJob?> settled(
    String id, {
    Duration within = const Duration(minutes: 3),
  }) {
    final known = _knownJob(id);
    if (known != null && known.terminal) return Future.value(known);
    if (_disposed) return Future.value();
    final waiter = Completer<RunnerJob?>();
    (_settledWaiters[id] ??= []).add(waiter);
    // The periodic status read only runs while it sees the job unfinished.
    if (known == null) unawaited(selectJob(id));
    return waiter.future.timeout(
      within,
      onTimeout: () {
        _settledWaiters[id]?.remove(waiter);
        return null;
      },
    );
  }

  RunnerJob? _knownJob(String id) => selected?.id == id
      ? selected
      : jobs.where((job) => job.id == id).firstOrNull;

  void _completeSettled({String? missing}) {
    if (_settledWaiters.isEmpty) return;
    for (final id in _settledWaiters.keys.toList()) {
      final job = id == missing ? null : _knownJob(id);
      if (!_disposed && id != missing && (job == null || !job.terminal)) {
        continue;
      }
      for (final waiter in _settledWaiters.remove(id)!) {
        if (!waiter.isCompleted) waiter.complete(_disposed ? null : job);
      }
    }
  }

  /// The server's 3x-ui check of one REALITY target and SNI; null when it
  /// could not run or failed. It waits for the runner operation in flight
  /// (a finalist check of the target search, a background poll) instead of
  /// failing beside it. A failed check is the caller's state (the form, the
  /// search), not [error]: that would make the next [ensureReady] reinstall
  /// the runner and the server page show a failure.
  Future<Map<String, dynamic>?> scanReality(String target, String sni) async {
    await waitUntilIdle();
    final panel = panelAccess;
    if (_disposed ||
        panel == null ||
        !installed ||
        !connected ||
        busy ||
        backgroundBusy) {
      return null;
    }
    Map<String, dynamic>? result;
    await _run((remote, token) async {
      final RunnerResponse response;
      try {
        response = await remote.request(
          RunnerRequest.realityScan(panel.id, target, sni),
          token,
          sudoPassword: password(),
        );
      } on SshFailure {
        // A lost connection is the server's state.
        rethrow;
      } catch (_) {
        return;
      }
      token.check();
      if (response.code == 'ok') result = response.realityScan;
    });
    return result;
  }

  Future<void> rebootServer() => requestAction(() async {
    await _run((remote, token) async {
      if (pending != null || jobs.any((job) => !job.terminal)) return;
      pending = RunnerRequest.fromJson({
        'version': 1,
        'action': 'submit',
        'kind': 'server_reboot',
        'id': List.generate(
          16,
          (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        'count': 2,
        'interval': 1,
      });
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      await _submit(remote, token);
    });
  });

  Future<void> discoverPanel() => _run(_discoverPanel);

  /// Reads the panels again. False when the read was skipped or failed:
  /// [panelDiscovery] then says nothing about the inbounds as they are now.
  Future<bool> rediscoverPanel() async {
    final before = panelDiscovery;
    await discoverPanel();
    return !identical(panelDiscovery, before) &&
        panelDiscovery?['failed'] != true;
  }

  /// Inbounds of the connected panel, as last discovered.
  List<Map> get panelInbounds => [
    for (final panel in panels)
      if (panelAccess != null && panel['port'] == panelAccess!.port)
        ...(panel['inbounds'] as List? ?? const []).whereType<Map>(),
  ];

  Future<void> _discoverPanel(
    RunnerTransport remote,
    CancellationToken token,
  ) async {
    final result = await remote.request(
      RunnerRequest.panelDiscover(),
      token,
      sudoPassword: password(),
    );
    token.check();
    if (result.code != 'ok' || result.panelDiscovery == null) {
      panelDiscovery = {'failed': true};
      return;
    }
    panelDiscovery = result.panelDiscovery;
    panelAccess = result.panelAccess;
    panelVerifiedAt = null;
    panelIssue = null;
    if (panelDetected) {
      choosingPanel = false;
      panelSelected = false;
      panelPort = panels.firstOrNull?['port'] as int? ?? panelAccess?.port;
    }
    await _save();
    if (panelAccess != null) await _verifyPanel(remote, token, panelAccess!.id);
  }

  Future<void> prepareInstall() => _run((remote, token) async {
    final next = await remote.inspect(token);
    token.check();
    installation = next;
    if (!next.supported) throw const RunnerFailure(RunnerIssue.prerequisites);
    if (next.state == 'conflict') {
      throw const RunnerFailure(RunnerIssue.conflict);
    }
    if (next.release != null &&
        next.release != remote.bundledRelease &&
        !next.upgradable) {
      throw const RunnerFailure(RunnerIssue.incompatible);
    }
    installPlan = next;
  });
  void dismissPlan() {
    if (busy) return;
    installPlan = null;
    _notify();
  }

  void chooseComponents() {
    if (busy || panelDetected) return;
    choosingPanel = true;
    panelSelected = false;
    panelPlan = null;
    panelUpdatePlan = null;
    componentPlan = null;
    componentRunnerPlan = null;
    _notify();
  }

  void selectPanel(bool value) {
    if (busy) return;
    panelSelected = value;
    panelPlan = null;
    panelUpdatePlan = null;
    componentPlan = null;
    componentRunnerPlan = null;
    _notify();
  }

  void dismissComponents() {
    if (busy) return;
    choosingPanel = false;
    panelPlan = null;
    panelUpdatePlan = null;
    componentPlan = null;
    componentRunnerPlan = null;
    panelRunnerPlan = null;
    _notify();
  }

  Future<void> openPanelPlan() {
    if (busy ||
        panelDetected ||
        pending != null ||
        jobs.any((j) => !j.terminal)) {
      return Future.value();
    }
    choosingPanel = true;
    panelSelected = true;
    panelPort = 0;
    componentPlan = null;
    choosingAptUpdate = false;
    return preparePanel();
  }

  bool get canPlan =>
      connected && !busy && pending == null && !jobs.any((j) => !j.terminal);

  /// Closes the finished selected job on this device. Hidden at once;
  /// written after the operation in flight, alone, like any journal change.
  Future<void> dismissJob() async {
    final job = selected;
    if (job == null || !job.terminal || _disposed) return;
    _dismiss(job);
    if (componentKinds.contains(job.kind)) activeComponent = null;
    _notify();
    while ((busy || backgroundBusy) && !_disposed) {
      final idle = _idle;
      if (idle == null) return;
      await idle.future;
    }
    await _exclusive((_) async {
      // A reload may have replaced the journal: close only what was shown.
      if (selected?.id != job.id || selected?.terminal != true) return;
      dismissedJobId = job.id;
      _dismissedAt = job.sequence;
      if (componentKinds.contains(job.kind)) activeComponent = null;
      await _save();
    });
  }

  Future<void> prepareApt({required bool upgrade}) {
    if (!canPlan) return Future.value();
    panelPlan = null;
    panelUpdatePlan = null;
    componentPlan = null;
    aptPlan = null;
    choosingAptUpdate = !upgrade;
    if (!upgrade) {
      _notify();
      return Future.value();
    }
    return _run((remote, token) async {
      _takeAptPlan(await _readAptPlan(remote, token));
      await _save();
    });
  }

  /// The explicit system-update action refreshes indexes and installs the
  /// resulting, fingerprinted package set without a second confirmation;
  /// with [upgrade] false it stops at the plan ([aptPlan]), for Upgrade.
  Future<void> updateSystem({bool upgrade = true}) async {
    if (!canStart) return;
    await prepareApt(upgrade: false);
    if (!choosingAptUpdate || !canStart) return;
    _systemUpdate = true;
    _systemUpgrade = upgrade;
    final before = selected?.id;
    await applyApt();
    // Only a submitted (or possibly submitted) index refresh continues with
    // the upgrade. A refusal (busy, capacity) or a skipped start leaves no
    // job: a later unrelated apt_update must not upgrade packages.
    if (pending == null && (selected == null || selected!.id == before)) {
      _systemUpdate = false;
    }
  }

  Future<void> retryJob() => requestAction(() async {
    prepareResume();
    if (resumePlan != null) await applyResume();
  });

  Future<void> applyApt() {
    if (!canStart ||
        (!choosingAptUpdate && (aptPlan?['packages'] as List? ?? []).isEmpty)) {
      return Future.value();
    }
    return _run((remote, token) async {
      String? fingerprint;
      if (!choosingAptUpdate) {
        final at = aptCheckedAt;
        if (at == null || clock().difference(at) >= aptPlanFresh) {
          // A plan read a while ago (a stored one) is read again. The same
          // packages go with the new fingerprint; a different set is only
          // shown, for a new decision.
          final shown = jsonEncode(aptPlan!['packages']);
          _takeAptPlan(await _readAptPlan(remote, token));
          if (jsonEncode(aptPlan!['packages']) != shown) {
            await _save();
            return;
          }
        }
        fingerprint = aptPlan!['fingerprint'] as String;
      }
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      pending = RunnerRequest.apt(id, fingerprint: fingerprint);
      selected = null;
      cursor = 0;
      // The plan goes with the request; the next check reads what is left.
      final plan = aptPlan, checkedAt = aptCheckedAt;
      aptPlan = null;
      aptCheckedAt = null;
      try {
        await _save();
      } catch (_) {
        aptPlan = plan;
        aptCheckedAt = checkedAt;
        rethrow;
      }
      token.check();
      choosingAptUpdate = false;
      await _submit(remote, token);
    });
  }

  Future<void> preparePanel() {
    if (panelDetected ||
        !panelSelected ||
        panelPort == null ||
        pending != null) {
      return Future.value();
    }
    return _run((remote, token) async {
      final runnerPlan = await remote.inspect(token);
      token.check();
      installation = runnerPlan;
      if (!runnerPlan.supported) {
        throw const RunnerFailure(RunnerIssue.prerequisites);
      }
      if (runnerPlan.state == 'conflict') {
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      if (runnerPlan.release != null &&
          runnerPlan.release != remote.bundledRelease &&
          !runnerPlan.upgradable) {
        throw const RunnerFailure(RunnerIssue.incompatible);
      }
      final result = await remote.request(
        RunnerRequest.panelPlan(panelPort!),
        token,
        sudoPassword: password(),
      );
      token.check();
      panelPlan = result.panelPlan;
      panelPort = panelPlan?.port;
      panelRunnerPlan = runnerPlan;
      if (panelPlan == null) {
        throw const RunnerFailure(RunnerIssue.invalidResponse);
      }
    });
  }

  bool get canApplyPanel =>
      connected &&
      !busy &&
      pending == null &&
      panelSelected &&
      panelPlan?.canApply == true &&
      panelRunnerPlan != null &&
      !jobs.any((job) => !job.terminal);

  Future<void> applyPanel() {
    if (!canApplyPanel) return Future.value();
    final plan = panelPlan!;
    final runnerPlan = panelRunnerPlan!;
    return _run((remote, token) async {
      // Revalidate component snapshot before even preparing its runner dependency.
      final current = await remote.request(
        RunnerRequest.panelPlan(plan.port),
        token,
        sudoPassword: password(),
      );
      token.check();
      if (current.panelPlan?.fingerprint != plan.fingerprint ||
          current.panelPlan?.canApply != true) {
        panelPlan = null;
        panelUpdatePlan = null;
        componentPlan = null;
        componentRunnerPlan = null;
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      installation = await remote.install(
        runnerPlan,
        token,
        sudoPassword: password(),
      );
      token.check();
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      pending = RunnerRequest.panelInstall(id, plan);
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      choosingPanel = false;
      panelPlan = null;
      panelUpdatePlan = null;
      componentPlan = null;
      componentRunnerPlan = null;
      panelRunnerPlan = null;
      await _submit(remote, token);
    });
  }

  Future<void> preparePanelUpdate() async {
    if (!canPlan || !installed || panelAccess == null || panelLoginRequired) {
      return;
    }
    await _run((remote, token) async {
      panelPlan = null;
      componentPlan = null;
      choosingAptUpdate = false;
      panelUpdatePlan = null;
      final response = await remote.request(
        RunnerRequest.panelUpdatePlan(panelAccess!.id),
        token,
        sudoPassword: password(),
      );
      token.check();
      responseCode = response.code;
      if (response.code != 'ok' || response.panelUpdatePlan == null) {
        if (response.code == 'panel_auth_failed') panelLoginRequired = true;
        if (response.code == 'panel_update_incompatible' ||
            response.code == 'incompatible') {
          throw const RunnerFailure(RunnerIssue.incompatible);
        }
        if (response.code == 'conflict' || response.code == 'panel_conflict') {
          throw const RunnerFailure(RunnerIssue.conflict);
        }
        if (response.code == 'prerequisites' ||
            response.code == 'panel_prerequisites') {
          throw const RunnerFailure(RunnerIssue.prerequisites);
        }
        if (response.code == 'busy') {
          throw const RunnerFailure(RunnerIssue.unavailable);
        }
        throw const RunnerFailure(RunnerIssue.invalidResponse);
      }
      panelUpdatePlan = response.panelUpdatePlan;
    });
  }

  void dismissPanelUpdate() {
    if (busy) return;
    panelUpdatePlan = null;
    _notify();
  }

  Future<void> applyPanelUpdate() async {
    final plan = panelUpdatePlan;
    if (!canStart || plan?.canApply != true) return;
    await _run((remote, token) async {
      final current = await remote.request(
        RunnerRequest.panelUpdatePlan(plan!.panelId),
        token,
        sudoPassword: password(),
      );
      token.check();
      if (current.panelUpdatePlan?.fingerprint != plan.fingerprint ||
          current.panelUpdatePlan?.canApply != true) {
        panelUpdatePlan = null;
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      panelTarget = plan.panelVersion;
      pending = RunnerRequest.panelUpdate(id, plan);
      selected = null;
      cursor = 0;
      await _save();
      await _submit(remote, token);
      panelUpdatePlan = null;
    });
  }

  Future<void> prepareComponent(
    String component, {
    Map<String, Object?>? choice,
  }) => _run((remote, token) async {
    activeComponent = component;
    componentChoice = choice == null ? '' : jsonEncode(choice);
    panelPlan = null;
    panelUpdatePlan = null;
    choosingAptUpdate = false;
    componentPlan = null;
    componentRunnerPlan = null;
    final runnerPlan = await remote.inspect(token);
    token.check();
    if (!runnerPlan.supported) {
      throw const RunnerFailure(RunnerIssue.prerequisites);
    }
    if (runnerPlan.state == 'conflict') {
      throw const RunnerFailure(RunnerIssue.conflict);
    }
    if (runnerPlan.release != null &&
        runnerPlan.release != remote.bundledRelease &&
        !runnerPlan.upgradable) {
      throw const RunnerFailure(RunnerIssue.incompatible);
    }
    final response = await remote.request(
      RunnerRequest.componentPlan(component, choice: componentChoice),
      token,
      sudoPassword: password(),
    );
    token.check();
    if (response.code != 'ok' || response.componentPlan == null) {
      throw const RunnerFailure(RunnerIssue.invalidResponse);
    }
    componentPlan = response.componentPlan;
    componentRunnerPlan = runnerPlan;
  });

  void dismissComponent() {
    if (busy) return;
    componentPlan = null;
    componentRunnerPlan = null;
    if (selected == null || selected?.terminal == true) {
      activeComponent = null;
    }
    _notify();
  }

  Future<Map<String, dynamic>?> prepareProtocolRemoval(String protocol) async {
    if (!canStart) return null;
    Map<String, dynamic>? result;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': 'protocol_remove_plan',
          'protocol': protocol,
        }),
        token,
        sudoPassword: password(),
      );
      responseCode = response.code;
      if (response.code != 'ok') {
        throw RunnerFailure(
          response.code == 'protocol_remove_conflict'
              ? RunnerIssue.conflict
              : RunnerIssue.unavailable,
        );
      }
      result = response.removalPlan;
    });
    return result;
  }

  Future<bool> removeProtocol(
    Map<String, dynamic> plan,
    Future<bool> Function() retireConnections,
  ) async {
    if (!canStart) return false;
    var submitted = false;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.fromJson({
          'version': 1,
          'action': 'protocol_remove_plan',
          'protocol': plan['protocol'],
        }),
        token,
        sudoPassword: password(),
      );
      if (response.code != 'ok' ||
          response.removalPlan?['fingerprint'] != plan['fingerprint']) {
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      // Persist the local tombstones/paused desired state before sending the
      // job, so reconnect or background reconciliation cannot recreate peers.
      if (!await retireConnections()) {
        throw const RunnerFailure(RunnerIssue.storage);
      }
      token.check();
      pending = RunnerRequest.fromJson({
        'version': 1,
        'action': 'submit',
        'id': List.generate(
          16,
          (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
        'kind': 'protocol_remove',
        'count': 4,
        'interval': 1,
        'protocol': plan['protocol'],
        'fingerprint': plan['fingerprint'],
      });
      selected = null;
      cursor = 0;
      await _save();
      await _submit(remote, token);
      submitted = selected?.kind == 'protocol_remove' || pending != null;
    });
    return submitted;
  }

  Future<SshHardenPlan?> prepareSshHarden({
    required String username,
    required int port,
  }) async {
    if (!canStart) return null;
    SshHardenPlan? result;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.sshHardenPlan({'username': username, 'port': port}),
        token,
        sudoPassword: password(),
      );
      responseCode = response.code;
      if (response.code != 'ok') {
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      result = response.sshHardenPlan;
    });
    return result;
  }

  Future<String?> submitSshHarden({
    required SshHardenPlan plan,
    required String username,
    required int port,
    required String sudoPassword,
    String? publicKey,
    int deadlineSeconds = 300,
    bool disableRootLogin = true,
    required Future<void> Function(String id) beforeSubmit,
  }) async {
    if (!canStart) return null;
    String? jobId;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.sshHardenPlan({'username': username, 'port': port}),
        token,
        sudoPassword: password(),
      );
      if (response.code != 'ok' ||
          response.sshHardenPlan?.fingerprint != plan.fingerprint) {
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      token.check();
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await beforeSubmit(id);
      token.check();
      pending = RunnerRequest.sshHarden(id, {
        'username': username,
        'port': port,
        'sudoPassword': sudoPassword,
        if (publicKey != null && publicKey.isNotEmpty) 'publicKey': publicKey,
        'disableRootLogin': disableRootLogin,
        'deadlineSeconds': deadlineSeconds,
      }, plan.fingerprint);
      selected = null;
      cursor = 0;
      await _save();
      await _submit(remote, token);
      if (selected?.id == id || pending?.id == id) jobId = id;
    });
    return jobId;
  }

  Future<void> clearHardenPending(String id) async {
    if (store != null) await _load();
    if (pending?.id == id && pending?.json['kind'] == 'ssh_harden') {
      pending = null;
      await _save();
    }
  }

  Future<SshHardenResult?> confirmSshHarden(String jobId) async {
    SshHardenResult? result;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.sshHardenConfirm(jobId),
        token,
        sudoPassword: password(),
      );
      responseCode = response.code;
      result = response.sshHardenResult;
    });
    return result;
  }

  Future<SshHardenResult?> abortSshHarden(String jobId) async {
    SshHardenResult? result;
    await _run((remote, token) async {
      final response = await remote.request(
        RunnerRequest.sshHardenAbort(jobId),
        token,
        sudoPassword: password(),
      );
      responseCode = response.code;
      result = response.sshHardenResult;
    });
    return result;
  }

  bool get canApplyComponent =>
      connected &&
      !busy &&
      pending == null &&
      componentPlan?.canApply == true &&
      componentRunnerPlan != null &&
      !jobs.any((j) => !j.terminal);

  /// Submits the prepared [componentPlan]. [deviceCheck] makes it a checked
  /// update ([installComponent]); the plan must be read after its leases.
  Future<void> applyComponent({Map<String, Object?>? deviceCheck}) {
    if (!canApplyComponent) return Future.value();
    final plan = componentPlan!;
    final runnerPlan = componentRunnerPlan!;
    activeComponent = plan.component;
    return _run((remote, token) async {
      final current = await remote.request(
        RunnerRequest.componentPlan(plan.component, choice: componentChoice),
        token,
        sudoPassword: password(),
      );
      token.check();
      if (current.componentPlan?.fingerprint != plan.fingerprint ||
          current.componentPlan?.canApply != true) {
        componentPlan = null;
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      // A checked update brought the runner up to date before its leases;
      // reinstalling the current one now would only spend their time.
      if (deviceCheck == null ||
          runnerPlan.state != 'installed' ||
          runnerPlan.upgradable ||
          runnerPlan.release != remote.bundledRelease) {
        installation = await remote.install(
          runnerPlan,
          token,
          sudoPassword: password(),
        );
        token.check();
      }
      final random = Random.secure();
      final id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      componentTarget = plan.version;
      pending = RunnerRequest.componentInstall(
        id,
        plan,
        choice: componentChoice,
        deviceCheck: deviceCheck,
      );
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      componentPlan = null;
      componentRunnerPlan = null;
      choosingPanel = false;
      await _submit(remote, token);
    });
  }

  /// Verifies the panel access. An operation in flight, a background poll
  /// included, is waited out: dropping the check without a word left VPN
  /// work refusing an unverified panel with no reason shown.
  Future<void> verifyPanel() async {
    while ((busy || backgroundBusy) && !_disposed) {
      final idle = _idle;
      if (idle == null) break;
      await idle.future;
    }
    return _verifyPanelNow();
  }

  /// The panel a succeeded install on this page created, until its access
  /// is the one kept.
  String? get _installedPanelId =>
      selected?.kind == 'panel_install' &&
          selected?.status == 'succeeded' &&
          panelAccess?.id != selected!.id
      ? selected!.id
      : null;

  Future<void> _verifyPanelNow() => _run((remote, token) async {
    final id =
        selected?.kind == 'panel_install' && selected?.status == 'succeeded'
        ? selected!.id
        : panelAccess?.id;
    if (id == null) return;
    await _verifyPanel(remote, token, id);
  });

  Future<void> _ensureRunnerInstalled(
    RunnerTransport remote,
    CancellationToken token,
  ) async {
    if (installation?.upgradable == true ||
        !installed ||
        (bundledRelease != null && installation?.release != bundledRelease)) {
      installation = await remote.install(
        installation ?? await remote.inspect(token),
        token,
        sudoPassword: password(),
      );
      token.check();
    }
  }

  Future<void> checkComponentUpgrade(
    String component, {
    Map<String, Object?>? candidate,
  }) => _run((remote, token) async {
    await _ensureRunnerInstalled(remote, token);
    componentUpgradePlan = null;
    final response = await remote.request(
      RunnerRequest.componentUpgradeCheck(component, candidate: candidate),
      token,
      sudoPassword: password(),
    );
    token.check();
    if (response.code == 'ok' && response.componentUpgrade != null) {
      activeComponent = component;
      componentUpgradePlan = response.componentUpgrade;
      _notify();
    } else if (response.code != 'ok') {
      responseCode = response.code;
    } else {
      throw const RunnerFailure(RunnerIssue.invalidResponse);
    }
  });

  /// What the version picker needs from the server for each component: its
  /// architecture, the installed version and the previous version that can
  /// be restored from a snapshot (`snapshot`).
  Future<Map<String, Map<String, dynamic>>> componentVersionPlans(
    List<String> components,
  ) async {
    final plans = <String, Map<String, dynamic>>{};
    await _run((remote, token) async {
      await _ensureRunnerInstalled(remote, token);
      for (final component in components) {
        final response = await remote.request(
          RunnerRequest.componentUpgradeCheck(component),
          token,
          sudoPassword: password(),
        );
        token.check();
        if (response.code == 'ok' && response.componentUpgrade != null) {
          plans[component] = response.componentUpgrade!;
        }
      }
    });
    return plans;
  }

  /// Install exactly the chosen version (a release asset or the snapshot of
  /// the previous version) through the checked upgrade pipeline. Never Xray:
  /// its core changes only through [xrayVersionChoice] (UI-45).
  Future<void> installComponentVersion(Map<String, Object?> candidate) async {
    if (candidate['component'] == 'xray') {
      throw ArgumentError.value('xray', 'component');
    }
    await checkComponentUpgrade(
      candidate['component'] as String,
      candidate: candidate,
    );
    final plan = componentUpgradePlan;
    if (plan == null || plan['upgradable'] != true) return;
    final targets = plan['deviceChecks'];
    if (targets is Map && _checkedTargets(targets)) {
      await _checkedUpgrade(
        (plan['component'] ?? candidate['component']) as String,
        targets,
        (deviceCheck) => applyComponentUpgrade(plan, {
          ...candidate,
          'deviceCheck': deviceCheck,
        }),
      );
      return;
    }
    await applyComponentUpgrade(plan, candidate);
  }

  /// Installs or updates TrustTunnel or AmneziaWG ([choice]: a chosen
  /// upstream release, null = the pinned one). An update of a component
  /// that serves enabled connections is checked from this device like a
  /// 3x-ui upgrade ([_checkedUpgrade]); the server refuses it otherwise.
  /// A first install, or an update without connections, has nothing a
  /// device could check and keeps the server's own check after the switch.
  Future<void> installComponent(
    String component, {
    Map<String, Object?>? choice,
  }) async {
    // The outcome of an earlier checked attempt is not this one's.
    dismissUpgradeChecks();
    await prepareComponent(component, choice: choice);
    final plan = componentPlan;
    if (plan == null || !plan.canApply) return;
    if (plan.state == 'update') {
      // Also brings the runner up to date before any lease is opened.
      componentUpgradePlan = null;
      await checkComponentUpgrade(component);
      final upgradePlan = componentUpgradePlan;
      componentUpgradePlan = null;
      if (error != null || upgradePlan == null) {
        componentPlan = null;
        componentRunnerPlan = null;
        _notify();
        return;
      }
      final targets = upgradePlan['deviceChecks'];
      if (targets is Map && _checkedTargets(targets)) {
        // The plan is read again after the leases: they add a temporary
        // client to the configuration the plan's fingerprint covers.
        componentPlan = null;
        componentRunnerPlan = null;
        if (!await _prepareRelease(component)) return;
        await _checkedUpgrade(component, targets, (deviceCheck) async {
          await prepareComponent(component, choice: choice);
          if (componentPlan?.canApply != true) {
            throw const FormatException('upgrade_conflict');
          }
          await applyComponent(deviceCheck: deviceCheck);
        });
        return;
      }
    }
    await applyComponent();
  }

  /// How long [installComponent] waits for the server to prepare a release.
  /// The job goes on without the app; a later update finds it prepared.
  @visibleForTesting
  Duration prepareWait = const Duration(minutes: 40);

  /// Downloads, builds and checks the release of [component] on the server
  /// (`component_prepare`) before the device's checks of an update open.
  /// The checked install must switch within the checks' leases (about
  /// 4–9 minutes), and an AmneziaWG build alone may take 20: it then only
  /// copies the prepared programs. A release prepared earlier is ready at
  /// once. True when the release is prepared; the job shows why not.
  Future<bool> _prepareRelease(String component) async {
    // A background poll in flight would make the submission a silent no-op.
    while ((busy || backgroundBusy) && !_disposed) {
      final idle = _idle;
      if (idle == null) break;
      await idle.future;
    }
    String? id;
    await _run((remote, token) async {
      final random = Random.secure();
      final jobId = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      activeComponent = component;
      pending = RunnerRequest.componentPrepare(
        jobId,
        component,
        choice: componentChoice,
      );
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      id = jobId;
      await _submit(remote, token);
    });
    if (id == null || selected?.id != id) return false;
    // The background poll reads the job; Stop cancels it on the server.
    final done = Completer<void>();
    void check() {
      final job = selected;
      if (_disposed || error != null || job?.id != id || job!.terminal) {
        if (!done.isCompleted) done.complete();
      }
    }

    addListener(check);
    final limit = Timer(prepareWait, () {
      if (!done.isCompleted) done.complete();
    });
    try {
      check();
      await done.future;
    } finally {
      limit.cancel();
      removeListener(check);
    }
    return selected?.id == id && selected?.status == 'succeeded';
  }

  /// Job kinds of a TrustTunnel or AmneziaWG install: the install and the
  /// preparation of its release before a checked update ([_prepareRelease]).
  static const componentKinds = {'component_install', 'component_prepare'};

  /// Whether the server names connections to check (or failed to list them).
  static bool _checkedTargets(Map targets) =>
      targets['error'] != null ||
      (targets['resources'] as List? ?? const []).isNotEmpty ||
      (targets['inbounds'] as List? ?? const []).any(
        (r) => r is Map && r['enabled'] == true,
      );

  /// A 3x-ui, TrustTunnel or AmneziaWG upgrade like the Xray transaction:
  /// every enabled connection is checked from this device through a server
  /// lease before the switch, the job keeps the leases, and its confirmation
  /// window waits for the same checks from the same network. Only a commit
  /// keeps the new version; anything else rolls it back on the server.
  /// [submit] sends the job of its kind with the device's checks
  /// (`component_upgrade_apply`, or `component_install` for the versions
  /// TunHub installs itself); everything around it is the same.
  Future<void> _checkedUpgrade(
    String component,
    Map targets,
    Future<void> Function(Map<String, Object?> deviceCheck) submit,
  ) async {
    final token = CancellationToken();
    _upgradeCheckToken = token;
    final deadline = Timer(const Duration(minutes: 14), token.cancel);
    upgradeChecks.clear();
    upgradeCheckPhase = 'baseline';
    upgradeCheckCode = '';
    activeComponent = component;
    _notify();
    final checks = deviceChecks?.call(token, _notify);
    String? jobId;
    final random = Random.secure();
    final key = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    var awaiting = false;
    try {
      if (targets['error'] case final String code) throw FormatException(code);
      if (checks == null || !checks.available) {
        throw const FormatException('upgrade_checks_unavailable');
      }
      await checks.open();
      String? panelId;
      if (component == 'panel') {
        panelId = targets['panelId'] as String?;
        final rows = (targets['inbounds'] as List).cast<Map>();
        final enabled = rows.where((r) => r['enabled'] == true).toList();
        if (panelId == null ||
            panelAccess == null ||
            enabled.any((r) => r['protocol'] != 'vless')) {
          throw const FormatException('upgrade_checks_coverage');
        }
        for (final row in enabled) {
          final comparison = UpgradeComparison(
            row['id'] as int,
            '${row['name']}',
            true,
          );
          upgradeChecks.add(comparison);
          await checks.before(
            await checks.panelInbound(row, panelId),
            comparison,
          );
        }
      } else {
        final target = component == 'trusttunnel'
            ? ttTarget(serverId)
            : awgTarget(serverId);
        for (final id in (targets['resources'] as List).cast<String>()) {
          final comparison = UpgradeComparison(
            id,
            checks.nameOf(component, id),
            true,
          );
          upgradeChecks.add(comparison);
          await checks.before(
            checks.resource((target: target, resource: id)),
            comparison,
          );
        }
      }
      await checks.sameNetwork();
      upgradeCheckPhase = 'upgrading';
      _notify();
      final earlier = selected?.id;
      responseCode = null;
      await submit({
        'leases': checks.leases,
        'baseline': checks.results('before'),
        'network': checks.tag,
        'keyHash': sha256.convert(utf8.encode(key)).toString(),
        'panelId': ?panelId,
      });
      // Only the job this submission created: a start that was refused
      // leaves the job selected before it.
      if (responseCode != 'ok' || selected == null || selected!.id == earlier) {
        throw FormatException(
          responseCode == null || responseCode == 'ok'
              ? 'upgrade_failed'
              : responseCode!,
        );
      }
      jobId = selected!.id;
      awaiting = await _awaitChecks(jobId, token);
      if (!awaiting) {
        throw FormatException(_failureCode(selected) ?? 'upgrade_failed');
      }
      upgradeCheckPhase = 'comparison';
      _notify();
      final after = await checks.after();
      await _commitChecked(
        jobId,
        RunnerRequest.componentUpgradeCommit(
          jobId,
          key: key,
          network: checks.tag,
          checks: after,
        ),
        token,
      );
      upgradeCheckPhase = 'committed';
      upgradeCheckCode = 'committed';
      _softwareRefreshPending = true;
      await selectJob(jobId);
      refreshSoftware?.call();
    } catch (error) {
      upgradeCheckCode = token.isCancelled
          ? 'cancelled'
          : error is FormatException
          ? error.message
          : 'upgrade_failed';
      upgradeCheckPhase = jobId == null ? 'failed' : 'rolling_back';
      _notify();
      if (jobId != null) {
        await _rollBackChecked(jobId, key, awaiting);
        if (upgradeCheckPhase == 'rolled_back' && checks != null) {
          final again = CancellationToken();
          final limit = Timer(const Duration(minutes: 3), again.cancel);
          try {
            await checks.restore(again);
          } catch (_) {
          } finally {
            limit.cancel();
          }
        }
      }
    } finally {
      await checks?.close();
      deadline.cancel();
      if (identical(_upgradeCheckToken, token)) _upgradeCheckToken = null;
      _notify();
    }
  }

  /// Reads the job until its window waits for the checks (true) or it ends
  /// without one (false).
  Future<bool> _awaitChecks(String id, CancellationToken token) async {
    while (true) {
      token.check();
      final job = selected?.id == id ? selected : null;
      if (job != null) {
        if (job.events.any((e) => e.code == 'upgrade_awaiting_checks')) {
          return job.status == 'succeeded';
        }
        if (job.terminal) return false;
      }
      await token.bind(Future<void>.delayed(const Duration(seconds: 1)));
      await selectJob(id);
    }
  }

  static String? _failureCode(RunnerJob? job) {
    if (job == null) return null;
    for (final event in job.events.reversed) {
      if (upgradeFailureCodes.contains(event.code) ||
          installFailureCodes.contains(event.code)) {
        return event.code;
      }
    }
    return null;
  }

  /// Codes that end a `component_install` before its confirmation window.
  static const installFailureCodes = {
    'component_conflict',
    'component_incompatible',
    'component_download_failed',
    'component_checksum_failed',
    'component_archive_invalid',
    'component_build_failed',
    'component_check_failed',
    'component_prerequisites',
    'component_partial',
  };

  /// The job kinds whose confirmation window waits for this device's
  /// connection checks ([_checkedUpgrade]).
  static const checkedKinds = {'component_upgrade_apply', 'component_install'};

  /// Codes of a checked upgrade that ended it: shown as the reason.
  static const upgradeFailureCodes = {
    'upgrade_checks_required',
    'upgrade_checks_coverage',
    'upgrade_checks_changed',
    'upgrade_checks_timeout',
    'upgrade_checks_failed',
    'upgrade_checks_panel_api',
    'upgrade_connectivity_failed',
    'upgrade_healthcheck_failed',
    'upgrade_syntax_failed',
    'upgrade_checksum_failed',
    'upgrade_download_failed',
    'upgrade_download_missing',
    'upgrade_conflict',
    'upgrade_failed',
  };

  /// After a failed or stopped comparison: the server rolls back (a running
  /// job is cancelled, an open window ends now) and the job is read until
  /// it shows the outcome.
  /// The server connection within [token], reconnecting when it dropped:
  /// the switch restarts the server's Xray, and the device's own VPN (often
  /// through that server) or network can change meanwhile (RU 2026-11-28:
  /// the checks passed, then the commit found no connection and gave up).
  Future<RunnerTransport> reconnected(CancellationToken token) async {
    while (true) {
      token.check();
      final remote = transport();
      if (remote != null) return remote;
      if (connectForAction != null) {
        try {
          await token.bind(connectForAction!());
        } on Object {
          token.check();
        }
      }
      if (transport() == null) {
        await token.bind(Future<void>.delayed(const Duration(seconds: 2)));
      }
    }
  }

  /// [request] (a commit or an abort, both repeatable) until the server
  /// answers, reconnecting in between, within [token].
  Future<RunnerResponse> _reaching(
    RunnerRequest request,
    CancellationToken token,
  ) async {
    while (true) {
      final remote = await reconnected(token);
      try {
        return await remote.request(request, token, sudoPassword: password());
      } on Object {
        token.check();
        await token.bind(Future<void>.delayed(const Duration(seconds: 2)));
      }
    }
  }

  /// Keeps the checked upgrade: the commit reaches the server within the
  /// window, and a refusal is final only when the job does not show the
  /// confirmation (a repeated commit after a lost answer finds the window
  /// already closed).
  Future<void> _commitChecked(
    String jobId,
    RunnerRequest commit,
    CancellationToken token,
  ) async {
    final limit = CancellationToken();
    final timer = Timer(const Duration(minutes: 3), limit.cancel);
    // The upgrade's own token (its 14 min deadline, Stop) ends this too.
    final linked = Completer<void>();
    unawaited(
      token.bind(linked.future).then((_) {}, onError: (_) => limit.cancel()),
    );
    try {
      final response = await _reaching(commit, limit);
      if (response.code == 'ok') return;
      await selectJob(jobId);
      final job = selected?.id == jobId ? selected : null;
      if (job?.events.any((e) => e.code == 'upgrade_confirmed') == true) {
        return;
      }
      throw FormatException(response.code);
    } on SshFailure catch (error) {
      if (error.issue != SshIssue.cancelled) rethrow;
      token.check();
      throw const FormatException('server_unavailable');
    } finally {
      timer.cancel();
      if (!linked.isCompleted) linked.complete();
    }
  }

  Future<void> _rollBackChecked(String id, String key, bool awaiting) async {
    final recovery = CancellationToken();
    // The server ends a rollback only once the restored version carries
    // traffic (up to 90 s after the restart, ROLLBACK_TRAFFIC_WAIT).
    final limit = Timer(const Duration(seconds: 180), recovery.cancel);
    try {
      if (awaiting || selected?.terminal == true) {
        await _reaching(RunnerRequest.componentUpgradeAbort(id, key), recovery);
      } else {
        await cancelJob();
      }
      while (!recovery.isCancelled) {
        await selectJob(id);
        final job = selected?.id == id ? selected : null;
        if (job != null && job.terminal && job.status != 'succeeded') {
          // Partly applied: the server could not undo the change itself.
          upgradeCheckPhase =
              const {
                'needs_attention',
                'partially_applied',
              }.contains(job.status)
              ? 'failed'
              : 'rolled_back';
          break;
        }
        await recovery.bind(Future<void>.delayed(const Duration(seconds: 2)));
      }
    } catch (_) {
      // The window's own timer still rolls back without the device.
    } finally {
      limit.cancel();
      _softwareRefreshPending = true;
      refreshSoftware?.call();
      _notify();
    }
  }

  Future<void> applyComponentUpgrade(
    Map<String, dynamic> plan,
    Map<String, Object?> candidate,
  ) => _run((remote, token) async {
    await _ensureRunnerInstalled(remote, token);
    activeComponent =
        (plan['component'] as String?) ?? (candidate['component'] as String?);
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    componentTarget = candidate['version'] as String?;
    pending = RunnerRequest.componentUpgradeApply(
      id,
      candidate: candidate,
      fingerprint: plan['fingerprint'] as String,
    );
    selected = null;
    cursor = 0;
    await _save();
    token.check();
    componentUpgradePlan = null;
    await _submit(remote, token);
  });

  /// Whether this page offers Retry for [job]: the server reports whether a
  /// resume would continue it (checked updates, rolled back windows, expired
  /// downloads are not), for the kinds this page resumes.
  static bool resumable(RunnerJob? job) =>
      job != null &&
      job.resumable &&
      const {
        'panel_install',
        'panel_update',
        'component_install',
        'component_prepare',
        'protocol_remove',
        'inbound_update',
        'inbound_remove',
        'awg_external_edit',
        'tt_external_edit',
        'tt_certificate',
      }.contains(job.kind);

  void prepareResume() {
    if (busy || !resumable(selected)) return;
    resumePlan = selected!.id;
    _notify();
  }

  Future<void> applyResume() {
    final id = resumePlan;
    if (id == null) return Future.value();
    return _run((remote, token) async {
      await _readJob(remote, token, id);
      if (selected?.id != id || !resumable(selected)) {
        throw const RunnerFailure(RunnerIssue.conflict);
      }
      if (_deviceId != null) {
        operation = operation?.operationId == id
            ? operation!.withExecutor(_deviceId!)
            : ServerOperation(operationId: id, executorDeviceId: _deviceId!);
      }
      await _save();
      await _checkCurrentOperation();
      final response = await remote.request(
        RunnerRequest.resume(id),
        token,
        sudoPassword: password(),
      );
      responseCode = response.code;
      token.check();
      resumePlan = null;
      await _readJob(remote, token, id);
    });
  }

  Future<void> _verifyPanel(
    RunnerTransport remote,
    CancellationToken token,
    String id,
  ) async {
    final result = await remote.request(
      RunnerRequest.panelVerify(id),
      token,
      sudoPassword: password(),
    );
    token.check();
    // The runner's `ok` covers the access it holds; the device's own check
    // of the panel reports in [RunnerResponse.panelIssue].
    final issue = result.code == 'ok' ? result.panelIssue : result.code;
    responseCode = issue ?? result.code;
    if (issue == 'panel_auth_failed') {
      panelLoginRequired = true;
      panelVerifiedAt = null;
      panelIssue = issue;
      return;
    }
    if (issue != null ||
        !result.panelVerified ||
        result.panelAccess?.id != id) {
      // Only a refused login (above) asks for the credentials. A check that
      // failed for a passing reason (Xray not running yet, a login limit,
      // a busy runner) keeps the access unverified, also the one a panel
      // install just created, and is checked again (RU 2026-12-02: the
      // first check after an install failed once, and VLESS work asked to
      // log in to a panel the app had just installed).
      if (panelAccess == null && result.panelAccess?.id == id) {
        panelAccess = result.panelAccess;
        panelVerifiedAt = null;
        panelIssue = issue;
        await _save();
        return;
      }
      panelVerifiedAt = null;
      panelIssue = issue;
      return;
    }
    panelAccess = result.panelAccess;
    panelLoginRequired = false;
    panelVerifiedAt = DateTime.now();
    panelIssue = null;
    await _readEgress(remote, token);
    await _readRelay(remote, token);
    await _save();
  }

  Future<void> applyInstall() {
    final plan = installPlan;
    if (plan == null) return Future.value();
    return _run((remote, token) async {
      // The installer independently compares this fingerprint under a lock.
      installation = await remote.install(
        plan,
        token,
        sudoPassword: password(),
      );
      token.check();
      installPlan = null;
      final result = await remote.request(
        RunnerRequest.list(),
        token,
        sudoPassword: password(),
      );
      token.check();
      jobs = result.jobs;
      alive = result.alive;
      responseCode = result.code;
    });
  }

  Future<void> startDiagnostic() {
    if (!canStart) return Future.value();
    return _run((remote, token) async {
      final random = Random.secure();
      pending = RunnerRequest.diagnostic(
        List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join(),
      );
      selected = null;
      cursor = 0;
      await _save();
      token.check();
      await _submit(remote, token);
    });
  }

  Future<void> retryPending() {
    if (pending == null) return Future.value();
    return _run((remote, token) async {
      final request = pending!;
      // Establish fate before taking over; a lost response is not a missing job.
      await _readJob(remote, token, request.id!);
      if (pending != null && responseCode == 'missing') {
        await _claimOperation(request);
        await _submit(remote, token);
      }
    });
  }

  /// A submission is resent while a connection check holds the server.
  bool waitingForProbe = false;

  /// How long a job waits for running connection checks (probe_busy).
  @visibleForTesting
  static Duration probeBusyWait = const Duration(seconds: 90);
  @visibleForTesting
  static Duration probeBusyRetry = const Duration(seconds: 3);

  /// An "ok" reply that does not report the requested job.
  static const unconfirmedCode = 'unconfirmed';

  /// The job a reply reports for [id]. A reply about another job, or none,
  /// says nothing about [id]: submissions and status reads use this one rule.
  static RunnerJob? _jobFor(RunnerResponse response, String id) =>
      response.code == 'ok'
      ? response.jobs.where((job) => job.id == id).firstOrNull
      : null;

  Future<void> _submit(RunnerTransport remote, CancellationToken token) async {
    final request = pending!;
    if (observesOperation) throw const SyncMergeFailure(SyncMergeIssue.changed);
    await _checkCurrentOperation();
    var response = await remote.request(
      request,
      token,
      sudoPassword: password(),
    );
    token.check();
    // A connection check holds a short server lease and the runner refuses
    // jobs meanwhile (probe_busy, a definitive refusal: nothing was queued).
    // One check ends within about 80 s, so the same request is sent again.
    if (response.code == 'probe_busy') {
      waitingForProbe = true;
      _notify();
    }
    try {
      for (
        final waitUntil = DateTime.now().add(probeBusyWait);
        response.code == 'probe_busy' && DateTime.now().isBefore(waitUntil);
      ) {
        await token.bind(Future<void>.delayed(probeBusyRetry));
        response = await remote.request(
          request,
          token,
          sudoPassword: password(),
        );
        token.check();
      }
    } finally {
      if (waitingForProbe) {
        waitingForProbe = false;
        _notify();
      }
    }
    responseCode = response.code;
    alive = response.alive;
    final accepted = _jobFor(response, request.id!);
    if (accepted != null) {
      selected = accepted;
      cursor = accepted.sequence;
      jobs = [accepted, ...jobs.where((j) => j.id != accepted.id)];
      pending = null;
    } else if (response.code == 'ok') {
      // An "ok" without this job confirms nothing: the request keeps its ID
      // and its fate is read back by that ID before anything is sent again.
      responseCode = unconfirmedCode;
    } else if (const {
      'xray_check_busy',
      'probe_busy',
      'busy',
      'capacity',
      'conflict',
      'invalid',
      'incompatible',
      'upgrade_checks_required',
      'upgrade_checks_coverage',
      'upgrade_checks_changed',
      'upgrade_checks_timeout',
      'upgrade_checks_panel_api',
    }.contains(response.code)) {
      // A definitive refusal admits no effect. An uncertain response keeps ID.
      pending = null;
    }
    await _save();
  }

  Future<void> selectJob(String id) => _run((remote, token) async {
    if (pending != null) return;
    await _readJob(remote, token, id);
  });
  Future<void> _readJob(
    RunnerTransport remote,
    CancellationToken token,
    String id,
  ) async {
    final requestedCursor = selected?.id == id ? cursor : 0;
    final wasTerminal = selected?.id == id && selected?.terminal == true;
    final response = await remote.request(
      RunnerRequest.status(id, requestedCursor),
      token,
      sudoPassword: password(),
    );
    token.check();
    responseCode = response.code;
    alive = response.alive;
    if (response.code != 'ok') {
      if (response.code == 'missing') {
        if (selected?.id == id) selected = null;
        jobs = jobs.where((j) => j.id != id).toList();
        // The runner no longer has it: nobody will see it end.
        _completeSettled(missing: id);
      }
      return;
    }
    final job = _jobFor(response, id);
    if (job == null) return;
    if (job.sequence < requestedCursor) {
      cursor = 0;
    }
    eventsTruncated =
        job.events.isNotEmpty &&
        job.events.first.sequence > requestedCursor + 1;
    var inboundsChanged = false;
    if (job.status == 'succeeded' &&
        const {
          'panel_install',
          'panel_update',
          'component_install',
          'component_upgrade_apply',
          'protocol_remove',
          'apt_upgrade',
          'inbound_update',
          'inbound_remove',
          'awg_external_edit',
          'tt_external_edit',
          'tt_certificate',
          'ssh_harden',
        }.contains(job.kind) &&
        (selected?.id != job.id || selected?.status != 'succeeded')) {
      _softwareRefreshPending = true;
      if (job.kind == 'tt_certificate') _certificatesRefreshPending = true;
      if (job.kind == 'inbound_update') inboundsChanged = true;
      // Another device's upgrade too: the next check reads what is left.
      if (job.kind == 'apt_upgrade') {
        aptPlan = null;
        aptCheckedAt = null;
      }
    }
    selected = job.mergeEvents(selected);
    cursor = job.sequence;
    if (pending?.id == id) pending = null;
    jobs = [selected!, ...jobs.where((j) => j.id != id)];
    await _save();
    if (inboundsChanged) onInboundsChanged?.call();
    if (_systemUpdate && job.kind == 'apt_update' && job.terminal) {
      _systemUpdate = false;
      if (job.status == 'succeeded') {
        final plan = await remote.request(
          RunnerRequest.aptPlan(),
          token,
          sudoPassword: password(),
        );
        token.check();
        responseCode = plan.code;
        if (plan.code == 'ok' && plan.aptPlan != null) {
          _takeAptPlan(plan.aptPlan!);
          _dismiss(job);
          _applySystemUpgrade =
              _systemUpgrade &&
              !observesOperation &&
              (aptPlan?['packages'] as List? ?? []).isNotEmpty;
          await _save();
        }
      }
    }
    if (job.kind == 'egress_apply' && job.terminal) {
      await _readEgress(remote, token);
      await _save();
    }
    if (job.kind == 'relay_apply' && job.terminal) {
      await _readRelay(remote, token);
      await _save();
    }
    if (job.kind == 'protocol_remove' && job.status == 'succeeded') {
      await _discoverPanel(remote, token);
    }
    bool hasEvent(String code) => selected!.events.any((e) => e.code == code);
    final awaitingConfirmation =
        job.kind == 'component_upgrade_apply' &&
        job.status == 'succeeded' &&
        hasEvent('upgrade_awaiting_confirmation') &&
        !hasEvent('upgrade_confirmed') &&
        !hasEvent('upgrade_rolled_back') &&
        !hasEvent('upgrade_rollback_failed');
    // A checked upgrade or install waits for this device's connection checks
    // instead (_checkedUpgrade); it is watched, never confirmed here.
    final awaitingChecks =
        checkedKinds.contains(job.kind) &&
        job.status == 'succeeded' &&
        hasEvent('upgrade_awaiting_checks') &&
        !hasEvent('upgrade_confirmed') &&
        !hasEvent('upgrade_rolled_back') &&
        !hasEvent('upgrade_rollback_failed');
    // The server rolls an unconfirmed upgrade back after the job succeeded:
    // the versions read before are stale then.
    var rolledBackLate = false;
    if (awaitingConfirmation || awaitingChecks) {
      if (_upgradeWatchId != id) {
        _upgradeWatchId = id;
        _upgradeWatchUntil = DateTime.now().add(upgradeWatchLimit);
      }
    } else if (_upgradeWatchId == id) {
      _upgradeWatchId = null;
      _upgradeWatchUntil = null;
      if (job.status != 'succeeded') {
        rolledBackLate = true;
        _softwareRefreshPending = true;
      }
    }
    if ((rolledBackLate ||
            (job.kind == 'panel_update' ||
                    job.kind == 'component_upgrade_apply') &&
                !wasTerminal &&
                job.terminal) &&
        panelAccess != null) {
      // Panel and Xray upgrades change the versions the panel is verified
      // against; re-verify so VLESS changes are not deferred on stale records.
      await _verifyPanel(remote, token, panelAccess!.id);
    }
    if (awaitingConfirmation && _upgradeConfirmedId != id) {
      // The server verified real connections; this device confirms that it
      // still controls the server. Without this the server rolls back itself.
      // A failed or refused-for-now confirmation (lock busy) is sent again
      // with the next poll while the job is watched.
      final confirm = await remote.request(
        RunnerRequest.componentUpgradeConfirm(job.id),
        token,
        sudoPassword: password(),
      );
      token.check();
      // Confirmed or already rolled back: the outcome shows up in the job
      // itself. It is confirmed once and re-read once, so this cannot loop.
      if (confirm.code == 'ok' || confirm.code == 'upgrade_rolled_back') {
        responseCode = confirm.code;
        _upgradeConfirmedId = id;
        await _readJob(remote, token, job.id);
      }
    }
    if (job.kind == 'panel_install' &&
        job.status == 'succeeded' &&
        panelAccess?.id != id) {
      await _verifyPanel(remote, token, id);
    }
  }

  Future<void> cancelJob() {
    final job = selected;
    if (job == null || job.terminal) return Future.value();
    return _run((remote, token) async {
      if (!connected && connectForAction != null) {
        if (await connectForAction!() != true) return;
      }
      final response = await remote.request(
        RunnerRequest.cancel(job.id),
        token,
        sudoPassword: password(),
      );
      token.check();
      responseCode = response.code;
      final currentJob = response.jobs.firstOrNull;
      if (currentJob?.status == 'planned') {
        try {
          await remote.emergencyReset(token, sudoPassword: password());
        } catch (_) {}
      }
      await _readJob(remote, token, job.id);
      if (installation?.upgradable == true || !installed) {
        try {
          installation = await remote.install(
            installation ?? await remote.inspect(token),
            token,
            sudoPassword: password(),
          );
        } catch (_) {}
      }
    });
  }

  Future<void> resetJobQueue() async {
    _token?.cancel();
    _token = null;
    busy = false;
    backgroundBusy = false;
    actionPending = false;
    pending = null;
    resumePlan = null;
    choosingAptUpdate = false;
    choosingPanel = false;
    error = null;
    responseCode = null;
    connectionLost = false;
    selected = null;
    cursor = 0;
    _notify();

    await _run((remote, token) async {
      if (!connected && connectForAction != null) {
        if (await connectForAction!() != true) return;
      }
      final targetIds = <String>{
        if (selected != null && !selected!.terminal) selected!.id,
        for (final j in jobs)
          if (!j.terminal) j.id,
      };
      for (final id in targetIds) {
        try {
          await remote.request(
            RunnerRequest.cancel(id),
            token,
            sudoPassword: password(),
          );
        } catch (_) {}
      }
      try {
        await remote.emergencyReset(token, sudoPassword: password());
      } catch (_) {}
      try {
        final insp = await remote.inspect(token);
        token.check();
        installation = insp;
        if (insp.release != remote.bundledRelease ||
            insp.upgradable ||
            !insp.active ||
            !installed) {
          installation = await remote.install(
            insp,
            token,
            sudoPassword: password(),
          );
        }
      } catch (_) {}
      try {
        final list = await remote.request(
          RunnerRequest.list(),
          token,
          sudoPassword: password(),
        );
        token.check();
        responseCode = list.code;
        alive = list.alive;
        jobs = list.jobs;
        selected = null;
        cursor = 0;
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _completeSettled();
    _timer?.cancel();
    _token?.cancel();
    sshGuard.dispose();
    xrayRevision.dispose();
    super.dispose();
  }
}
