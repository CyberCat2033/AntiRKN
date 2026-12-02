import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../network/ip_diagnostics_controller.dart';
import '../protocol_icon.dart';
import '../catalog_selection.dart';
import '../runner/component_installation_view.dart';
import '../runner/component_updates_controller.dart';
import '../runner/device_upgrade_checks.dart';
import '../runner/runner_panel.dart';
import 'server_about_view.dart';
import 'server_reboot_view.dart';
import 'server_activity.dart';
import 'server_busy_banner.dart';
import 'server_service_mode_view.dart';
import 'ssh_controller.dart';
import 'ssh_harden_wizard.dart';
import 'ssh_panel.dart';
import '../vpn/vpn_controller.dart';

class ServerProtocolSection {
  const ServerProtocolSection({
    required this.name,
    required this.count,
    required this.child,
    this.detected = false,
    this.onRemove,
    this.selection,
    this.selectionEnabled = true,
    this.selectionActions,
    this.plans,
    this.jobTarget,
  });
  final String name;

  /// The VPN target whose job view this tab shows; while that job runs, its
  /// bar stands for the tab's work instead of [ServerBusyBanner]'s.
  final String? jobTarget;

  /// The plan and error view of this tab; replaces [ServerDetailView.plans]
  /// so its progress yields to the tab's own job view (UI-40).
  final Widget? plans;
  final int count;
  final bool detected;
  final Widget child;
  final Future<bool> Function()? onRemove;
  final CatalogSelection? selection;
  final bool selectionEnabled;
  final Widget Function()? selectionActions;
}

class ServerDetailView extends StatefulWidget {
  const ServerDetailView({
    required this.session,
    required this.motion,
    this.vpn,
    this.onBack,
    this.diagnostics,
    this.protocols,
    this.sections = const [],
    this.plans,
    this.coreUpgrade,
    this.clientEgress,
    this.clientCount = 0,
    super.key,
  });
  final SshController session;
  final MotionPreference motion;
  final VpnController? vpn;
  final VoidCallback? onBack;
  final IpDiagnosticsController? diagnostics;
  final Widget? protocols, plans, coreUpgrade, clientEgress;
  final List<ServerProtocolSection> sections;
  final int clientCount;
  @override
  State<ServerDetailView> createState() => _ServerDetailViewState();
}

/// Pages: 0 overview, 1 SSH access, 2 updates, 3 about, then one per
/// protocol section. Recent activity lives on the overview (no page).
const _aboutPage = 3, _firstProtocolPage = 4;

class _ServerDetailViewState extends State<ServerDetailView> {
  int selected = 0;
  final visited = <int>{0};
  final workingProtocols = <int>{};
  final protocolJobs = <int, String>{};

  /// The device's connection checks around a 3x-ui, TrustTunnel or
  /// AmneziaWG update of this server. Registered while the server is open,
  /// whatever page shows: an update can start from any of them.
  DeviceUpgradeChecks _deviceChecks(
    CancellationToken token,
    VoidCallback changed,
  ) => DeviceUpgradeChecks(
    runner: widget.session.runner,
    vpn: widget.vpn!,
    // The saved host, as the protocol panels get it (server_catalog).
    host: widget.session.profile?.host ?? widget.session.host.text.trim(),
    token: token,
    changed: changed,
  );

  void _offerDeviceChecks() {
    if (widget.vpn != null) widget.session.runner.deviceChecks = _deviceChecks;
  }

  void _withdrawDeviceChecks(SshController session) {
    // Tear-offs of one method on one object are equal, not identical.
    if (session.runner.deviceChecks == _deviceChecks) {
      session.runner.deviceChecks = null;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_keepAccessPage);
    _keepAccessPage();
    _offerDeviceChecks();
  }

