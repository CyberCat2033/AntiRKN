import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';

import '../network/network_controller.dart';
import '../sync/sync_diag.dart';
import '../runner/runner_controller.dart';

enum SshStage {
  idle,
  connecting,
  verifying,
  reading,
  checkingPrivileges,
  connected,
}

final class SshDependencies {
  const SshDependencies({
    required this.openVault,
    required this.connector,
    required this.picker,
    this.agentAvailable = false,
  });
  final Future<SecretVault> Function() openVault;
  final SshConnector connector;
  final PrivateKeyFilePicker picker;
  final bool agentAvailable;
}

class SshController extends ChangeNotifier {
  SshController({
    required this.openVault,
    required this.connector,
    required this.picker,
    required this.network,
    this.serverId = SshProfile.serverId,
    this.agentAvailable = false,
    this.repository,
    this.reconnectDelay,
  }) {
    runner = RunnerController(
      serverId: serverId,
      store: repository is RunnerJournalStore
          ? repository as RunnerJournalStore
          : null,
      transport: () =>
          stage == SshStage.connected &&
              !settingsExpanded &&
              !vaultBusy &&
              !needsPrivilegeInput
          ? _connection?.runner
          : null,
      identity: () => unlocked && _vault!.profile?.hostKey != null
          ? '${_vault!.profile!.host}|${_vault!.profile!.hostKey!.fingerprint}'
          : null,
      password: () => isRoot ? null : _effectiveSudoPassword,
      accessFailure: recordPrivilegeFailure,
      software: () => software,
      refreshSoftware: () => unawaited(refresh(fresh: true)),
      connectForAction: ensureConnected,
    );
    runner.addListener(_notify);
    for (final field in fields) {
      field.addListener(_edited);
    }
    sudoPassword.addListener(() {
      if (_lastSudoDraft != sudoPassword.text) {
        _lastSudoDraft = sudoPassword.text;
        // Only a reset verdict is news for listeners, not every keystroke.
        if (privileges != null) {
          privileges = null;
          _notify();
        }
      }
    });
    _clock = Timer.periodic(const Duration(seconds: 10), (_) => network.tick());
  }
  final Future<SecretVault> Function() openVault;
  final SshConnector connector;
  final PrivateKeyFilePicker picker;
  final NetworkController network;
  final String serverId;
  final ServerRepository? repository;
  final Duration Function(int attempt)? reconnectDelay;

  /// Called with the new identity once the person confirmed that this saved
  /// server is now a different machine (reinstalled or replaced).
  void Function(String identity)? onServerReplaced;
  late final RunnerController runner;
  List<SavedServer> jumpCandidates = [];
  String? jumpServerId;
  SshProfile? verifyingProfile;
  List<SavedServer> get jumpOptions =>
      jumpCandidates.where((s) => s.id != serverId).toList();
  bool get showJumpPicker =>
      jumpCandidates.length > 1 ||
      (hasSavedProfile && jumpOptions.isNotEmpty) ||
      jumpServerId != null;
  String? get jumpName => jumpCandidates
      .where((s) => s.id == jumpServerId)
      .firstOrNull
      ?.profile
      .displayName;
  void updateJumpCandidates(List<SavedServer> servers) {
    jumpCandidates = servers;
    _notify();
  }

  final bool agentAvailable;
  final serverName = TextEditingController();
  final host = TextEditingController();
  final port = TextEditingController(text: '22');
  final username = TextEditingController(text: 'root');
  final password = TextEditingController();
  final passphrase = TextEditingController();
  final sudoPassword = TextEditingController();
  PrivilegeCheck? privileges;

  /// The saved account [observation] was read with.
  SshProfile? _observedAs;
  bool needsPrivilegeInput = false;
  bool get showPrivilegePrompt => needsPrivilegeInput && !isRoot;

  void _acceptPrivileges(PrivilegeCheck checked) {
    privileges = checked;
    needsPrivilegeInput = !checked.granted;
    _notify();
  }

  void recordPrivilegeFailure(SshIssue issue) {
    final status = switch (issue) {
      SshIssue.sudoPasswordRequired => PrivilegeStatus.passwordRequired,
      SshIssue.sudoAuthenticationFailed => PrivilegeStatus.authenticationFailed,
      SshIssue.sudoDenied => PrivilegeStatus.denied,
      SshIssue.sudoUnavailable => PrivilegeStatus.unavailable,
      SshIssue.sudoTerminalRequired => PrivilegeStatus.terminalRequired,
      SshIssue.invalidSudoPassword => PrivilegeStatus.invalidPassword,
      _ => null,
    };
    if (status != null) _acceptPrivileges(PrivilegeCheck(status));
  }

  Future<void> _automaticPrivileges(
    SshConnection connection,
    CancellationToken cancellation,
  ) async {
    // A rejected credential is retried only after the user submits the form.
    if (needsPrivilegeInput) return;
    stage = SshStage.checkingPrivileges;
    _notify();
    final checked = await connection.checkPrivileges(
      cancellation,
      sudoPassword: isRoot ? null : _effectiveSudoPassword,
    );
    cancellation.check();
    if (_disposed || _connection != connection) return;
    _acceptPrivileges(checked);
  }

  String _lastSudoDraft = '';
  bool get isRoot =>
      observation?.software?.facts[ServerFact.uid]?.value == '0' ||
      privileges?.status == PrivilegeStatus.root;
  bool get canCheckPrivileges =>
      stage == SshStage.connected && !runner.busy && !vaultBusy;
  String? get _effectiveSudoPassword {
    if (sudoPassword.text.isNotEmpty) return sudoPassword.text;
    if (password.text.isNotEmpty && authMethod == SshAuthMethod.password) {
      return password.text;
    }
    final profile = _vault?.profile;
    return profile?.authMethod == SshAuthMethod.password
        ? profile?.secrets[ServerSecret.sshPassword]
        : null;
  }

  List<TextEditingController> get fields => [
    serverName,
    host,
    port,
    username,
    password,
    passphrase,
    sudoPassword,
  ];
  SecretVault? _vault;
  bool initialised = false;
  bool vaultBusy = false;

  /// [vaultBusy] for the background save of observed server facts.
  bool _remembering = false;

  /// A vault write the person waits for. The background save of server
  /// facts keeps [vaultBusy] as a lock but shows no bar and keeps Back
  /// enabled (UI-42).
  bool get vaultSaving => vaultBusy && !_remembering;
  bool picking = false;
  bool get saved {
    final profile = unlocked ? _vault!.profile : null;
    if (profile == null) return false;
    final draft = _draft();
    return profile.name == draft.name &&
        profile.host == draft.host &&
        profile.port == draft.port &&
        profile.username == draft.username &&
        profile.authMethod == draft.authMethod &&
        profile.keyName == draft.keyName &&
        profile.jumpServerId == draft.jumpServerId &&
        ServerSecret.values.every(
          (key) => (profile.secrets[key] ?? '') == (draft.secrets[key] ?? ''),
        );
  }

