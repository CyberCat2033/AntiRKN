import 'dart:async';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../runner/panel_login_view.dart';
import '../runner/egress_strings.dart';
import '../runner/runner_controller.dart';
import '../runner/runner_panel.dart';
import '../vpn/vpn_controller.dart';
import 'egress_follower.dart';
import 'server_catalog_controller.dart';

class ClientEgressCard extends StatefulWidget {
  const ClientEgressCard({
    required this.controller,
    this.catalog,
    this.vpn,
    this.motion = MotionPreference.system,
    super.key,
  });
  final RunnerController controller;
  final ServerCatalogController? catalog;
  final VpnController? vpn;
  final MotionPreference motion;

  @override
  State<ClientEgressCard> createState() => _ClientEgressCardState();
}

class _ClientEgressCardState extends State<ClientEgressCard> {
  bool opening = false;
  bool dialogOpen = false;
  String? issue;

  Future<void> configure() async {
    setState(() {
      opening = true;
      issue = null;
    });
    final c = widget.controller;
    try {
      if (!await c.ensureReady() || !mounted) {
        if (mounted) setState(() => issue = c.responseCode ?? 'egress_failed');
        return;
      }
      if (!c.panelDetected) {
        setState(() => issue = 'egress_panel_required');
        return;
      }
      if (!await showPanelLogin(context, c) || !mounted) return;
      await c.refreshEgress();
      if (!mounted) return;
      if (c.egress == null) {
        setState(() => issue = c.responseCode ?? 'egress_failed');
        return;
      }
      if (mounted) {
        setState(() {
          opening = false;
          dialogOpen = true;
        });
      }
      await showDialog<void>(
        context: context,
        builder: (_) => ClientEgressForm(
          controller: c,
          catalog: widget.catalog,
          vpn: widget.vpn,
          motion: widget.motion,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          opening = false;
          dialogOpen = false;
        });
      }
    }
  }

  /// Brings the exit to the current link of the inbound it was issued
  /// from, asking for panel logins as needed.
  Future<void> follow() async {
    final follower = widget.catalog?.egressFollower;
    if (follower == null) return;
    setState(() => issue = null);
    // A failure stays in the follower's note, with its reason.
    await follower.follow(
      widget.controller.serverId,
      login: (runner) async => mounted && await showPanelLogin(context, runner),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.controller,
      widget.catalog?.egressFollower,
    ]),
    builder: (context, _) {
      final c = widget.controller, l = AppLocalizations.of(context);
      final info = c.egress;
      final enabled = info?['enabled'] == true;
      final job = c.jobs.where((j) => j.kind == 'egress_apply').firstOrNull;
      final follower = widget.catalog?.egressFollower;
      final following = follower?.running(c.serverId) == true;
      // Only an exit issued from a catalog inbound can fall behind it.
      final stale =
          enabled &&
          info?['origin'] is Map &&
          follower?.stale.containsKey(c.serverId) == true;
      final busy =
          opening ||
          dialogOpen ||
          following ||
          c.busy ||
          c.actionPending ||
          job?.terminal == false;
      final jobLabel = job == null || job.status == 'succeeded'
          ? null
          : job.events.isNotEmpty
          ? runnerEventLabel(l, job.events.last.code)
          : runnerStateLabel(l, job.status);
      final failure =
          issue ??
          (c.responseCode?.startsWith('egress_') == true
              ? c.responseCode
              : null);
      return AppSettingsSection(
        key: const ValueKey('client-egress-card'),
        title: l.egressTitle,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.alt_route),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      l.egressTitle,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  Switch(
                    key: const ValueKey('client-egress-switch'),
                    value: enabled,
                    onChanged: busy || !c.canRequestAction
                        ? null
                        : (value) async {
                            if (value) {
                              await configure();
                              return;
                            }
                            final ok = await c.applyEgress(
                              enabled: false,
                              uri: '',
                            );
                            if (ok) {
                              unawaited(follower?.clear(c.serverId));
                            }
                            if (!ok && mounted) {
                              setState(
                                () => issue = c.responseCode ?? 'egress_failed',
                              );
                            }
                          },
                  ),
                ],
              ),
              Text(
                info == null
                    ? l.egressUnknown
                    : enabled
                    ? '${info['name']}'
                    : l.egressDirect,
              ),
              // Relay inbounds leave directly whatever the egress is.
              if (c.relayInbounds.isNotEmpty)
                Text(
                  l.relayDirectCount(c.relayInbounds.length),
                  key: const ValueKey('client-egress-relay'),
                ),
              // A finished apply needs no line; a running or failed one
              // does, with the ring while work on this card runs.
              if (jobLabel != null || busy && !dialogOpen)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: AppBusyLine(
                    busy: busy && !dialogOpen,
                    keepLabel: jobLabel != null,
                    label: jobLabel ?? l.serverBusyRequest,
                  ),
                ),
              if (stale)
                AppNotice(
                  key: const ValueKey('client-egress-stale'),
                  title: l.egressFollowStale,
                  message: egressIssue(l, follower!.stale[c.serverId]!),
                  icon: Icons.sync_problem_outlined,
                  margin: const EdgeInsets.only(top: 8),
                  action: FilledButton.tonal(
                    key: const ValueKey('client-egress-follow'),
                    onPressed: busy ? null : follow,
                    child: Text(l.egressFollowUpdate),
                  ),
                ),
              if (failure != null)
                AppNotice(
                  message: egressIssue(l, failure),
                  error: true,
                  margin: const EdgeInsets.only(top: 8),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    key: const ValueKey('client-egress-configure'),
                    onPressed: busy || !c.canRequestAction ? null : configure,
                    icon: const Icon(Icons.settings_outlined),
                    label: Text(l.egressConfigure),
                  ),
                  if (issue == 'egress_panel_required')
                    TextButton(
                      onPressed: busy ? null : () => c.installOrUpdate('panel'),
                      child: Text(l.egressInstallPanel),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class ClientEgressForm extends StatefulWidget {
  const ClientEgressForm({
    required this.controller,
    this.catalog,
    this.vpn,
    this.motion = MotionPreference.system,
    super.key,
  });
  final RunnerController controller;
  final ServerCatalogController? catalog;
  final VpnController? vpn;
  final MotionPreference motion;
  @override
  State<ClientEgressForm> createState() => _ClientEgressFormState();
}

class _ClientEgressFormState extends State<ClientEgressForm> {
  final uri = TextEditingController(), socks = TextEditingController();
  static const externalChoice = 'vless://';
  bool visible = false, busy = false, applying = false, fromCatalog = false;
  String? target, issue;
  int? inbound;
  late final String observedHash;
  List<Map> inbounds = [];

  @override
  void initState() {
    super.initState();
    observedHash = widget.controller.egress!['observedHash'] as String;
    uri.text = widget.controller.egress?['uri'] as String? ?? '';
    final savedPort = widget.controller.egress?['socksPort'] as int?;
    socks.text = '${savedPort != null && savedPort > 0 ? savedPort : 1080}';
    fromCatalog =
        uri.text.isEmpty &&
        (widget.catalog?.servers.any(
              (s) => s.id != widget.controller.serverId,
            ) ??
            false);
  }

  @override
  void dispose() {
    for (final field in [uri, socks]) {
      field.dispose();
    }
    super.dispose();
  }

  VlessInbound? inboundResource(Map row) =>
      egressInboundResource(widget.vpn, target, row);

  String inboundLabel(Map row) {
    final resource = inboundResource(row);
    return resource?.name ??
        ((row['name'] as String?)?.isNotEmpty == true
            ? row['name'] as String
            : 'VLESS');
  }

  Future<void> selectServer(String? id) async {
    setState(() {
      fromCatalog = id != externalChoice;
      target = fromCatalog ? id : null;
      inbound = null;
      inbounds = [];
      busy = true;
      issue = null;
    });
    try {
      if (!fromCatalog ||
          id == null ||
          !await widget.catalog!.connectForAction(id) ||
          !mounted) {
        return;
      }
      final runner = widget.catalog!.sessionFor(id)!.runner;
      // The saved discovery may predate the inbounds or keep a failed read.
      if (!await runner.rediscoverPanel()) {
        issue = 'egress_source_unreachable';
        return;
      }
      if (!mounted || !await showPanelLogin(context, runner) || !mounted) {
        return;
      }
      inbounds = [
        for (final row in runner.panelInbounds)
          if (row['protocol'] == 'vless' && row['enabled'] == true) row,
      ];
      if (inbounds.isNotEmpty) {
        inbound = inbounds.first['id'] as int;
      } else {
        issue = 'egress_no_inbound';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> apply() async {
    setState(() {
      busy = applying = true;
      issue = null;
    });
    try {
      var link = uri.text.trim();
      // The same link saved again (a new SOCKS port, or only a look) keeps
      // following its inbound; another pasted link does not.
      final saved = widget.controller.egress;
      Map<String, Object?>? origin =
          saved?['origin'] is Map &&
              EgressFollower.withoutName(link) ==
                  EgressFollower.withoutName(saved?['uri'] as String? ?? '')
          ? Map<String, Object?>.from(saved!['origin'] as Map)
          : null;
      final port = int.tryParse(socks.text.trim());
      if (port == null || port != 0 && (port < 1024 || port > 65535)) {
        setState(() => issue = 'egress_port_busy');
        return;
      }
      if (fromCatalog) {
        final remote = target == null
            ? null
            : widget.catalog?.sessionFor(target!)?.runner;
        final row = inbounds.where((r) => r['id'] == inbound).firstOrNull;
        if (remote == null || row == null) {
          setState(() => issue = 'egress_invalid');
          return;
        }
        final destination = clientEgressDestination(
          row: row,
          resource: inboundResource(row),
          sshHost: widget.catalog!.sessionFor(target!)!.host.text.trim(),
        );
        final issued = await remote.createEgressAccess(
          source: widget.controller.serverId,
          inboundId: inbound!,
          endpoint: destination.host,
          externalPort: destination.port,
        );
        if (!mounted) return;
        if (issued == null) {
          setState(() => issue = remote.responseCode ?? 'egress_failed');
          return;
        }
        final label =
            '${widget.catalog!.serverDisplayName(target!)} · ${inboundLabel(inbounds.firstWhere((r) => r['id'] == inbound))}';
        link = namedShareLink(issued, label);
        uri.text = link;
        origin = {
          'server': target,
          'panelId': remote.panelAccess!.id,
          'inboundId': inbound,
        };
      }
      if (!validEgressLink(link)) {
        setState(() => issue = 'egress_invalid');
        return;
      }
      final ok = await widget.controller.applyEgress(
        enabled: true,
        uri: link,
        socksPort: port,
        observedHash: observedHash,
        origin: origin,
      );
      if (!mounted) return;
      if (ok || widget.controller.pending?.json['kind'] == 'egress_apply') {
        unawaited(
          widget.catalog?.egressFollower?.clear(widget.controller.serverId),
        );
        Navigator.pop(context);
      } else {
        setState(
          () => issue = widget.controller.responseCode ?? 'egress_failed',
        );
      }
    } finally {
      if (mounted) setState(() => busy = applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final servers =
        widget.catalog?.servers
            .where((s) => s.id != widget.controller.serverId)
            .toList() ??
        <SavedServer>[];
    final parsed = Uri.tryParse(uri.text.trim());
    return PopScope(
      canPop: !busy,
      child: AppFormDialog(
        title: Text(l.egressTitle),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (servers.isNotEmpty) ...[
              AppSelectField<String>(
                key: const ValueKey('client-egress-server'),
                value: fromCatalog ? target ?? '' : externalChoice,
                label: l.egressTarget,
                motion: widget.motion,
                options: [
                  for (final server in servers)
                    (server.id, widget.catalog!.serverDisplayName(server.id)),
                  (externalChoice, l.egressLink),
                ],
                onChanged: busy ? null : selectServer,
              ),
              const SizedBox(height: 16),
            ],
            if (fromCatalog) ...[
              AppSelectField<int?>(
                key: const ValueKey('client-egress-inbound'),
                value: inbound,
                label: l.egressInbound,
                motion: widget.motion,
                options: [
                  for (final row in inbounds)
                    (row['id'] as int, '${inboundLabel(row)} · ${row['port']}'),
                ],
                onChanged: busy || inbounds.isEmpty
                    ? null
                    : (v) => setState(() => inbound = v),
              ),
            ] else ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('client-egress-uri'),
                controller: uri,
                enabled: !busy,
                obscureText: !visible,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: l.egressLink,
                  hintText: 'vless://…',
                  suffixIcon: IconButton(
                    tooltip: l.egressReveal,
                    icon: Icon(
                      visible ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () => setState(() => visible = !visible),
                  ),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          final data = await Clipboard.getData(
                            Clipboard.kTextPlain,
                          );
                          if (mounted && data?.text != null) {
                            setState(() => uri.text = data!.text!.trim());
                          }
                        },
                  icon: const Icon(Icons.content_paste),
                  label: Text(l.egressPaste),
                ),
              ),
              if (parsed != null && validEgressLink(uri.text.trim()))
                Text(
                  [
                    '${parsed.host}:${parsed.port}',
                    parsed.queryParameters['type'] ?? 'tcp',
                    parsed.queryParameters['security'] ?? '',
                  ].where((s) => s.isNotEmpty).join(' · '),
                ),
            ],
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('client-egress-port'),
              controller: socks,
              enabled: !busy && widget.controller.egress?['enabled'] != true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: l.egressSocksPort,
                helperText: l.egressSocksHelp,
                helperMaxLines: 3,
              ),
            ),
            if (issue != null)
              AppNotice(
                message: egressIssue(l, issue!),
                error: true,
                margin: const EdgeInsets.only(top: 12),
              ),
            // Reading the inbounds of the chosen server; applying shows
            // on its button.
            if (busy && !applying)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: AppBusyLine(label: l.serverBusyRequest),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(l.sshCancel),
          ),
          FilledButton.icon(
            key: const ValueKey('client-egress-apply'),
            onPressed: busy ? null : apply,
            icon: applying ? const AppBusyIcon() : null,
            label: Text(l.egressApply),
          ),
        ],
      ),
    );
  }
}

