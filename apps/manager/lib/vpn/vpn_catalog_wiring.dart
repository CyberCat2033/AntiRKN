import 'package:antirkn_domain/antirkn_domain.dart';

import '../ssh/server_catalog_controller.dart';
import '../ssh/ssh_controller.dart';
import 'vpn_controller.dart';

/// Why VPN work cannot use [target]'s server through [session] right now,
/// or null when it can. The single source for both the remote and its
/// blocker; SSH failures keep their own issue as `ssh:<issue>`.
String? vpnRemoteIssue(SshController? session, String target) {
  final runner = session?.runner;
  if (session == null ||
      runner == null ||
      runner.transport() == null ||
      runner.identity() == null) {
    if (session?.challenge != null) return 'ssh:hostKeyChanged';
    if (session?.needsPrivilegeInput == true) {
      return 'ssh:sudoPasswordRequired';
    }
    if (session?.error case final issue?) return 'ssh:${issue.name}';
    return 'vpn_connection';
  }
  if (runner.busy) return 'vpn_runner_busy';
  if (!runner.installed) return 'vpn_runner_not_ready';
  if (!isAwgTarget(target) &&
      !isTtTarget(target) &&
      (runner.panelAccess == null || runner.panelVerifiedAt == null)) {
    // Only a refused login or a panel without access needs the person. A
    // kept access that is not checked yet (the session came back, the
    // panels were read again) is being checked, not a login to ask for.
    if (runner.panelLoginRequired || runner.panelAccess == null) {
      return 'vpn_panel_login';
    }
    if (runner.panelIssue == null) return 'vpn_panel_checking';
    return vpnPanelIssue(runner.panelIssue);
  }
  return null;
}

/// How a [VpnController] reaches the servers of a [ServerCatalogController]:
/// the callbacks the app passes, kept here so the end-to-end tests drive the
/// same wiring instead of stubs that can disagree with it (RU 2026-12-02:
/// `remote`, `remoteIssue` and `serverIds` come from three sources, and
/// only their disagreement left a saved inbound unsent).
final class VpnCatalogWiring {
  VpnCatalogWiring({required this.catalog, required this.vpn});

  /// Read on each call: the app creates both after this wiring.
  final ServerCatalogController? Function() catalog;
  final VpnController? Function() vpn;

  Iterable<String> serverIds() =>
      catalog()?.servers.expand(
        (s) => [s.id, awgTarget(s.id), ttTarget(s.id)],
      ) ??
      const <String>[];

  String? remoteIssue(String id) =>
      vpnRemoteIssue(catalog()?.sessionFor(vpnServerId(id)), id);

  VpnRemote? remote(String id) {
    final server = vpnServerId(id);
    final session = catalog()?.sessionFor(server);
    final runner = session?.runner;
    final controller = vpn();
    if (runner != null && controller != null) {
      controller.bindRunner(
        server,
        runner,
        () =>
            !runner.hasUnfinishedJob &&
            runner.selected == null &&
            runner.pending == null,
      );
    }
    if (vpnRemoteIssue(session, id) != null) return null;
    final identity = runner!.identity()!;
    return VpnRemote(
      transport: runner.transport()!,
      panelId: (isAwgTarget(id) || isTtTarget(id))
          ? controller!.workspace.id
          : runner.panelAccess!.id,
      observationKey:
          '$identity|${runner.panelVerifiedAt?.toIso8601String()}|${identityHashCode(runner.installation)}',
      identity: identity,
      password: runner.password(),
      onSshFailure: runner.accessFailure,
    );
  }

  Future<bool> connectForAction(String id) async =>
      await catalog()?.connectForAction(id) == true;

  Future<bool> ensurePanel(String id) async =>
      await catalog()?.sessionFor(id)?.runner.ensurePanelReady() == true;

  /// Checks the 3x-ui panel of [id] again over its open connection, never
  /// connecting: null when there is none or the runner is busy, so the
  /// automatic send neither opens SSH nor counts a check it did not make.
  Future<bool?> recheckPanel(String id) async {
    final runner = catalog()?.sessionFor(id)?.runner;
    if (runner == null ||
        !runner.connected ||
        runner.busy ||
        runner.backgroundBusy) {
      return null;
    }
    // True from [RunnerController.ensurePanelReady] is a ready runner; the
    // panel passed only when it is verified.
    return await runner.ensurePanelReady() && runner.panelVerifiedAt != null;
  }

  Future<void> waitForRunner(String id) async =>
      await catalog()?.sessionFor(id)?.runner.waitUntilIdle();

  Future<bool?> connectForDeletion(String id) async {
    final servers = catalog();
    return servers == null ? false : await servers.connectForDeletion(id);
  }
}