  /// Saving the draft would close the open session: an SSH setting, not only
  /// the name, differs from the saved profile (see [save]).
  bool get saveDisconnects {
    final profile = unlocked ? _vault!.profile : null;
    return stage == SshStage.connected &&
        profile != null &&
        !profile.hasSameConnectionSettings(_draft());
  }

  bool settingsExpanded = true;
  bool replacingServer = false;
  VaultIssue? vaultError;
  SshIssue? error;
  String? keyName;
  String? _pem;
  SshAuthMethod authMethod = SshAuthMethod.password;
  SshStage stage = SshStage.idle;
  ServerObservation? observation;
  TrustedHostKey? challenge;
  Completer<bool>? _decision;
  SshConnection? _connection;
  CancellationToken? _cancellation;
  CancellationToken? _keyImport;
  CancellationToken? _incidentRead;
  ({RunnerIncidentReport report, DateTime at, String identity, int generation})?
  _incidentSnapshot;
  String? get _incidentIdentity {
    final target = profile;
    final key = target?.hostKey;
    return target == null || key == null
        ? null
        : '${target.host}:${target.port}|${key.fingerprint}';
  }

  ({RunnerIncidentReport report, DateTime at})? get runnerIncidentSnapshot {
    final snapshot = _incidentSnapshot;
    if (snapshot == null || snapshot.identity != _incidentIdentity) return null;
    return (report: snapshot.report, at: snapshot.at);
  }

  bool get incidentReading => _incidentRead != null;
  bool _incidentReadFailed = false;
  bool get incidentSshConnected => _connection != null;
  bool get incidentSnapshotStale =>
      !incidentSshConnected ||
      _incidentReadFailed ||
      needsPrivilegeInput ||
      (_incidentSnapshot != null &&
          _incidentSnapshot!.generation != _generation);

  Future<void> refreshRunnerIncidents() async {
    final connection = _connection;
    final transport = connection?.runner;
    final identity = _incidentIdentity;
    final generation = _generation;
    if (_disposed ||
        transport == null ||
        identity == null ||
        _incidentRead != null ||
        needsPrivilegeInput ||
        runner.pollingPaused) {
      return;
    }
    final cancellation = CancellationToken();
    _incidentRead = cancellation;
    _incidentReadFailed = false;
    _notify();
    try {
      final response = await transport.request(
        RunnerRequest.incidentReport(),
        cancellation,
        sudoPassword: isRoot ? null : _effectiveSudoPassword,
      );
      final report = response.incidents;
      if (!cancellation.isCancelled && _connection == connection) {
        if (response.code == 'ok' && report != null) {
          _incidentSnapshot = (
            report: report,
            at: DateTime.now(),
            identity: identity,
            generation: generation,
          );
        } else {
          _incidentReadFailed = true;
        }
      }
    } on SshFailure catch (failure) {
      if (!cancellation.isCancelled && _connection == connection) {
        recordPrivilegeFailure(failure.issue);
        _incidentReadFailed = true;
      }
    } catch (_) {
      if (!cancellation.isCancelled && _connection == connection) {
        _incidentReadFailed = true;
      }
    } finally {
      if (_incidentRead == cancellation) {
        _incidentRead = null;
        _notify();
      }
    }
  }

  void _cancelIncidentRead() {
    final read = _incidentRead;
    _incidentRead = null;
    read?.cancel();
  }

  Timer? _clock;

  /// Time source of [possiblyBanned]; replaced only in tests.
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  /// The last login this server refused (a wrong password or key), and the
  /// address it was made to. A later successful connection clears it.
  ({DateTime at, String address})? _loginRefused;
  String? get _address {
    final target = unlocked ? _vault!.profile : null;
    return target == null ? null : '${target.host}:${target.port}';
  }

  /// The connection was refused or timed out where a temporary ban of this
  /// device's address is likely: this server refused a login within the
  /// guard's ban time, or its guard is known to be active and the
  /// connection was refused. A hint, never a certainty: the server may
  /// just be down. The automatic reconnect never follows a refused login,
  /// so the app itself does not add failures to the ban count. While a job
  /// runs (a restart takes SSH down on purpose) a refusal is no such sign.
  bool get possiblyBanned => possibleBan != null;

  /// At most how long a likely ban ([possiblyBanned]) still lasts: the rest
  /// of the ban time since the refused login, or the whole ban time when
  /// only the guard's state hints at it. Null when no ban is likely.
  Duration? get possibleBan {
    final issue = error;
    if (issue != SshIssue.network && issue != SshIssue.timeout) return null;
    final guard = runner.sshGuard.state;
    // Turned off: no jail of the app's own bans anyone.
    if (guard?.phase == SshGuardPhase.disabled) return null;
    final banTime = guard?.banTime ?? const Duration(minutes: 30);
    final refused = _loginRefused;
    if (refused != null && refused.address == _address) {
      final left = banTime - clock().difference(refused.at);
      if (left > Duration.zero) return left;
    }
    return issue == SshIssue.network &&
            guard?.phase == SshGuardPhase.active &&
            !runner.hasUnfinishedJob
        ? banTime
        : null;
  }

  Timer? _reconnectTimer;
  Timer? _refreshRetry;

  /// The server's state is being read, or the read waits for a free
  /// connection: what is shown may lag behind a job that just finished.
  bool get reading => _refreshRetry != null || stage == SshStage.reading;
  bool _autoReconnect = false;
  int _reconnectAttempt = 0;
  int _generation = 0;
  bool _disposed = false;
  bool get unlocked => _vault?.isUnlocked ?? false;
  bool get busy =>
      stage == SshStage.connecting ||
      stage == SshStage.verifying ||
      stage == SshStage.reading ||
      stage == SshStage.checkingPrivileges;
  bool get editing =>
      unlocked && !busy && !runner.busy && !vaultBusy && !picking;
  bool get hasSavedProfile => unlocked && _vault!.profile != null;
  SshProfile? get profile => unlocked ? _vault?.profile : null;
  String get displayName =>
      unlocked ? _vault!.profile?.displayName ?? host.text : '';
  bool get hasKey => _pem != null;
  ServerInfo? get lastInfo => unlocked ? _vault!.profile?.lastInfo : null;
  String? get os => observation?.os ?? lastInfo?.os;
  ServerSoftwareInventory? get software =>
      observation?.software ?? lastInfo?.software;
  Map<String, dynamic>? _trafficBaseline;
  bool trafficStorageFailed = false;
  bool resettingTraffic = false;
  SettingsStore? get _trafficStore =>
      repository is SettingsStore ? repository as SettingsStore : null;
  bool get canResetTraffic => _trafficStore != null;