/// Notes on the server with the inbound: exits of other servers through
/// one of its inbounds that are still on its earlier settings, each with
/// the update.
class EgressBehindNotices extends StatelessWidget {
  const EgressBehindNotices({
    required this.catalog,
    required this.serverId,
    super.key,
  });
  final ServerCatalogController catalog;
  final String serverId;

  @override
  Widget build(BuildContext context) {
    final follower = catalog.egressFollower;
    if (follower == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: follower,
      builder: (context, _) {
        final l = AppLocalizations.of(context);
        final exits = follower.behindOn(serverId).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final exitId in exits)
              AppNotice(
                key: ValueKey('egress-behind-$exitId'),
                title: l.egressFollowBehind(catalog.serverDisplayName(exitId)),
                message: egressIssue(l, follower.stale[exitId]!),
                icon: Icons.sync_problem_outlined,
                action: FilledButton.tonal(
                  key: ValueKey('egress-behind-follow-$exitId'),
                  onPressed: follower.running(exitId)
                      ? null
                      : () => follower.follow(
                          exitId,
                          login: (runner) async =>
                              context.mounted &&
                              await showPanelLogin(context, runner),
                        ),
                  child: Text(l.egressFollowUpdate),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The workspace inbound behind panel [row] of [serverId], if the app
/// manages or adopted it.
VlessInbound? egressInboundResource(
  VpnController? vpn,
  String? serverId,
  Map row,
) => vpn?.workspace.inbounds
    .where(
      (r) =>
          r.serverId == serverId &&
          !r.deleted &&
          ((r.spec['adoption'] as Map?)?['sourceId'] == '${row['id']}' ||
              row['name'] ==
                  'AntiRKN:${vpn.workspace.resourceWorkspaceId(r.serverId)}:${r.id}'),
    )
    .firstOrNull;

({String host, int port}) clientEgressDestination({
  required Map row,
  required String sshHost,
  VlessInbound? resource,
}) {
  // A saved endpoint may describe NAT or a public hostname. Otherwise use
  // the selected listener; the SSH host can be a different server address.
  final savedHost = (resource?.spec['endpoint'] as String?)?.trim() ?? '';
  if (savedHost.isNotEmpty) {
    return (host: savedHost, port: resource!.spec['externalPort'] as int);
  }
  final listen = (row['listen'] as String?)?.trim() ?? '';
  final ip = IpAddress.tryParse(listen);
  final concrete =
      ip != null &&
      !const {
        IpCategory.unspecified,
        IpCategory.loopback,
        IpCategory.linkLocal,
        IpCategory.multicast,
      }.contains(ip.category);
  return (host: concrete ? listen : sshHost, port: row['port'] as int);
}

bool validEgressLink(String value) {
  try {
    final uri = Uri.parse(value);
    return value.length <= 16384 &&
        uri.scheme == 'vless' &&
        uri.host.isNotEmpty &&
        uri.hasPort &&
        uri.port > 0 &&
        uri.port <= 65535 &&
        RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(uri.userInfo);
  } on FormatException {
    return false;
  }
}
