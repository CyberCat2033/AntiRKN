import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

import 'egress_follower.dart';

import '../network/address_availability.dart';
import '../network/ip_diagnostics_controller.dart';
import '../network/network_controller.dart';
import 'ssh_controller.dart';

class ServerCatalogController extends ChangeNotifier {
  ServerCatalogController({
    required this.repository,
    required this.connector,
    required this.picker,
    required this.reader,
    this.agentAvailable = false,
    this.diagnostics,
  });
  final ServerRepository repository;
  final SshConnector connector;
  final PrivateKeyFilePicker picker;
  final NetworkInventoryReader reader;
  final bool agentAvailable;

  /// Shown next to the addresses each session offers for its services.
  final IpDiagnosticsController? diagnostics;
  final _sessions = <String, SshController>{};

  /// Wired to the VPN layer: a session confirmed that its server is a
  /// different (reinstalled) machine now.
  void Function(String serverId, String identity)? onServerReplaced;

  /// Wired to the VPN layer: the session of a server was closed (and the
  /// server deleted, when [deleted]); its disposed runner must be let go.
  void Function(String serverId, {required bool deleted})? onSessionClosed;

  /// Wired to [egressFollower]: an inbound edit on a server succeeded.
  void Function(String serverId)? onInboundsChanged;

  /// Keeps exits issued from catalog inbounds on their current link.
  EgressFollower? egressFollower;

  /// The client exit of [id] as last read on this device: the open
  /// session's, else its runner journal's. Never connects.
  Future<Map<String, dynamic>?> cachedEgress(String id) async {
    final live = _sessions[id]?.runner.egress;
    if (live != null) return live;
    final journal = repository is RunnerJournalStore
        ? await (repository as RunnerJournalStore).readRunnerJournal(id)
        : null;
    if (journal == null) return null;
    final egress = decodeRunnerObject(journal)['egress'];
    return egress is Map ? Map<String, dynamic>.from(egress) : null;
  }

  void _close(String id, {bool deleted = false}) {
    final session = _sessions.remove(id);
    if (session == null) return;
    session.removeListener(_sessionChanged);
    session.dispose();
    session.network.dispose();
    onSessionClosed?.call(id, deleted: deleted);
  }

  List<SavedServer> servers = [];
  String? selectedId;
  bool loading = false;

  /// [loading] of a list already shown (returning to the catalogue, a sync
  /// reload): it keeps other writes out but must not block taps (UI-63).
  bool refreshing = false;

  /// Whether the catalogue UI waits for [load]: only the first load and
  /// writes block it, a background refresh does not.
  bool get blocking => loading && !refreshing;
  VaultIssue? error;
  bool _disposed = false;
  SshController? get selected => _sessions[selectedId];
  SshController? sessionFor(String id) => _sessions[id];
  String serverDisplayName(String id) {
    final sessionName = _sessions[id]?.displayName.trim();
    if (sessionName != null && sessionName.isNotEmpty) return sessionName;
    return servers
            .where((server) => server.id == id)
            .firstOrNull
            ?.profile
            .displayName ??
        id;
  }

  bool get needsLegacyPassword => repository.needsLegacyPassword;
  bool get hasUnsavedEdits => _sessions.values.any(
    (s) =>
        !s.saved &&
        (s.hasSavedProfile ||
            s.host.text.trim().isNotEmpty ||
            s.serverName.text.trim().isNotEmpty),
  );
  bool get hasActiveWork =>
      loading ||
      _sessions.values.any(
        (s) => s.busy || s.runner.busy || s.vaultBusy || s.picking,
      );

  bool get diagnosticsConflict =>
      hasActiveWork ||
      _sessions.values.any(
        (s) =>
            s.runner.pending != null || s.runner.jobs.any((j) => !j.terminal),
      );

  void disconnectForDiagnostics() {
    for (final session in _sessions.values) {
      session.disconnect();
    }
  }

  Future<void> load({String? password}) async {
    if (loading || _disposed) return;
    loading = true;
    refreshing = servers.isNotEmpty && password == null && error == null;
    error = null;
    notifyListeners();
    try {
      if (!needsLegacyPassword || password != null) {
        try {
          await repository.migrateLegacy(password: password);
        } on VaultFailure catch (e) {
          error = e.issue;
        } catch (_) {
          error = VaultIssue.unavailable;
        }
      }
      final next = await repository.listServers();
      if (!_disposed) {
        servers = next;
        for (final session in _sessions.values) {
          session.updateJumpCandidates(next);
        }
      }
    } on VaultFailure catch (e) {
      error = e.issue;
    } catch (_) {
      error = VaultIssue.unavailable;
    } finally {
      loading = false;
      refreshing = false;
      if (!_disposed) notifyListeners();
    }
  }

  void add() => select(repository.newServerId());