  /// The last parsed sample and baseline: a build reads them several times
  /// (bytes, reset time, labels), each used to parse the raw counters anew.
  (String, ServerTrafficSnapshot?)? _parsedTraffic;
  (String, ServerTrafficSnapshot?)? _parsedBaseline;
  static ServerTrafficSnapshot? _parseTraffic(
    String raw,
    (String, ServerTrafficSnapshot?)? cached,
    void Function((String, ServerTrafficSnapshot?)) store,
  ) {
    if (cached != null && cached.$1 == raw) return cached.$2;
    ServerTrafficSnapshot? parsed;
    try {
      parsed = ServerTrafficSnapshot.parse(raw);
    } on FormatException {
      parsed = null;
    }
    store((raw, parsed));
    return parsed;
  }

  ServerTrafficSnapshot? get trafficSample {
    final raw = software?.facts[ServerFact.networkTraffic]?.value;
    if (raw == null) return null;
    return _parseTraffic(raw, _parsedTraffic, (v) => _parsedTraffic = v);
  }

  ServerTrafficSnapshot? get _matchingTrafficBaseline {
    final current = trafficSample, stored = _trafficBaseline;
    if (current == null ||
        stored == null ||
        stored['identity'] != runner.identity()) {
      return null;
    }
    try {
      final baseline = _parseTraffic(
        stored['sample'] as String,
        _parsedBaseline,
        (v) => _parsedBaseline = v,
      );
      if (baseline == null) return null;
      if (baseline.bootId != current.bootId ||
          baseline.interfaces != current.interfaces ||
          current.counters.entries.any(
            (e) =>
                e.value.$1 < baseline.counters[e.key]!.$1 ||
                e.value.$2 < baseline.counters[e.key]!.$2,
          )) {
        return null;
      }
      return baseline;
    } catch (_) {
      return null;
    }
  }

  (int, int)? get trafficBytes {
    final current = trafficSample;
    if (current == null || trafficStorageFailed) return null;
    final baseline = _matchingTrafficBaseline;
    return (
      current.received - (baseline?.received ?? 0),
      current.sent - (baseline?.sent ?? 0),
    );
  }

  DateTime? get trafficResetAt => _matchingTrafficBaseline == null
      ? null
      : DateTime.tryParse(_trafficBaseline?['resetAt'] as String? ?? '');

  Future<void> resetTraffic() async {
    if (resettingTraffic ||
        stage != SshStage.connected ||
        busy ||
        runner.busy ||
        _trafficStore == null) {
      return;
    }
    resettingTraffic = true;
    _notify();
    try {
      await refresh();
      if (_disposed || stage != SshStage.connected || trafficSample == null) {
        return;
      }
      final next = <String, dynamic>{
        'identity': runner.identity(),
        'sample':
            observation!.software!.facts[ServerFact.networkTraffic]!.value!,
        'resetAt': DateTime.now().toUtc().toIso8601String(),
      };
      await _trafficStore!.writeSetting(
        'serverTrafficBaseline:$serverId',
        jsonEncode(next),
      );
      if (!_disposed) {
        _trafficBaseline = next;
        trafficStorageFailed = false;
      }
    } catch (_) {
      if (!_disposed) trafficStorageFailed = true;
    } finally {
      resettingTraffic = false;
      _notify();
    }
  }

  /// A saved server whose key was never confirmed: an action cannot connect
  /// it ([ensureConnected] never trusts a first key), only the person's own
  /// Connect can. Shown instead of letting such an action end silently.
  bool get needsFirstConnect =>
      stage == SshStage.idle && hasSavedProfile && saved && trustedKey == null;

  TrustedHostKey? get trustedKey =>
      unlocked && _sameHost(_vault!.profile?.host, host.text)
      ? _vault!.profile?.hostKey
      : null;

  /// Host names are case-insensitive and a trailing dot names the same
  /// host, so neither edit drops the pinned key; any other address change
  /// does (a new address trusts its own key on first use).
  static bool _sameHost(String? saved, String draft) {
    if (saved == null) return false;
    String canonical(String host) {
      final trimmed = host.trim().toLowerCase();
      return trimmed.endsWith('.')
          ? trimmed.substring(0, trimmed.length - 1)
          : trimmed;
    }

    return canonical(saved) == canonical(draft);
  }

  void _notify() {
    if (_disposed) return;
    _notifiedSaved = saved;
    notifyListeners();
  }

  /// [saved] as listeners last saw it.
  bool? _notifiedSaved;

  /// A keystroke or cursor move is not news for the controller's listeners
  /// (the whole catalogue and shell): only a change of [saved] is. Widgets
  /// that show the field text itself listen to [fields] directly.
  void _edited() {
    if (_disposed || saved == _notifiedSaved) return;
    _notify();
  }

  Future<void> initialise() async {
    if (vaultBusy || _disposed) return;
    vaultBusy = true;
    vaultError = null;
    final generation = _generation;
    _notify();
    try {
      final vault = _vault ?? await openVault();
      if (_disposed || generation != _generation) {
        vault.lock();
        return;
      }
      _vault = vault;
      final mode = await vault.inspect();
      if (!_disposed && generation == _generation) {
        if (!vault.isUnlocked) {
          if (mode == null) {
            await vault.create(VaultMode.system);
          } else {
            await vault.unlock();
          }
        }
        if (_disposed || generation != _generation) {
          vault.lock();
          return;
        }
        _restore();
        try {
          final value = await _trafficStore?.readSetting(
            'serverTrafficBaseline:$serverId',
          );
          _trafficBaseline = value == null
              ? null
              : Map<String, dynamic>.from(jsonDecode(value) as Map);
          if (_trafficBaseline != null) {
            ServerTrafficSnapshot.parse(_trafficBaseline!['sample'] as String);
          }
          trafficStorageFailed = false;
        } catch (_) {
          trafficStorageFailed = true;
        }
        await runner.restoreLocal();
        jumpCandidates = await repository?.listServers() ?? [];
        initialised = true;
      }
    } on VaultFailure catch (e) {
      if (!_disposed) vaultError = e.issue;
    } catch (_) {
      if (!_disposed) vaultError = VaultIssue.unavailable;
    } finally {
      vaultBusy = false;
      _notify();
      if (initialised && runner.hasUnfinishedJob && stage == SshStage.idle) {
        _autoReconnect = true;
        _scheduleReconnect();
      }
    }
  }

  void _restore() {
    final profile = _vault!.profile;
    serverName.text = profile?.name ?? '';
    host.text = profile?.host ?? '';
    port.text = '${profile?.port ?? 22}';
    username.text = profile?.username ?? 'root';
    password.text = profile?.secrets[ServerSecret.sshPassword] ?? '';
    passphrase.text = profile?.secrets[ServerSecret.keyPassphrase] ?? '';
    sudoPassword.text = profile?.secrets[ServerSecret.sudoPassword] ?? '';
    _pem = profile?.secrets[ServerSecret.privateKey];
    keyName = profile?.keyName;
    jumpServerId = profile?.jumpServerId;
    authMethod =
        profile?.authMethod ??
        (agentAvailable ? SshAuthMethod.agent : SshAuthMethod.password);
    settingsExpanded = profile == null;
  }

