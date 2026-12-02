import '../runner/xray_upgrade_view.dart';
import '../drag_select_list.dart';
import '../busy_reason.dart';
import '../catalog_selection.dart';
import '../onboarding/onboarding_route.dart';
import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../network/ip_diagnostics_controller.dart';
import 'server_detail_view.dart';
import 'client_egress_card.dart';
import 'protocol_removal.dart';
import 'server_catalog_controller.dart';
import 'ssh_controller.dart';
import 'ssh_panel.dart';
import '../vpn/vpn_controller.dart';
import '../vpn/inbounds_panel.dart';
import '../vpn/awg_panel.dart';
import '../vpn/tt_panel.dart';
import '../vpn/awg_existing_panel.dart';
import '../vpn/adopt_resource.dart';
import '../vpn/vpn_plan_view.dart';
import 'server_service_mode_view.dart';
import '../sync/restored_cache_refresh.dart';
import 'package:antirkn_domain/antirkn_domain.dart';

class ServerCatalog extends StatefulWidget {
  const ServerCatalog({
    required this.controller,
    required this.motion,
    this.vpn,
    this.selection,
    this.diagnostics,
    this.cacheRefresh,
    this.header,
    super.key,
  });
  final ServerCatalogController controller;
  final MotionPreference motion;
  final VpnController? vpn;
  final CatalogSelection? selection;
  final IpDiagnosticsController? diagnostics;
  final RestoredCacheRefresh? cacheRefresh;

  /// The list page's title row; the detail page shows its own.
  final Widget? header;

  static Future<void> deleteSelected(
    BuildContext context,
    ServerCatalogController controller,
    CatalogSelection selection,
    VpnController? vpn,
  ) async {
    final chosen = controller.servers
        .where((s) => selection.ids.contains(s.id))
        .toList();
    if (chosen.isEmpty || controller.loading) return;
    final l = AppLocalizations.of(context);
    final accepted = await confirmCatalogDeletion(
      context,
      explanation: l.sshDeleteHelp,
      names: chosen.map((s) => s.profile.displayName).toList(),
      confirmKey: 'ssh-delete-confirm',
    );
    if (!accepted || !context.mounted) return;
    void notice(String message) => ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
    // The same gate as any VPN change: a background reconcile is awaited
    // and connection checks, which only read the VPN workspace, never hold
    // a deletion.
    String? vpnBlock() => vpn == null
        ? null
        : busyReason(l, vpn: vpn) ??
              (vpn.hasRunning ? l.uiRemoveProtocolBusy : null);
    await vpn?.waitForBackgroundReconcile();
    if (!context.mounted) return;
    if (vpnBlock() case final reason?) return notice(reason);
    var result = await controller.deleteServers(
      chosen,
      hasDependents: (id) =>
          vpn != null &&
          (vpn.hasPendingRevocation(id) || vpn.hasLocalServerState(id)),
    );
    if (result case ServerDeletionBlocked(
      reason: ServerDeletionBlock.dependents,
    )) {
      if (!context.mounted) return;
      final forget = await showDialog<bool>(
        context: context,
        builder: (context) => AppFormDialog(
          title: Text(l.catalogForgetServerTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.catalogForgetServerWarning),
              if (controller.servers.any(
                (server) =>
                    !chosen.any((s) => s.id == server.id) &&
                    chosen.any((s) => s.id == server.profile.jumpServerId),
              )) ...[
                const SizedBox(height: AppLayout.gap),
                Text(l.catalogForgetServerJumpWarning),
              ],
              const SizedBox(height: AppLayout.gap),
              for (final server in chosen) Text(server.profile.displayName),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.sshCancel),
            ),
            AppDangerButton(
              key: const ValueKey('ssh-forget-local-confirm'),
              onPressed: () {
                AppHaptics.deleted();
                Navigator.pop(context, true);
              },
              child: Text(l.catalogForgetServerAction),
            ),
          ],
        ),
      );
      if (forget != true || !context.mounted) return;
      await vpn?.waitForBackgroundReconcile();
      if (!context.mounted) return;
      if (vpnBlock() case final reason?) return notice(reason);
      final ids = chosen.map((server) => server.id).toSet();
      result = await controller.forgetServersLocally(
        ids,
        abandonVpnState: () async =>
            vpn == null || await vpn.forgetServersLocally(ids),
      );
    }
    if (result is ServerDeletionDeleted) selection.exit();
    if (!context.mounted) return;
    String name(String id) => controller.serverDisplayName(id);
    switch (result) {
      case ServerDeletionDeleted():
        return;
      case ServerDeletionBlocked(
        reason: ServerDeletionBlock.unsavedEdits,
        :final serverId?,
      ):
        notice(l.catalogDeleteServerUnsaved(name(serverId)));
      case ServerDeletionBlocked(:final serverId?):
        notice(l.catalogDeleteServerBusy(name(serverId)));
      case ServerDeletionBlocked():
        notice(l.uiBusyChanges);
      case ServerDeletionChanged():
        notice(l.catalogDeleteServersChanged);
      case ServerDeletionFailed(:final issue):
        notice(vaultIssueLabel(l, issue));
    }
  }

  @override
  State<ServerCatalog> createState() => _ServerCatalogState();
}