  Future<void> refresh() async {
    await load();
    if (_disposed) return;
    final connectedSessions = _sessions.values
        .where((s) => s.stage == SshStage.connected)
        .toList();
    if (connectedSessions.isEmpty) return;
    var next = 0;
    final workers = connectedSessions.length < 4 ? connectedSessions.length : 4;
    await Future.wait(
      List.generate(workers, (_) async {
        while (next < connectedSessions.length) {
          if (_disposed) return;
          final session = connectedSessions[next++];
          await session.refresh();
          if (_disposed) return;
          if (!session.runner.busy) {
            await session.runner.refresh(prepare: true);
          }
        }
      }),
    );
  }

  /// Open saved sessions for revocation without moving away from the catalogue.
  Future<bool?> connectForDeletion(String id) async {
    if (_disposed || loading) return null;
    if (!servers.any((s) => s.id == id)) return false;
    var session = _sessions[id];
    if (session == null) {
      session = _open(id);
      await session.initialise();
    }
    if (_disposed) return null;
    return session.connectForDeletion();
  }

  Future<bool> connectForAction(String id) async {
    if (_sessions[id] == null) await connectForDeletion(id);
    return await _sessions[id]?.runner.ensureReady() == true;
  }

  Future<void> deleteServers(
    List<SavedServer> expected, {
    required bool Function(String) canDelete,
  }) async {
    if (loading || _disposed) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      for (final server in expected) {
        final s = _sessions[server.id];
        if (!canDelete(server.id) ||
            s != null &&
                (s.stage != SshStage.idle ||
                    s.runner.busy ||
                    s.vaultBusy ||
                    s.picking ||
                    !s.saved)) {
          throw const VaultFailure(VaultIssue.busy);
        }
      }
      await repository.deleteServers(expected);
      for (final server in expected) {
        _close(server.id, deleted: true);
      }
      servers = await repository.listServers();
    } on VaultFailure catch (e) {
      error = e.issue;
    } catch (_) {
      error = VaultIssue.writeFailed;
    } finally {
      loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Deletes refreshed saved records after local VPN state has deliberately
  /// abandoned them. This path never opens an SSH connection.
  Future<void> forgetServersLocally(
    Set<String> ids, {
    required Future<bool> Function() abandonVpnState,
  }) async {
    if (loading || _disposed || ids.isEmpty) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final current = await repository.listServers();
      final affected = {
        ...ids,
        for (final server in current)
          if (ids.contains(server.profile.jumpServerId)) server.id,
      };
      if (!await abandonVpnState()) {
        throw const VaultFailure(VaultIssue.writeFailed);
      }
      final selected = current
          .where((server) => ids.contains(server.id))
          .toList();
      if (selected.isNotEmpty) {
        await repository.deleteServers(selected, detachJumpReferences: true);
      }
      for (final id in affected) {
        _close(id, deleted: ids.contains(id));
      }
      if (affected.contains(selectedId)) selectedId = null;
      servers = await repository.listServers();
      for (final session in _sessions.values) {
        session.updateJumpCandidates(servers);
      }
    } on VaultFailure catch (e) {
      error = e.issue;
    } catch (_) {
      error = VaultIssue.writeFailed;
    } finally {
      loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  void select(String id) {
    if (_disposed || blocking) return;
    selectedId = id;
    final previous = _sessions[id];
    if (previous != null &&
        previous.stage == SshStage.idle &&
        !previous.vaultBusy &&
        !previous.picking) {
      _close(id);
    }
    if (!_sessions.containsKey(id)) {
      _open(id).initialise();
    }
    notifyListeners();
  }

  /// A registered session of [id]; the caller initialises it.
  SshController _open(String id) {
    late final SshController session;
    session = SshController(
      repository: repository,
      serverId: id,
      openVault: () => repository.openServer(id),
      connector: connector,
      picker: picker,
      agentAvailable: agentAvailable,
      network: NetworkController(
        reader: reader,
        diagnostics: diagnostics == null
            ? null
            : AddressDiagnostics(
                controller: diagnostics!,
                profile: () => session.profile,
              ),
      ),
    );
    session.onServerReplaced = (identity) =>
        onServerReplaced?.call(id, identity);
    session.runner.onInboundsChanged = () => onInboundsChanged?.call(id);
    _sessions[id] = session;
    session.addListener(_sessionChanged);
    return session;
  }

  void _sessionChanged() {
    if (!_disposed) notifyListeners();
  }

  Future<void> showList() async {
    selected?.closeSettings();
    selectedId = null;
    notifyListeners();
    await load();
    if (_disposed) return;
    // Active connections remain attached to their own server while browsing.
    for (final id in _sessions.keys.toList()) {
      final session = _sessions[id]!;
      if (!servers.any((s) => s.id == id) &&
          !session.busy &&
          !session.hasSavedProfile) {
        _close(id);
      }
    }
  }

  SshStage stageFor(String id) => _sessions[id]?.stage ?? SshStage.idle;
  String? osFor(String id) =>
      _sessions[id]?.os ??
      servers.where((s) => s.id == id).firstOrNull?.profile.lastInfo?.os;

  @override
  void dispose() {
    _disposed = true;
    for (final c in _sessions.values) {
      c.removeListener(_sessionChanged);
      c.dispose();
      c.network.dispose();
    }
    super.dispose();
  }
}