  void editSettings() {
    // Opening the form is independent from whether its fields are writable.
    if (!unlocked) return;
    settingsExpanded = true;
    _notify();
  }

  void closeSettings() {
    if (!unlocked || !saved) return;
    settingsExpanded = false;
    _notify();
  }

  void cancelEditing() {
    if (!editing || !hasSavedProfile) return;
    _restore();
    error = null;
    vaultError = null;
    _notify();
  }

  void setAuth(SshAuthMethod method) {
    if (!editing) return;
    authMethod = method;
    _notify();
  }

  void setJump(String? id) {
    if (!editing) return;
    jumpServerId = id;
    _notify();
  }

  Future<void> importKey() async {
    if (!editing) return;
    picking = true;
    error = null;
    final generation = _generation;
    final cancellation = CancellationToken();
    _keyImport = cancellation;
    _notify();
    ImportedPrivateKey? imported;
    try {
      final selection = picker.pick();
      unawaited(
        selection.then((late) {
          if (cancellation.isCancelled) late?.dispose();
        }, onError: (Object _) {}),
      );
      imported = await cancellation.bind(selection);
      if (_disposed || generation != _generation || imported == null) return;
      final pem = utf8.decode(imported.bytes);
      if (imported.name.toLowerCase().endsWith('.pub') ||
          pem.length > 262144 ||
          !RegExp(
            r'^-----BEGIN (OPENSSH |RSA |EC |ENCRYPTED )?PRIVATE KEY-----',
            multiLine: true,
          ).hasMatch(pem)) {
        throw const SshFailure(SshIssue.invalidKey);
      }
      _pem = pem;
      keyName = imported.name;
      passphrase.clear();
      authMethod = SshAuthMethod.privateKey;
    } catch (_) {
      if (!_disposed &&
          generation == _generation &&
          !cancellation.isCancelled) {
        error = SshIssue.invalidKey;
      }
    } finally {
      try {
        imported?.dispose();
      } finally {
        if (_keyImport == cancellation) {
          _keyImport = null;
          picking = false;
        }
        _notify();
      }
    }
  }

  void cancelKeyImport() {
    _keyImport?.cancel();
    _keyImport = null;
    picking = false;
    unawaited(picker.cancel().catchError((Object _) {}));
    _notify();
  }

  SshProfile _draft() => SshProfile(
    id: serverId,
    name: serverName.text.trim(),
    host: host.text.trim(),
    port: int.tryParse(port.text) ?? 0,
    username: username.text.trim(),
    authMethod: authMethod,
    keyName: keyName,
    jumpServerId: jumpServerId,
    hostKey: trustedKey,
    lastInfo: _sameHost(_vault!.profile?.host, host.text) ? lastInfo : null,
    secrets: {
      ...?_vault!.profile?.secrets,
      ServerSecret.sshPassword: password.text,
      ServerSecret.keyPassphrase: passphrase.text,
      ServerSecret.sudoPassword: sudoPassword.text,
      ServerSecret.privateKey: ?_pem,
    },
  );

  Future<bool> save() async {
    if (!editing) return false;
    final previous = _vault!.profile;
    error = null;
    if (!await _saveDraft()) return false;
    final profile = _vault!.profile!;
    if (previous != null && !previous.hasSameConnectionSettings(profile)) {
      disconnect();
      observation = null;
      network.clear();
    }
    settingsExpanded = false;
    _notify();
    return true;
  }

  /// Persist both recovery routes before any server mutation or final commit.
  Future<void> persistHardenProfile(SshProfile updated) async {
    final current = _vault?.profile;
    if (current == null ||
        current.id != updated.id ||
        current.host != updated.host ||
        current.hostKey == null ||
        updated.hostKey == null ||
        !current.hostKey!.matches(updated.hostKey!)) {
      throw const VaultFailure(VaultIssue.writeFailed);
    }
    vaultBusy = true;
    _notify();
    try {
      await _vault!.saveProfile(updated);
      _restore();
      settingsExpanded = false;
    } on VaultFailure catch (e) {
      vaultError = e.issue;
      rethrow;
    } finally {
      vaultBusy = false;
      _notify();
    }
  }

  /// The same saved route and pinned keys apply to both verification connections.
  Future<SshConnection> openHardenConnection(
    SshProfile target,
    CancellationToken cancellation,
  ) async {
    if (target.hostKey == null) {
      throw const SshFailure(SshIssue.hostKeyRejected);
    }
    final candidates = await repository?.listServers() ?? jumpCandidates;
    final hops = await _openRouteHops(
      target,
      candidates.map((s) => s.profile),
      cancellation,
      requireHostKeys: true,
    );
    try {
      return await connector.connect(
        target,
        cancellation: cancellation,
        jumpHosts: hops.jumps,
        verifyHostKey: (key) async => target.hostKey!.matches(key),
        verifyJumpHostKey: (hop, key) async => hop.hostKey!.matches(key),
        onDiag: (event) => syncDiag(
          'ssh_harden server=${target.id} step=${event.step.code} '
          'ms=${event.elapsedMs}'
          '${event.issue != null ? ' issue=${event.issue!.name}' : ''}'
          '${event.cause != null ? ' cause=${event.cause}' : ''}'
          '${event.osErrorCode != null ? ' os=${event.osErrorCode}' : ''}',
        ),
      );
    } finally {
      hops.close();
    }
  }

  /// Opens the vault of every jump hop on the planned route to [target] and
  /// reads the hops' current profiles, each checked against the plan (id and
  /// `jumpServerId`; with [requireHostKeys] also an already known host key).
  /// A failure or cancellation closes the vaults opened so far; on success
  /// the caller closes them with [_RouteHops.close].
  Future<_RouteHops> _openRouteHops(
    SshProfile target,
    Iterable<SshProfile> known,
    CancellationToken cancellation, {
    bool requireHostKeys = false,
  }) async {
    final route = resolveSshRoute(target, known);
    final hops = _RouteHops();
    try {
      for (final hop in route.take(route.length - 1)) {
        final vault = await repository!.openServer(hop.id);
        hops.vaults[hop.id] = vault;
        if (!vault.isUnlocked) await vault.unlock();
        final profile = vault.profile;
        if (profile == null ||
            profile.id != hop.id ||
            profile.jumpServerId != hop.jumpServerId ||
            requireHostKeys && profile.hostKey == null) {
          throw const SshFailure(SshIssue.invalidJumpRoute);
        }
        hops.jumps.add(profile);
      }
      cancellation.check();
      return hops;
    } catch (_) {
      hops.close();
      rethrow;
    }
  }