  @override
  void didUpdateWidget(ServerDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_keepAccessPage);
      widget.session.addListener(_keepAccessPage);
      _keepAccessPage();
    }
    if (oldWidget.session != widget.session || oldWidget.vpn != widget.vpn) {
      _withdrawDeviceChecks(oldWidget.session);
      _offerDeviceChecks();
    }
  }

  @override
  void dispose() {
    widget.session.removeListener(_keepAccessPage);
    _withdrawDeviceChecks(widget.session);
    super.dispose();
  }

  /// A server that needs a connection shows the access page; keep it built
  /// afterwards so its drafts survive (outside build, which stays pure).
  void _keepAccessPage() {
    final c = widget.session;
    if (!c.hasSavedProfile || c.challenge != null) visited.add(1);
  }

  /// An install is read from the runner, not from this page: it survives
  /// leaving the page, and a finished one stays busy until the inventory
  /// read after it shows the protocol (no second "Install?" meanwhile).
  bool protocolBusy(int index) {
    final c = widget.session, section = widget.sections[index];
    final component = protocolComponent(section.name);
    return workingProtocols.contains(index) ||
        c.runner.jobs.any((j) => j.id == protocolJobs[index] && !j.terminal) ||
        c.runner.installing(component) ||
        (!section.detected &&
            c.reading &&
            c.runner.installSucceeded(component));
  }

  Future<void> removeProtocol(int index) async {
    if (protocolBusy(index)) return;
    setState(() => workingProtocols.add(index));
    try {
      final submitted = await widget.sections[index].onRemove!();
      if (submitted && widget.session.runner.selected != null) {
        protocolJobs[index] = widget.session.runner.selected!.id;
      }
    } finally {
      if (mounted) setState(() => workingProtocols.remove(index));
    }
  }

  Future<void> openProtocol(int index) async {
    if (protocolBusy(index)) return;
    final section = widget.sections[index];
    if (section.detected) {
      open(_firstProtocolPage + index);
      return;
    }
    final l = AppLocalizations.of(context);
    final install = await showDialog<bool>(
      context: context,
      builder: (context) => AppFormDialog(
        title: Text('${l.softwareInstall} · ${section.name}'),
        content: Text(l.uiInstallProtocolHelp),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.runnerNotNow),
          ),
          AppSpotlightTarget(
            id: 'protocol-install',
            child: FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.softwareInstall),
            ),
          ),
        ],
      ),
    );
    // The install may have started while the question was open.
    if (!mounted || install != true || protocolBusy(index)) return;
    final c = widget.session;
    c.closeSettings();
    setState(() => workingProtocols.add(index));
    try {
      await c.runner.installOrUpdate(protocolComponent(section.name));
    } finally {
      if (mounted) {
        setState(() {
          workingProtocols.remove(index);
          if (c.runner.selected != null && !c.runner.selected!.terminal) {
            protocolJobs[index] = c.runner.selected!.id;
          }
        });
      }
    }
    final componentPlan = c.runner.componentPlan;
    final panelPlan = c.runner.panelPlan;
    final blocked = componentPlan != null && !componentPlan.canApply
        ? !componentPlan.supported
              ? l.protocolPrerequisites
              : componentPlan.state == 'current'
              ? l.protocolCurrent
              : componentPlan.state == 'incompatible'
              ? l.runnerIncompatible
              : l.protocolExisting
        : panelPlan != null && !panelPlan.canApply
        ? !panelPlan.supported
              ? l.componentsPrerequisites
              : !panelPlan.portAvailable
              ? l.componentsPortBusy
              : l.componentsExisting
        : null;
    if (mounted &&
        (blocked != null ||
            c.runner.error != null ||
            c.runner.responseCode != null && c.runner.responseCode != 'ok')) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            blocked ??
                (c.runner.responseCode != null && c.runner.responseCode != 'ok'
                    ? runnerCodeLabel(l, c.runner.responseCode!)
                    : runnerIssueLabel(l, c.runner.error!)),
          ),
        ),
      );
    }
  }

  /// Back during IP diagnostics is their explicit cancel (the page stays so
  /// the cancelled result is visible). Returns whether it was consumed.
  bool _cancelDiagnostics() {
    if (!(widget.diagnostics?.busy ?? false)) return false;
    widget.diagnostics!.stop();
    return true;
  }

  /// IP diagnostics keep running in the background: switching section never
  /// silently stops them (the About page shows their progress again).
  void open(int index) {
    if (index == 1) {
      widget.session.editSettings();
    } else {
      widget.session.closeSettings();
    }
    setState(() {
      selected = index;
      visited.add(index);
    });
  }

  Future<void> refresh() async {
    if (widget.diagnostics?.busy ?? false) return;
    if (!await widget.session.ensureConnected()) return;
    await widget.session.refresh();
    await widget.session.runner.refresh(prepare: true);
    if (widget.session.runner.installed && widget.session.runner.connected) {
      await widget.session.runner.awgRequest('awg_discover');
    }
  }

  Widget page(String id, List<Widget> children) => RefreshIndicator(
    onRefresh: refresh,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      key: PageStorageKey('${widget.session.serverId}-$id'),
      padding: AppLayout.screenPadding(context),
      // Full width, like the other top-level pages (clients, servers).
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ],
    ),
  );
  int updateCount(ComponentUpdatesController? updates) {
    if (updates == null) return 0;
    final versions = <String, String>{};
    for (final component
        in widget.session.software?.components ?? <ComponentObservation>[]) {
      for (final installation in component.installations) {
        if (installation.version?.value case final version?) {
          if (installationReleaseKey(component.component, installation)
              case final key?) {
            versions[key] = version;
          }
        }
      }
    }
    return availableUpdates(updates, versions).length;
  }

  Widget overview(BuildContext context) {
    final c = widget.session, l = AppLocalizations.of(context);
    final connected = c.stage == SshStage.connected;
    final updates = updateCount(ComponentUpdatesScope.of(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card.filled(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    AppIconTile(
                      size: 52,
                      text: c.displayName.characters
                          .take(2)
                          .toString()
                          .toUpperCase(),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.os ?? l.server,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            c.host.text,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                          ),
                          const SizedBox(height: 6),
                          // The same stage as the collapsed card, so a
                          // connection shows what it is doing now.
                          SshStageStatus(c.stage),
                          if (widget.vpn case final vpn?)
                            ListenableBuilder(
                              listenable: vpn,
                              builder: (context, _) =>
                                  switch (vpn.serviceModeOf(c.serverId)) {
                                    null => const SizedBox.shrink(),
                                    final mode => Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: ServiceModeBadge(
                                        key: const ValueKey(
                                          'server-overview-service-mode',
                                        ),
                                        mode: mode,
                                      ),
                                    ),
                                  },
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                AppActionRow(
                  children: [
                    // Connect is the only primary action of a disconnected
                    // server; Disconnect and Cancel stay tonal.
                    AppSpotlightTarget(
                      id: 'server-connect',
                      child:
                          (c.busy || connected
                          ? FilledButton.tonalIcon
                          : FilledButton.icon)(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                            ),
                            key: ValueKey(
                              c.busy
                                  ? 'ssh-cancel'
                                  : connected
                                  ? 'ssh-disconnect'
                                  : 'ssh-connect',
                            ),
                            onPressed: c.busy || connected
                                ? () {
                                    c.disconnect();
                                  }
                                : c.editing
                                ? () {
                                    c.connect();
                                  }
                                : null,
                            icon: const Icon(Icons.key_outlined),
                            label: Text(
                              c.busy
                                  ? l.sshCancel
                                  : connected
                                  ? l.sshDisconnect
                                  : l.sshConnect,
                            ),
                          ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('server-ssh-access'),
                      onPressed: () => open(1),
                      child: Text(l.uiSshAccess),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Divider(height: 1),
                const SizedBox(height: 16),
                Row(
                  children: [
                    _Count(
                      value:
                          '${widget.sections.where((s) => s.count > 0 || s.detected).length}',
                      label: l.uiProtocols,
                    ),
                    const SizedBox(
                      height: 40,
                      child: VerticalDivider(width: 20),
                    ),
                    _Count(value: '${widget.clientCount}', label: l.vpnUsers),
                    const SizedBox(
                      height: 40,
                      child: VerticalDivider(width: 20),
                    ),
                    _Count(value: '$updates', label: l.uiUpdatesShort),
                  ],
                ),
              ],
            ),
          ),
        ),
        if ((widget.session.isRoot ||
                widget.session.profile?.hardenRecovery != null) &&
            widget.session.stage == SshStage.connected) ...[
          const SizedBox(height: 16),
          // The shared notice instead of a card tinted by alpha (UI-57).
          AppNotice(
            icon: Icons.security_outlined,
            title: l.sshHardenBannerTitle,
            message: l.sshHardenBannerSubtitle,
            margin: EdgeInsets.zero,
            action: FilledButton.tonal(
              onPressed: () => showSshHardenWizard(context, widget.session),
              child: Text(l.sshHardenBannerAction),
            ),
          ),
        ],
        const SizedBox(height: 24),
        AppTwoColumn(
          first: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppSectionHeading(title: l.uiProtocols),
              LayoutBuilder(
                builder: (context, constraints) {
                  final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                  final columns = constraints.maxWidth >= 740
                      ? 3
                      : constraints.maxWidth >= 300 && scale < 1.5
                      ? 2
                      : 1;
                  final width =
                      (constraints.maxWidth - (columns - 1) * 12) / columns;
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (var i = 0; i < widget.sections.length; i++)
                        SizedBox(
                          width: width,
                          child: AppSpotlightTarget(
                            id: 'protocol-${widget.sections[i].name.toLowerCase()}',
                            child: _ProtocolTile(
                              section: widget.sections[i],
                              motion: widget.motion,
                              busy: protocolBusy(i),
                              queued: widget.session.runner.queuedInstalls
                                  .contains(
                                    protocolComponent(widget.sections[i].name),
                                  ),
                              onTap: () => openProtocol(i),
                              onRemove:
                                  widget.sections[i].onRemove == null ||
                                      !widget.sections[i].detected
                                  ? null
                                  : () => removeProtocol(i),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              if (widget.sections.isEmpty && widget.protocols != null)
                widget.protocols!,
            ],
          ),
          second: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppSettingsSection(
                title: l.uiMaintenance,
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.system_update_alt),
                      title: Text(l.uiUpdatesShort),
                      subtitle: Text(
                        updates > 0
                            ? l.softwareUpdateAvailable
                            : l.uiUpdatesHelp,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => open(2),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    ListTile(
                      key: const ValueKey('server-about'),
                      leading: const Icon(Icons.info_outline),
                      title: Text(l.uiServerAbout),
                      subtitle: Text(l.uiServerAboutSummary),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => open(_aboutPage),
                    ),
                  ],
                ),
              ),
              ServerActivitySection(
                runner: widget.session.runner,
                motion: widget.motion,
              ),
            ],
          ),
        ),
        if (widget.plans != null)
          AppAnimatedSize(motion: widget.motion, child: widget.plans!),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.session,
      widget.session.runner,
      // The header shows the typed host and, for a new server, its name.
      widget.session.host,
      ...widget.sections.map((s) => s.selection),
    ]),
    builder: (context, _) {
      final c = widget.session, l = AppLocalizations.of(context);
      final active = AppPageVisibility.of(context);
      if (!c.initialised) {
        final issue = c.vaultError;
        if (c.vaultBusy || issue == null) {
          return const Center(child: AppProgressRing());
        }
        // Opening the vault failed: never leave an endless spinner without a
        // way back or a retry.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppPageHeader(
              leading: IconButton(
                key: const ValueKey('server-list-back'),
                tooltip: l.uiBack,
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back),
              ),
              title: Text(c.displayName),
            ),
            Padding(
              padding: const EdgeInsets.all(AppLayout.gap),
              child: Semantics(
                liveRegion: true,
                child: AppNotice(
                  key: const ValueKey('server-vault-error'),
                  message: vaultIssueLabel(l, issue),
                  error: true,
                  action: TextButton.icon(
                    key: const ValueKey('server-vault-retry'),
                    onPressed: c.initialise,
                    icon: const Icon(Icons.refresh),
                    label: Text(l.runnerRetry),
                  ),
                ),
              ),
            ),
          ],
        );
      }
      final requiresConnection = !c.hasSavedProfile || c.challenge != null;
      final index = requiresConnection ? 1 : selected;
      final section = index >= _firstProtocolPage
          ? widget.sections[index - _firstProtocolPage]
          : null;
      final selecting = section?.selection?.active == true;
      // Pages built so far plus the shown one; build itself never mutates
      // [visited].
      final built = {...visited, index};
      final titles = [
        c.displayName,
        l.uiSshAccess,
        l.uiComponentUpdates,
        l.uiServerAbout,
        ...widget.sections.map((s) => s.name),
      ];
      return PopScope(
        canPop: !active,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || !active || c.vaultSaving || c.picking) return;
          final selection = index >= _firstProtocolPage
              ? widget.sections[index - _firstProtocolPage].selection
              : null;
          if (selection?.active == true) {
            selection!.exit();
            return;
          }
          if (_cancelDiagnostics()) return;
          if (index == 0 || (index == 1 && requiresConnection)) {
            widget.onBack?.call();
          } else {
            open(0);
          }
        },
        child: Column(
          children: [
            if (selecting)
              AppPageHeader(
                key: const ValueKey('inbound-selection-toolbar'),
                title: CatalogTitle(
                  selection: section!.selection!,
                  title: section.name,
                ),
                actions: [
                  if (section.selectionActions != null)
                    section.selectionActions!(),
                ],
              )
            else
              AppPageHeader(
                leading: AppSpotlightTarget(
                  // The guide leads back to the overview, not to the list.
                  id: index == 0 || (index == 1 && requiresConnection)
                      ? 'server-list-back'
                      : 'server-back',
                  child: IconButton(
                    key: const ValueKey('server-list-back'),
                    tooltip: l.uiBack,
                    onPressed: c.vaultSaving || c.picking
                        ? null
                        : index == 0 || (index == 1 && requiresConnection)
                        ? widget.onBack
                        : () {
                            if (_cancelDiagnostics()) return;
                            final selection = index >= _firstProtocolPage
                                ? widget
                                      .sections[index - _firstProtocolPage]
                                      .selection
                                : null;
                            if (selection?.active == true) {
                              selection!.exit();
                            } else {
                              open(0);
                            }
                          },
                    icon: const Icon(Icons.arrow_back),
                  ),
                ),
                title: Text(titles[index]),
                actions: [
                  if (index >= _firstProtocolPage &&
                      widget.sections[index - _firstProtocolPage].selection !=
                          null &&
                      !widget
                          .sections[index - _firstProtocolPage]
                          .selection!
                          .active)
                    IconButton(
                      key: const ValueKey('inbound-edit'),
                      tooltip: l.catalogEdit,
                      onPressed:
                          widget
                              .sections[index - _firstProtocolPage]
                              .selectionEnabled
                          ? widget
                                .sections[index - _firstProtocolPage]
                                .selection!
                                .start
                          : null,
                      icon: const Icon(Icons.edit_outlined),
                    ),
                ],
              ),
            // A banner leads to the page that shows the issue; on that page
            // it would repeat it (UI-44).
            if (c.error != null && index != 1)
              AppSpotlightTarget(
                id: 'server-error',
                child: ListTile(
                  leading: Icon(
                    Icons.error_outline,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: Text(sshIssueLabel(l, c.error!)),
                  // A lost connection is tried again first; the settings
                  // open only when that fails.
                  onTap: c.busy
                      ? null
                      : () async {
                          if (await c.reconnect() || !mounted) return;
                          open(1);
                        },
                ),
              ),
            if (c.showPrivilegePrompt && index != 1)
              AppSpotlightTarget(
                id: 'server-privileges',
                child: ListTile(
                  leading: const Icon(Icons.lock_outline),
                  title: Text(
                    c.privileges == null
                        ? l.privilegesUnknown
                        : privilegeStatusLabel(l, c.privileges!.status),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => open(1),
                ),
              ),
            // Closing the failure on its page removes this banner (UI-43).
            if (index != 2 &&
                (c.runner.error != null || c.runner.failedJob != null))
              ListTile(
                key: const ValueKey('runner-attention'),
                leading: Icon(
                  Icons.error_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: Text(switch (c.runner.failedJob) {
                  final job? => runnerJobTitle(l, job.kind),
                  null => l.runnerAttention,
                }),
                subtitle: Text(switch (c.runner.failedJob) {
                  final job? => runnerStateLabel(l, job.status),
                  null => runnerIssueLabel(l, c.runner.error!),
                }),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(2),
              ),
            // The overview and the access page show the connection
            // themselves; every page reports what it waits for.
            ServerBusyBanner(
              session: c,
              vpn: widget.vpn,
              motion: widget.motion,
              showConnection: index > 1,
              jobTarget: index >= _firstProtocolPage
                  ? widget.sections[index - _firstProtocolPage].jobTarget
                  : null,
              onOpenAccess: () => open(1),
            ),
            Expanded(
              child: AppPageSwitch(
                index: index,
                depth: index == 0 ? 0 : 1,
                motion: widget.motion,
                children: [
                  page('overview', [overview(context)]),
                  built.contains(1)
                      ? page('ssh', [
                          SshPanel(
                            controller: c,
                            motion: widget.motion,
                            showDelete: false,
                            editorOnly: true,
                            onCancel: () => open(0),
                            // Saved settings lead back to the card, which
                            // shows the connection and any failure of it.
                            onSaved: () {
                              if (mounted) open(0);
                            },
                            showConnectionActions: true,
                          ),
                        ])
                      : const SizedBox.shrink(),
                  built.contains(2)
                      ? page('updates', [
                          RunnerPanel(
                            controller: c.runner,
                            motion: widget.motion,
                            coreUpgrade: widget.coreUpgrade,
                            reboot: ServerRebootView(controller: c),
                          ),
                        ])
                      : const SizedBox.shrink(),
                  built.contains(_aboutPage)
                      ? page('about', [
                          ServerAboutView(
                            controller: c,
                            diagnostics: widget.diagnostics,
                            vpn: widget.vpn,
                            clientEgress: widget.clientEgress,
                            motion: widget.motion,
                          ),
                        ])
                      : const SizedBox.shrink(),
                  for (var i = 0; i < widget.sections.length; i++)
                    built.contains(_firstProtocolPage + i)
                        ? page('protocol-$i', [
                            widget.sections[i].child,
                            ?(widget.sections[i].plans ?? widget.plans),
                          ])
                        : const SizedBox.shrink(),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _Count extends StatelessWidget {
  const _Count({required this.value, required this.label});
  final String value, label;
  @override
  Widget build(BuildContext context) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    ),
  );
}

/// The installable component behind a protocol section.
String protocolComponent(String section) => section == 'VLESS'
    ? 'panel'
    : section == 'AmneziaWG'
    ? 'amneziawg'
    : 'trusttunnel';

class _ProtocolTile extends StatelessWidget {
  const _ProtocolTile({
    required this.section,
    required this.motion,
    required this.onTap,
    this.onRemove,
    this.busy = false,
    this.queued = false,
  });
  final ServerProtocolSection section;
  final MotionPreference motion;
  final VoidCallback onTap;

  /// Offered from the "more" menu (mouse, keyboard, screen readers) and,
  /// as a shortcut on touch, by long press (UI-60).
  final VoidCallback? onRemove;
  final bool busy, queued;

  /// An empty slot is outlined, a used one filled. The card theme sets a
  /// shape without a side, which would erase the outline of
  /// [Card.outlined]; the side and surface are therefore given here.
  Widget _card(
    BuildContext context, {
    required Key key,
    required Widget child,
  }) {
    final colors = Theme.of(context).colorScheme;
    if (section.count == 0 && !section.detected) {
      return Card.outlined(
        key: key,
        color: colors.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppLayout.radius),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: child,
      );
    }
    return Card.filled(key: key, child: child);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context),
        colors = Theme.of(context).colorScheme;
    return AnimatedSwitcher(
      duration: AppMotion.duration(context, motion),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: .92, end: 1).animate(animation),
          child: child,
        ),
      ),
      child: _card(
        context,
        key: ValueKey('${section.detected}-$busy'),
        child: InkWell(
          onTap: busy ? null : onTap,
          onLongPress: busy ? null : onRemove,
          enableFeedback: false,
          child: Padding(
            padding: const EdgeInsets.all(AppLayout.gap),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      protocolIcon(protocolComponent(section.name)),
                      color: colors.primary,
                    ),
                    const Spacer(),
                    if (busy)
                      const SizedBox.square(
                        dimension: 20,
                        child: AppProgressRing(strokeWidth: 2),
                      )
                    else if (onRemove != null)
                      AppMoreMenu(
                        buttonKey: ValueKey('protocol-menu-${section.name}'),
                        tooltip: l.uiProtocolActions,
                        children: [
                          AppMenuItem(
                            key: ValueKey('protocol-remove-${section.name}'),
                            destructive: true,
                            icon: Icons.delete_outline,
                            label: l.uiRemoveProtocol,
                            onPressed: onRemove,
                          ),
                        ],
                      )
                    else
                      Icon(
                        section.count == 0 && !section.detected
                            ? Icons.add
                            : Icons.arrow_forward,
                        size: 20,
                      ),
                  ],
                ),
                const SizedBox(height: AppLayout.gap),
                Text(
                  section.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  queued
                      ? l.uiOperationQueued
                      : busy
                      ? l.uiOperationRunning
                      : !section.detected
                      ? l.uiNotInstalled
                      : section.count > 0
                      ? l.uiConnectionCount(section.count)
                      : l.uiNotConfigured,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