class _ServerCatalogState extends State<ServerCatalog> {
  final _legacyPassword = TextEditingController();
  final ownSelection = CatalogSelection();
  final inboundSelection = CatalogSelection();
  final inboundPanel = GlobalKey<InboundsPanelState>();
  CatalogSelection get selection => widget.selection ?? ownSelection;
  @override
  void dispose() {
    _legacyPassword.dispose();
    ownSelection.dispose();
    inboundSelection.dispose();
    super.dispose();
  }

  final navigation = GlobalKey<NavigatorState>();
  bool containerOpen = false;
  VoidCallback? closeContainer;
  bool _closeScheduled = false;
  Widget? _detail;
  SshController? _detailSession;

  Widget _content(
    BuildContext context, {
    bool detail = false,
    VoidCallback? onBack,
  }) {
    final c = widget.controller;
    final l = AppLocalizations.of(context);
    if (detail && c.selected != null) {
      final session = c.selected!;
      final vpn = widget.vpn;
      // The saved host: a draft being typed in the SSH form does not reach
      // the protocol panels (the form no longer notifies per keystroke, and
      // the runner has no connection while the settings are open).
      final host = session.profile?.host ?? session.host.text.trim();
      final managed =
          vpn?.workspace.inbounds
              .where((r) => r.serverId == c.selectedId && !r.deleted)
              .toList() ??
          <VlessInbound>[];
      final external = [
        for (final panel in session.runner.panels)
          for (final value in panel['inbounds'] as List)
            if (!managed.any(
              (r) =>
                  (r.spec['adoption'] as Map?)?['sourceId'] ==
                          '${value['id']}' &&
                      (r.spec['adoption'] as Map?)?['panelPort'] ==
                          panel['port'] ||
                  value['name'] ==
                      'AntiRKN:${vpn?.workspace.resourceWorkspaceId(r.serverId)}:${r.id}',
            ))
              value,
      ];
      final awgManaged =
          vpn?.workspace.awgInterfaces
              .where((r) => r.serverId == c.selectedId && !r.deleted)
              .toList() ??
          <AwgInterface>[];
      final awgExternal =
          (session.runner.awgDiscovery?['resources'] as List? ?? [])
              .whereType<Map>()
              .where(
                (item) => !hasAdoptedSource(
                  awgManaged.map((r) => r.spec),
                  item['id'] as String,
                ),
              )
              .toList();
      String serverName(String id) => c.serverDisplayName(vpnServerId(id));
      return ServerDetailView(
        key: ObjectKey(session),
        session: session,
        clientEgress: ClientEgressCard(
          controller: session.runner,
          catalog: c,
          vpn: vpn,
          motion: widget.motion,
        ),
        vpn: vpn,
        coreUpgrade: vpn == null
            ? null
            : XrayUpgradeView(runner: session.runner, vpn: vpn, host: host),
        diagnostics: widget.diagnostics,
        motion: widget.motion,
        onBack: onBack ?? c.showList,
        clientCount: vpn?.clientCountOn(c.selectedId!) ?? 0,
        plans: vpn == null
            ? null
            // The overview's activity list reports jobs; a bare bar under
            // it named nothing (owner, 2026-11-26). Errors stay.
            : VpnPlanView(
                controller: vpn,
                serverName: serverName,
                showProgress: false,
              ),
        sections: vpn == null
            ? const []
            : [
                ServerProtocolSection(
                  name: 'VLESS',
                  selection: inboundSelection,
                  selectionActions: () =>
                      inboundPanel.currentState?.selectionActions() ??
                      const SizedBox.shrink(),
                  selectionEnabled:
                      !vpn.busy &&
                      !vpn.hasRunning &&
                      !session.runner.busy &&
                      !session.runner.actionPending &&
                      managed.length + external.length > 0,
                  onRemove: () => removeServerProtocol(
                    context,
                    session,
                    vpn,
                    'vless',
                    'VLESS',
                  ),
                  // The page's banner shows the work; the plan view keeps
                  // the errors (UI-40).
                  plans: VpnPlanView(
                    controller: vpn,
                    serverName: serverName,
                    showProgress: false,
                  ),
                  jobTarget: c.selectedId!,
                  count: managed.length + external.length,
                  detected: session.runner.panelDetected,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      EgressBehindNotices(catalog: c, serverId: c.selectedId!),
                      InboundsPanel(
                        key: inboundPanel,
                        selectionInHeader: true,
                        selection: inboundSelection,
                        controller: vpn,
                        runner: session.runner,
                        serverHost: host,
                        serverId: c.selectedId!,
                        serverName: serverName,
                        network: session.network,
                        motion: widget.motion,
                      ),
                    ],
                  ),
                ),
                ServerProtocolSection(
                  name: 'AmneziaWG',
                  onRemove: () => removeServerProtocol(
                    context,
                    session,
                    vpn,
                    'amneziawg',
                    'AmneziaWG',
                  ),
                  // The page's banner shows the work; the plan view keeps
                  // the errors (UI-40).
                  plans: VpnPlanView(
                    controller: vpn,
                    serverName: serverName,
                    showProgress: false,
                  ),
                  jobTarget: awgTarget(c.selectedId!),
                  count: awgManaged.length + awgExternal.length,
                  detected:
                      session.runner.presence(VpnComponent.amneziaWg) ==
                          ComponentPresence.detected ||
                      awgExternal.isNotEmpty,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AwgPanel(
                        controller: vpn,
                        runner: session.runner,
                        serverHost: host,
                        serverId: c.selectedId!,
                        network: session.network,
                        motion: widget.motion,
                      ),
                      const SizedBox(height: AppLayout.gap),
                      AwgExistingPanel(
                        controller: vpn,
                        serverId: c.selectedId!,
                        serverHost: host,
                        runner: session.runner,
                        motion: widget.motion,
                      ),
                    ],
                  ),
                ),
                ServerProtocolSection(
                  name: 'TrustTunnel',
                  onRemove: () => removeServerProtocol(
                    context,
                    session,
                    vpn,
                    'trusttunnel',
                    'TrustTunnel',
                  ),
                  // The page's banner shows the work; the plan view keeps
                  // the errors (UI-40).
                  plans: VpnPlanView(
                    controller: vpn,
                    serverName: serverName,
                    showProgress: false,
                  ),
                  jobTarget: ttTarget(c.selectedId!),
                  count: vpn.workspace.ttEndpoints
                      .where((r) => r.serverId == c.selectedId && !r.deleted)
                      .length,
                  detected:
                      session.runner.presence(VpnComponent.trustTunnel) ==
                      ComponentPresence.detected,
                  child: TtPanel(
                    key: ValueKey('tt-${c.selectedId}'),
                    controller: vpn,
                    serverId: c.selectedId!,
                    runner: session.runner,
                    picker: c.picker,
                    network: session.network,
                    motion: widget.motion,
                  ),
                ),
              ],
      );
    }
    return DragSelectList(
      selection: selection,
      ids: c.servers.map((s) => s.id).toList(),
      enabled: !c.blocking,
      builder: (scroll, item) => RefreshIndicator(
        onRefresh: () async {
          await c.refresh();
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          controller: scroll,
          key: const PageStorageKey('server-list'),
          slivers: [
            SliverPadding(
              padding: AppLayout.screenPadding(context),
              sliver: SliverMainAxisGroup(
                slivers: [
                  // Selection collapses the add button; the rows in view stay
                  // where they are.
                  AppAnchoredSliver(
                    child: CatalogNormalContent(
                      selection: selection,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AppSpotlightTarget(
                            id: GuideTargets.addServer,
                            child: FilledButton.icon(
                              key: const ValueKey('server-add'),
                              onPressed: c.blocking
                                  ? null
                                  : () {
                                      c.add();
                                    },
                              icon: const Icon(Icons.add),
                              label: Text(l.addServer),
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                      ),
                    ),
                  ),
                  SliverList.list(
                    children: [
                      AppSectionHeading(
                        title: l.uiMyServers,
                        count: c.servers.length,
                      ),
                      if (widget.cacheRefresh case final refresh?)
                        RestoredCacheNotice(refresh: refresh),
                      // A fixed slot: the bar of a background refresh must not move
                      // the list under the pointer (UI-63).
                      SizedBox(
                        height: 4,
                        child: c.loading ? const AppProgressBar() : null,
                      ),
                      if (c.error case final issue?) ...[
                        AppNotice(
                          message: vaultIssueLabel(l, issue),
                          error: true,
                          action: OutlinedButton(
                            onPressed: c.loading ? null : c.load,
                            child: Text(l.vaultRetry),
                          ),
                        ),
                      ],
                      if (c.needsLegacyPassword)
                        SectionCard(
                          title: l.migrateConnection,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(l.migrateConnectionHelp),
                              const SizedBox(height: AppLayout.gap),
                              TextField(
                                controller: _legacyPassword,
                                obscureText: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                decoration: InputDecoration(
                                  labelText: l.vaultPassword,
                                ),
                              ),
                              FilledButton(
                                onPressed: c.loading
                                    ? null
                                    : () async {
                                        final password = _legacyPassword.text;
                                        _legacyPassword.clear();
                                        await c.load(password: password);
                                      },
                                child: Text(l.migrateConnection),
                              ),
                            ],
                          ),
                        ),
                      if (c.servers.isEmpty && !c.loading)
                        AppEmptyState(
                          title: l.noServers,
                          message: l.noServersHelp,
                          icon: Icons.dns_outlined,
                        ),
                      Card.filled(
                        child: AppAnimatedCollection(
                          motion: widget.motion,
                          items: {
                            for (final server in c.servers)
                              server.id: item(
                                server.id,
                                AppOpenContainer(
                                  motion: widget.motion,
                                  onClosed: () {
                                    containerOpen = false;
                                    closeContainer = null;
                                    c.showList();
                                  },
                                  openBuilder: (context, close) {
                                    closeContainer = close;
                                    return ListenableBuilder(
                                      listenable: Listenable.merge([
                                        c,
                                        widget.vpn,
                                      ]),
                                      builder: (context, _) {
                                        if (c.selected == null) {
                                          final route = ModalRoute.of(context);
                                          // One close per deselection, not one
                                          // callback per rebuild while it animates.
                                          if (!_closeScheduled) {
                                            _closeScheduled = true;
                                            WidgetsBinding.instance
                                                .addPostFrameCallback((_) {
                                                  _closeScheduled = false;
                                                  if (mounted &&
                                                      containerOpen &&
                                                      c.selected == null &&
                                                      route?.isCurrent ==
                                                          true) {
                                                    close();
                                                  }
                                                });
                                          }
                                          return _detail ??
                                              const SizedBox.shrink();
                                        }
                                        _detail = _content(
                                          context,
                                          detail: true,
                                          onBack: close,
                                        );
                                        return _detail!;
                                      },
                                    );
                                  },
                                  closedBuilder: (context, openContainer) => RepaintBoundary(
                                    child: Padding(
                                      padding: EdgeInsets.zero,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          border: Border(
                                            // No divider above the first row
                                            // instead of a transparent one (UI-59).
                                            top: server.id == c.servers.first.id
                                                ? BorderSide.none
                                                : BorderSide(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .outlineVariant,
                                                  ),
                                          ),
                                        ),
                                        child: Material(
                                          type: MaterialType.transparency,
                                          clipBehavior: Clip.hardEdge,
                                          child: AppSpotlightTarget(
                                            id: server.id == c.servers.first.id
                                                ? GuideTargets.firstServer
                                                : 'server-${server.id}',
                                            child: ListTile(
                                              key: ValueKey(
                                                'server-${server.id}',
                                              ),
                                              selected:
                                                  selection.active &&
                                                  selection.ids.contains(
                                                    server.id,
                                                  ),
                                              leading: CatalogSelectionLeading(
                                                active: selection.active,
                                                selected: selection.ids
                                                    .contains(server.id),
                                                checkboxKey: ValueKey(
                                                  'server-select-${server.id}',
                                                ),
                                                onChanged: c.blocking
                                                    ? null
                                                    : (_) => selection.toggle(
                                                        server.id,
                                                      ),
                                                child: AppIconTile(
                                                  text: server
                                                      .profile
                                                      .displayName
                                                      .trim()
                                                      .characters
                                                      .take(2)
                                                      .toString()
                                                      .toUpperCase(),
                                                ),
                                              ),
                                              title: Text(
                                                server.profile.displayName,
                                              ),
                                              subtitle: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    [
                                                      ?c.osFor(server.id),
                                                      server.profile.host,
                                                    ].join(' · '),
                                                  ),
                                                  const SizedBox(height: 5),
                                                  SshStageStatus(
                                                    c.stageFor(server.id),
                                                  ),
                                                  if (widget.vpn?.serviceModeOf(
                                                        server.id,
                                                      )
                                                      case final mode?)
                                                    Padding(
                                                      padding:
                                                          const EdgeInsets.only(
                                                            top: 6,
                                                          ),
                                                      child: ServiceModeBadge(
                                                        key: ValueKey(
                                                          'server-service-mode-'
                                                          '${server.id}',
                                                        ),
                                                        mode: mode,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                              trailing: selection.active
                                                  ? null
                                                  : const Icon(
                                                      Icons.chevron_right,
                                                    ),
                                              onTap: c.blocking
                                                  ? null
                                                  : selection.active
                                                  ? () => selection.toggle(
                                                      server.id,
                                                    )
                                                  : () {
                                                      containerOpen = true;
                                                      c.select(server.id);
                                                      openContainer();
                                                    },
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => NavigatorPopHandler<void>(
    enabled: AppPageVisibility.of(context),
    onPopWithResult: (_) => navigation.currentState?.maybePop(),
    child: Navigator(
      key: navigation,
      onGenerateRoute: (_) =>
          MaterialPageRoute<void>(builder: (context) => _catalogue(context)),
    ),
  );

  Widget _catalogue(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.controller, selection, widget.vpn]),
    builder: (context, _) {
      final selected = widget.controller.selected != null;
      if (selected && !containerOpen) {
        _detailSession = widget.controller.selected;
        _detail = _content(context, detail: true);
      } else if (_detailSession != null &&
          widget.controller.sessionFor(_detailSession!.serverId) !=
              _detailSession) {
        _detail = null;
        _detailSession = null;
      }
      return AppPageSwitch(
        index: selected && !containerOpen ? 1 : 0,
        depth: selected && !containerOpen ? 1 : 0,
        motion: widget.motion,
        children: [
          if (widget.header == null)
            _content(context)
          else
            Column(
              children: [
                widget.header!,
                Expanded(child: _content(context)),
              ],
            ),
          containerOpen
              ? const SizedBox.shrink()
              : _detail ?? const SizedBox.shrink(),
        ],
      );
    },
  );
}