  Future<RunnerResponse> hardenRequest(
    RunnerRequest request,
    CancellationToken cancellation, {
    SshConnection? connection,
    String? password,
  }) async {
    final remote = (connection ?? _connection)?.runner;
    if (remote == null) throw const RunnerFailure(RunnerIssue.unavailable);
    return remote.request(
      request,
      cancellation,
      sudoPassword: password ?? _effectiveSudoPassword,
    );
  }

  /// A lost commit reply or process death must leave both access routes usable.
  Future<void> _recoverHardenedAccess(CancellationToken cancellation) async {
    final current = _vault!.profile!;
    final recovery = current.hardenRecovery;
    if (recovery == null) return;
    Object? failure;
    final old = current.recoveredAccess(hardened: false);
    final next = current.recoveredAccess(hardened: true);
    final candidates = current.username == next.username
        ? [next, old]
        : [old, next];
    for (final candidate in candidates) {
      SshConnection? connection;
      try {
        connection = await openHardenConnection(candidate, cancellation);
        final response = await hardenRequest(
          RunnerRequest.sshHardenStatus(recovery['jobId'] as String),
          cancellation,
          connection: connection,
          password:
              candidate.secrets[ServerSecret.sudoPassword] ??
              candidate.secrets[ServerSecret.sshPassword],
        );
        final result = response.sshHardenResult;
        if (response.code != 'ok' || result == null) {
          throw const RunnerFailure(RunnerIssue.unavailable);
        }
        final SshProfile selected;
        if (result.confirmed) {
          selected = current.recoveredAccess(hardened: true, clear: true);
        } else if (result.aborted ||
            result.phase == 'failed' ||
            result.phase == 'cancelled' ||
            result.phase == 'missing') {
          selected = current.recoveredAccess(hardened: false, clear: true);
        } else {
          selected = candidate;
        }
        if (selected.hardenRecovery == null) {
          await runner.clearHardenPending(recovery['jobId'] as String);
        }
        await persistHardenProfile(selected);
        return;
      } catch (e) {
        cancellation.check();
        failure = e;
      } finally {
        connection?.close();
      }
    }
    if (failure is SshFailure) throw failure;
    throw const SshFailure(SshIssue.network);
  }

  Future<bool> _saveDraft() async {
    if (saved) return true;
    final profile = _draft();
    if (!validSudoPassword(sudoPassword.text)) {
      error = SshIssue.invalidSudoPassword;
      _notify();
      return false;
    }
    if (!profile.valid) {
      error = SshIssue.invalidSettings;
      _notify();
      return false;
    }
    vaultBusy = true;
    vaultError = null;
    _notify();
    final generation = _generation;
    try {
      jumpCandidates = await repository?.listServers() ?? [];
      resolveSshRoute(profile, jumpCandidates.map((s) => s.profile));
      await _vault!.saveProfile(profile);
      if (_disposed || generation != _generation) return false;
      return true;
    } on SshFailure catch (e) {
      if (!_disposed && generation == _generation) error = e.issue;
    } on VaultFailure catch (e) {
      if (!_disposed && generation == _generation) vaultError = e.issue;
    } catch (_) {
      if (!_disposed && generation == _generation) {
        vaultError = VaultIssue.writeFailed;
      }
    } finally {
      vaultBusy = false;
      _notify();
    }
    return false;
  }

  /// The person's own Connect: the only path that trusts a first key.
  /// [onStarted] runs once the draft is saved and the connection itself
  /// begins: a form that waits for it may close before the network answers
  /// (an invalid draft or a failed recovery keeps it open with the error).
  Future<void> connect({VoidCallback? onStarted}) =>
      _connect(trustFirstKey: true, onStarted: onStarted);

  /// A connection an action or a refresh needs. It never trusts a first
  /// key: a server without a pinned key stays disconnected until the person
  /// connects it (background paths reach here too, e.g. a cache refresh).
  Future<bool> ensureConnected() async {
    // Why an action's connection did not open, for the log only (2026-11-28:
    // a check before publishing never reached a server's SSH and the reason
    // was not recorded).
    bool refuse(String why) {
      syncDiag('ssh_ensure server=$serverId fail=$why stage=${stage.name}');
      return false;
    }

    if (_disposed) return false;
    if (vaultBusy || picking) return refuse(vaultBusy ? 'vault' : 'picking');
    // A connection already in progress (launch, return to the app) is
    // waited out instead of failing the action that came during it.
    await _connectionSettled();
    if (_disposed) return false;
    if (stage != SshStage.connected) {
      if (!hasSavedProfile || !saved || busy || trustedKey == null) {
        return refuse(
          !hasSavedProfile || !saved
              ? 'unsaved'
              : busy
              ? 'busy'
              : 'no_key',
        );
      }
      await _connect();
    }
    if (_disposed) return false;
    if (stage != SshStage.connected) {
      return refuse('connect error=${error?.name}');
    }
    closeSettings();
    await runner.waitUntilIdle();
    return runner.connected;
  }

  /// Longest wait for a connection in progress; SSH has its own timeouts.
  static const connectionWait = Duration(minutes: 2);

  /// Returns once no connection is in progress, or when it stops for the
  /// person (host key, sudo password) and would not finish by itself.
  Future<void> _connectionSettled() async {
    bool settled() =>
        _disposed || !busy || challenge != null || needsPrivilegeInput;
    if (settled()) return;
    final done = Completer<void>();
    void check() {
      if (settled() && !done.isCompleted) done.complete();
    }

    addListener(check);
    try {
      await done.future.timeout(connectionWait, onTimeout: () {});
    } finally {
      removeListener(check);
    }
  }

  /// A tap on a lost-connection notice: the saved server is tried again
  /// first, and only a failed attempt leads to the connection settings.
  /// Like [ensureConnected] it never trusts a first key.
  Future<bool> reconnect() async {
    if (_disposed || error == null || !_retryableConnectionError) return false;
    if (stage == SshStage.connected) return true;
    if (!hasSavedProfile || !saved || busy || vaultBusy || picking) {
      return false;
    }
    if (trustedKey == null) return false;
    await _connect();
    return !_disposed && stage == SshStage.connected;
  }

  Future<bool?> connectForDeletion() async {
    if (_disposed || busy || vaultBusy || picking || runner.busy) return null;
    if (stage == SshStage.connected) return true;
    if (!hasSavedProfile || !saved) return false;
    try {
      await _connect(interactive: false).timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          disconnect();
        },
      );
      return !_disposed && stage == SshStage.connected;
    } catch (_) {
      return false;
    }
  }

  /// An explicit server replacement still requires fingerprint confirmation.
  Future<void> replaceServer() async {
    if (error != SshIssue.hostKeyChanged) return;
    await _connect(replaceServer: true);
  }

  Future<void> _connect({
    bool replaceServer = false,
    bool interactive = true,
    bool trustFirstKey = false,
    VoidCallback? onStarted,
  }) async {
    if (!editing || _connection != null) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    error = null;
    needsPrivilegeInput = false;
    replacingServer = replaceServer;
    stage = SshStage.connecting;
    final generation = _generation;
    _notify();
    final cancellation = CancellationToken();
    _cancellation = cancellation;
    final connectWatch = Stopwatch()..start();
    var currentStep = 'init';
    SshConnectDiagEvent? lastFailDiag;
    int? lastHopIndex;
    int? lastHopCount;

    String formatHop(int? hopIndex, int? hopCount) =>
        hopCount != null && hopCount > 0 && hopIndex != null
        ? ' hop=$hopIndex/$hopCount'
        : '';

    void handleTransportDiag(SshConnectDiagEvent event) {
      lastHopIndex = event.hopIndex;
      lastHopCount = event.hopCount;
      if (event.step == SshConnectStep.fail) {
        lastFailDiag = event;
        currentStep = event.failedStep?.code ?? currentStep;
        return;
      }
      currentStep = event.step.code;
      final hopPart = formatHop(event.hopIndex, event.hopCount);
      final countPart = event.count != null ? ' count=${event.count}' : '';
      syncDiag(
        'ssh_connect server=$serverId$hopPart step=${event.step.code}$countPart ms=${event.elapsedMs}',
      );
    }

    void logFailure(SshIssue issue, Object rawError) {
      final fail = lastFailDiag;
      final failedStep = fail?.failedStep?.code ?? currentStep;
      final hopPart = formatHop(
        fail?.hopIndex ?? lastHopIndex,
        fail?.hopCount ?? lastHopCount,
      );
      final cause = fail?.cause ?? _safeControllerCause(rawError);
      final osPart = fail?.osErrorCode != null
          ? ' os=${fail!.osErrorCode}'
          : '';
      final reasonPart = fail?.reasonCode != null
          ? ' code=${fail!.reasonCode}'
          : '';
      syncDiag(
        'ssh_connect fail server=$serverId$hopPart step=$failedStep '
        'issue=${issue.name} ms=${connectWatch.elapsedMilliseconds} '
        'cause=$cause$osPart$reasonPart',
      );
    }

    syncDiag(
      'ssh_connect start server=$serverId auth=${authMethod.name} '
      'hasJump=${jumpServerId != null} trustFirst=$trustFirstKey '
      'replace=$replaceServer interactive=$interactive',
    );
    _RouteHops? hops;
    try {
      if (!replaceServer && _vault!.profile?.hardenRecovery != null) {
        currentStep = 'harden_recovery';
        await _recoverHardenedAccess(cancellation);
      }
      final previous = _vault!.profile;
      currentStep = 'save_draft';
      if (!await _saveDraft()) {
        syncDiag(
          'ssh_connect fail server=$serverId step=save_draft '
          'issue=${error?.name ?? vaultError?.name ?? 'unknown'} '
          'ms=${connectWatch.elapsedMilliseconds}',
        );
        return;
      }
      cancellation.check();
      onStarted?.call();
      final profile = _vault!.profile!;
      currentStep = 'route_hops';
      jumpCandidates = await repository?.listServers() ?? [];
      hops = await _openRouteHops(
        profile,
        jumpCandidates.map((s) => s.profile),
        cancellation,
      );
      final jumps = hops.jumps;
      // The observation belongs to the account it was read with. The
      // hardening wizard saves the new account before reconnecting, so the
      // vault alone cannot tell that a root observation is stale.
      if (previous != null && !previous.hasSameConnectionSettings(profile) ||
          _observedAs != null &&
              !_observedAs!.hasSameConnectionSettings(profile)) {
        observation = null;
        network.clear();
      }
      currentStep = 'transport';
      final connection = await connector.connect(
        replaceServer ? profile.withHostKey(null) : profile,
        cancellation: cancellation,
        jumpHosts: jumps,
        onDiag: handleTransportDiag,
        verifyJumpHostKey: (jump, key) => _verifyKey(
          jump,
          key,
          hops!.vaults[jump.id]!,
          cancellation,
          isJump: true,
          interactive: interactive,
          trustFirstKey: trustFirstKey,
          connectWatch: connectWatch,
        ),
        verifyHostKey: (key) => _verifyKey(
          profile,
          key,
          _vault!,
          cancellation,
          replaceServer: replaceServer,
          interactive: interactive,
          trustFirstKey: trustFirstKey,
          connectWatch: connectWatch,
        ),
      );
      lastHopIndex = null;
      lastHopCount = null;
      if (_disposed || generation != _generation || cancellation.isCancelled) {
        logFailure(SshIssue.cancelled, const SshFailure(SshIssue.cancelled));
        connection.close();
        return;
      }
      _connection = connection;
      unawaited(
        connection.done.then(
          (_) => _ended(connection),
          onError: (Object _) => _ended(connection),
        ),
      );
      currentStep = 'privileges';
      syncDiag(
        'ssh_connect server=$serverId step=privileges_start ms=${connectWatch.elapsedMilliseconds}',
      );
      await _automaticPrivileges(connection, cancellation);
      syncDiag(
        'ssh_connect server=$serverId step=privileges_ok '
        'status=${privileges?.status.name ?? 'skipped'} '
        'ms=${connectWatch.elapsedMilliseconds}',
      );
      currentStep = 'observe';
      stage = SshStage.reading;
      _notify();
      syncDiag(
        'ssh_connect server=$serverId step=observe_start ms=${connectWatch.elapsedMilliseconds}',
      );
      final next = await connection.observe(
        cancellation,
        useSudo: privileges?.granted == true && !isRoot,
        sudoPassword: _effectiveSudoPassword,
      );
      syncDiag(
        'ssh_connect server=$serverId step=observe_ok ms=${connectWatch.elapsedMilliseconds}',
      );
      if (_disposed ||
          generation != _generation ||
          cancellation.isCancelled ||
          _connection != connection) {
        logFailure(SshIssue.cancelled, const SshFailure(SshIssue.cancelled));
        return;
      }
      observation = next;
      _observedAs = profile;
      if (next.privilegeIssue case final issue?) recordPrivilegeFailure(issue);
      network.accept(next.network);
      stage = SshStage.connected;
      settingsExpanded = false;
      syncDiag(
        'ssh_connect connected server=$serverId ms=${connectWatch.elapsedMilliseconds}',
      );
      await _remember(next);
      if (_disposed || generation != _generation || _connection != connection) {
        return;
      }
      runner.connectionReady();
      unawaited(refreshRunnerIncidents());
      _autoReconnect = false;
      _reconnectAttempt = 0;
      _loginRefused = null;
    } on SshFailure catch (e) {
      logFailure(e.issue, e);
      if (!_disposed && generation == _generation) {
        error = e.issue;
        if ((e.issue, _address) case (
          SshIssue.authentication,
          final String address,
        )) {
          _loginRefused = (at: clock(), address: address);
        }
        _connection?.close();
        _connection = null;
      }
    } catch (e) {
      logFailure(SshIssue.network, e);
      if (!_disposed && generation == _generation) {
        error = SshIssue.network;
        _connection?.close();
        _connection = null;
      }
    } finally {
      hops?.close();
      if (!_disposed && generation == _generation) {
        if (_connection == null) {
          stage = SshStage.idle;
          settingsExpanded = true;
        }
        decide(false);
        challenge = null;
        verifyingProfile = null;
        _decision = null;
        replacingServer = false;
        _notify();
        if (_connection == null) _scheduleReconnect();
      }
    }
  }

  static String _safeControllerCause(Object error) => switch (error) {
    SshFailure(:final issue) => 'SshFailure(${issue.name})',
    VaultFailure(:final issue) => 'VaultFailure(${issue.name})',
    RunnerFailure(:final issue) => 'RunnerFailure(${issue.name})',
    TimeoutException() => 'TimeoutException',
    FormatException() => 'FormatException',
    StateError() => 'StateError',
    ArgumentError() => 'ArgumentError',
    UnsupportedError() => 'UnsupportedError',
    _ => 'UnexpectedError',
  };

  Future<bool> _verifyKey(
    SshProfile profile,
    TrustedHostKey key,
    SecretVault vault,
    CancellationToken cancellation, {
    bool replaceServer = false,
    bool isJump = false,
    bool interactive = true,
    bool trustFirstKey = false,
    Stopwatch? connectWatch,
  }) async {
    cancellation.check();
    if (profile.hostKey != null && !replaceServer) {
      if (!profile.hostKey!.matches(key)) {
        throw SshFailure(
          isJump ? SshIssue.jumpHostKeyChanged : SshIssue.hostKeyChanged,
        );
      }
      return true;
    }
    // No key is pinned for this address yet: trust on first use (owner
    // decision 2026-11-26), only on the person's own Connect. Replacing an
    // already trusted key still waits for the person's confirmation.
    if (!interactive || (!replaceServer && !trustFirstKey)) {
      throw const SshFailure(SshIssue.hostKeyRejected);
    }
    if (replaceServer) {
      stage = SshStage.verifying;
      verifyingProfile = profile;
      challenge = key;
      _decision = Completer<bool>();
      _notify();
      syncDiag(
        'ssh_connect server=$serverId${isJump ? ' jump=true' : ''} '
        'step=host_key_prompt ms=${connectWatch?.elapsedMilliseconds ?? 0}',
      );
      final accepted = await cancellation.bind(_decision!.future);
      cancellation.check();
      syncDiag(
        'ssh_connect server=$serverId${isJump ? ' jump=true' : ''} '
        'step=host_key_decision accepted=$accepted '
        'ms=${connectWatch?.elapsedMilliseconds ?? 0}',
      );
      challenge = null;
      verifyingProfile = null;
      _decision = null;
      if (!accepted) return false;
    }
    try {
      await vault.saveProfile(profile.withHostKey(key));
    } catch (_) {
      throw const SshFailure(SshIssue.trustSaveFailed);
    }
    cancellation.check();
    if (replaceServer) {
      _incidentSnapshot = null;
      observation = null;
      network.clear();
      if (!isJump) onServerReplaced?.call('${profile.host}|${key.fingerprint}');
    }
    stage = SshStage.connecting;
    _notify();
    return true;
  }

  void _ended(SshConnection connection) {
    if (_disposed || _connection != connection) return;
    _connection = null;
    _cancelIncidentRead();
    runner.disconnected();
    privileges = null;
    if (!busy) {
      stage = SshStage.idle;
      error = SshIssue.disconnected;
      _notify();
    }
    if (runner.hasUnfinishedJob && !runner.pollingPaused) {
      _autoReconnect = true;
      if (!busy) _scheduleReconnect();
    }
  }

  bool get _retryableConnectionError =>
      error == null ||
      error == SshIssue.disconnected ||
      error == SshIssue.network ||
      error == SshIssue.timeout;

  void _scheduleReconnect() {
    if (!_autoReconnect ||
        _disposed ||
        _reconnectTimer != null ||
        runner.pollingPaused ||
        !runner.hasUnfinishedJob ||
        !unlocked ||
        !hasSavedProfile ||
        profile?.hostKey == null ||
        !saved ||
        !_retryableConnectionError ||
        needsPrivilegeInput ||
        stage == SshStage.connected) {
      return;
    }
    final attempt = _reconnectAttempt++;
    final seconds = min(1 << (attempt > 5 ? 5 : attempt), 30);
    final delay =
        reconnectDelay?.call(attempt) ??
        Duration(
          milliseconds: seconds * 1000 + Random().nextInt(seconds * 200 + 1),
        );
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (!_autoReconnect ||
          _disposed ||
          !runner.hasUnfinishedJob ||
          stage != SshStage.idle ||
          busy ||
          vaultBusy ||
          picking) {
        if (_autoReconnect &&
            !_disposed &&
            runner.hasUnfinishedJob &&
            stage == SshStage.idle) {
          _scheduleReconnect();
        }
        return;
      }
      unawaited(_connect(interactive: false));
    });
  }

  void decide(bool accept) {
    if (_decision?.isCompleted == false) _decision!.complete(accept);
  }

  Future<void> checkPrivileges() async {
    final connection = _connection;
    if (!canCheckPrivileges || connection == null) return;
    if (!validSudoPassword(_effectiveSudoPassword)) {
      _acceptPrivileges(const PrivilegeCheck(PrivilegeStatus.invalidPassword));
      _notify();
      return;
    }
    // Persist the separate password using the same encrypted profile store.
    // Connection fields are restored in the collapsed card, so this cannot
    // apply an unsaved address while an old SSH session remains open.
    final generation = _generation;
    stage = SshStage.checkingPrivileges;
    privileges = null;
    error = null;
    _notify();
    if (!await _saveDraft()) {
      if (!_disposed && generation == _generation) {
        stage = _connection == connection ? SshStage.connected : SshStage.idle;
        _notify();
      }
      return;
    }
    if (_disposed || generation != _generation) return;
    if (_connection != connection) {
      stage = SshStage.idle;
      error = SshIssue.disconnected;
      _notify();
      return;
    }
    final cancellation = CancellationToken();
    _cancellation = cancellation;
    final secret = _effectiveSudoPassword;
    stage = SshStage.checkingPrivileges;
    privileges = null;
    error = null;
    _notify();
    try {
      final checked = await connection.checkPrivileges(
        cancellation,
        sudoPassword: isRoot ? null : secret,
      );
      if (_disposed || generation != _generation) return;
      _acceptPrivileges(checked);
      if (checked.granted) {
        stage = SshStage.reading;
        _notify();
        final next = await connection.observe(
          cancellation,
          useSudo: checked.status != PrivilegeStatus.root,
          sudoPassword: secret,
        );
        if (_disposed || generation != _generation) return;
        observation = next;
        _observedAs = _vault?.profile;
        if (next.privilegeIssue case final issue?) {
          recordPrivilegeFailure(issue);
        }
        network.accept(next.network);
        await _remember(next);
      }
      if (!_disposed && generation == _generation) {
        stage = SshStage.connected;
        runner.connectionReady();
        unawaited(refreshRunnerIncidents());
      }
    } on SshFailure catch (e) {
      if (!_disposed && generation == _generation) error = e.issue;
      connection.close();
      if (_connection == connection) _connection = null;
      privileges = null;
    } catch (_) {
      if (!_disposed && generation == _generation) error = SshIssue.network;
      connection.close();
      if (_connection == connection) _connection = null;
      privileges = null;
    } finally {
      if (!_disposed && generation == _generation) {
        if (_connection == null) stage = SshStage.idle;
        _notify();
      }
    }
  }

  /// [fresh] re-reads installed program versions: after an install or
  /// update the connection's cached versions are stale.
  Future<void> refresh({bool fresh = false}) async {
    final connection = _connection;
    if (connection == null || !unlocked) return;
    if (busy || runner.busy || vaultBusy) {
      // Asked right after a server job, while the connection is still in
      // use: read once it is free instead of dropping the request.
      _refreshRetry ??= Timer(const Duration(seconds: 2), () {
        _refreshRetry = null;
        if (!_disposed) unawaited(refresh(fresh: fresh));
      });
      return;
    }
    final generation = _generation;
    final cancellation = CancellationToken();
    _cancellation = cancellation;
    stage = SshStage.reading;
    error = null;
    _notify();
    try {
      await _automaticPrivileges(connection, cancellation);
      stage = SshStage.reading;
      _notify();
      final next = await connection.observe(
        cancellation,
        useSudo: privileges?.granted == true && !isRoot,
        sudoPassword: _effectiveSudoPassword,
        fresh: fresh,
      );
      if (!_disposed &&
          generation == _generation &&
          !cancellation.isCancelled) {
        observation = next;
        if (next.privilegeIssue case final issue?) {
          recordPrivilegeFailure(issue);
        }
        network.accept(next.network);
        stage = SshStage.connected;
        await _remember(next);
        runner.connectionReady();
        unawaited(refreshRunnerIncidents());
      }
    } on SshFailure catch (e) {
      if (!_disposed && generation == _generation) error = e.issue;
      connection.close();
      if (_connection == connection) _connection = null;
    } catch (_) {
      if (!_disposed && generation == _generation) error = SshIssue.network;
      connection.close();
      if (_connection == connection) _connection = null;
    } finally {
      if (!_disposed && generation == _generation) {
        if (_connection == null) stage = SshStage.idle;
        _notify();
      }
    }
  }

  void disconnect() {
    _cancelIncidentRead();
    _autoReconnect = false;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    runner.disconnected();
    _generation++;
    _cancellation?.cancel();
    _connection?.close();
    _connection = null;
    privileges = null;
    needsPrivilegeInput = false;
    decide(false);
    _decision = null;
    challenge = null;
    verifyingProfile = null;
    replacingServer = false;
    stage = SshStage.idle;
    error = null;
    _notify();
  }

  bool _sameAddresses(List<IpAddress>? a, List<IpAddress> b) {
    if (a == null) return false;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _sameSoftware(ServerSoftwareInventory? a, ServerSoftwareInventory? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.facts.length != b.facts.length) return false;
    for (final entry in a.facts.entries) {
      final bVal = b.facts[entry.key];
      if (bVal == null ||
          bVal.status != entry.value.status ||
          bVal.value != entry.value.value) {
        return false;
      }
    }
    if (a.components.length != b.components.length) return false;
    for (var i = 0; i < a.components.length; i++) {
      final ca = a.components[i];
      final cb = b.components[i];
      if (ca.component != cb.component || ca.presence != cb.presence) {
        return false;
      }
    }
    return true;
  }

  Future<void> _remember(ServerObservation next) async {
    final profile = _vault!.profile;
    if (profile == null) return;
    final current = profile.lastInfo;
    final nextPublic = List<IpAddress>.unmodifiable(
      next.network.addresses
          .where((address) => address.addressClass == AddressClass.external)
          .map((address) => address.address),
    );
    if (current != null &&
        current.os == next.os &&
        current.architecture == next.architecture &&
        _sameSoftware(current.software, next.software) &&
        _sameAddresses(current.publicAddresses, nextPublic)) {
      return;
    }
    vaultBusy = true;
    _remembering = true;
    try {
      await _vault!.saveProfile(
        profile.withInfo(
          ServerInfo(
            os: next.os,
            architecture: next.architecture,
            observedAt: next.network.observedAt,
            software: next.software,
            publicAddresses: nextPublic,
          ),
        ),
      );
    } on VaultFailure catch (e) {
      if (!_disposed) vaultError = e.issue;
    } catch (_) {
      if (!_disposed) vaultError = VaultIssue.writeFailed;
    } finally {
      vaultBusy = false;
      _remembering = false;
      _notify();
    }
  }

  Future<void> deleteProfile() async {
    if (!editing || _connection != null) return;
    vaultBusy = true;
    vaultError = null;
    final generation = _generation;
    _notify();
    try {
      await _vault!.saveProfile(null);
      if (!_disposed && generation == _generation) {
        _restore();
        network.clear();
        observation = null;
      }
    } on VaultFailure catch (e) {
      if (!_disposed) vaultError = e.issue;
    } finally {
      vaultBusy = false;
      _notify();
    }
  }

  void lock() {
    _incidentSnapshot = null;
    if (picking) cancelKeyImport();
    disconnect();
    _vault?.lock();
    _pem = null;
    keyName = null;
    observation = null;
    for (final field in fields) {
      field.clear();
    }
    network.clear();
    _notify();
  }

  @override
  void dispose() {
    _refreshRetry?.cancel();
    runner.removeListener(_notify);
    runner.dispose();
    _disposed = true;
    lock();
    _clock?.cancel();
    for (final field in fields) {
      field.dispose();
    }
    super.dispose();
  }
}

/// The jump hops of one planned route: their current profiles and the open
/// vaults those were read from.
class _RouteHops {
  final jumps = <SshProfile>[];
  final vaults = <String, SecretVault>{};

  void close() {
    for (final vault in vaults.values) {
      vault.lock();
    }
  }
}
