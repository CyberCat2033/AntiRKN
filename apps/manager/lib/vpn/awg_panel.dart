import 'connection_check_view.dart';
import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';
import '../busy_reason.dart';
import '../l10n/app_localizations.dart';
import '../network/network_controller.dart';
import '../network/server_address_field.dart';
import 'vpn_controller.dart';
import 'missing_on_server_notice.dart';
import 'adopt_resource.dart';
import 'vpn_plan_view.dart';
import 'awg_existing_panel.dart';
import '../runner/runner_controller.dart';
import '../protocol_icon.dart';

class AwgPanel extends StatelessWidget {
  const AwgPanel({
    required this.controller,
    required this.serverId,
    required this.network,
    required this.motion,
    this.runner,
    this.serverHost = '',
    super.key,
  });
  final VpnController controller;
  final String serverId;
  final NetworkController network;
  final MotionPreference motion;

  /// Reads the interfaces AntiRKN does not manage, for the one "check all"
  /// and refresh of the section (UI-49).
  final RunnerController? runner;
  final String serverHost;

  /// The card's switch: the interface is turned on or off without the
  /// editor, as a VLESS inbound is.
  Future<void> toggle(AwgInterface current) async {
    if (!await controller.ensureConnected(awgTarget(serverId))) return;
    await saveAndApply(
      controller,
      target: awgTarget(serverId),
      save: () => controller.saveAwg(
        AwgInterface(
          serverId: serverId,
          spec: {...current.spec, 'enabled': !current.enabled},
        ),
      ),
    );
  }

  Future<void> edit(BuildContext context, [AwgInterface? current]) async {
    if (!await controller.ensureConnected(awgTarget(serverId)) ||
        !context.mounted) {
      return;
    }
    if (current?.spec.containsKey('adoption') == true) {
      final spec = await editAdoptedResource(context, current!.spec);
      if (spec == null) return;
      return saveAndApply(
        controller,
        target: awgTarget(serverId),
        save: () =>
            controller.saveAwg(AwgInterface(serverId: serverId, spec: spec)),
      );
    }
    final spec = current?.spec ?? await controller.awgDefaults(serverId);
    if (spec == null || !context.mounted) return;
    final result = await showDialog<AwgInterface>(
      context: context,
      builder: (_) => AwgForm(
        serverId: serverId,
        spec: spec,
        network: network,
        motion: motion,
        existing: current != null,
        serverHost: serverHost,
      ),
      animationStyle: AnimationStyle(
        duration: AppMotion.duration(context, motion),
      ),
    );
    if (result == null) return;
    await saveAndApply(
      controller,
      target: awgTarget(serverId),
      save: () => controller.saveAwg(result),
      added: current == null && !result.deleted,
      deleted: result.deleted && current != null && !current.deleted,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, ?runner]),
    builder: (context, _) {
      final l = AppLocalizations.of(context), c = controller, r = runner;
      final target = awgTarget(serverId);
      final external = r == null
          ? const <Map>[]
          : awgExternalResources(r, c, serverId);
      final interfaces = c.workspace.awgInterfaces.where(
        (r) => r.serverId == serverId && !r.deleted,
      );
      final observed = (c.workspace.servers[target]?['observed'] as List? ?? [])
          .whereType<Map>();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConnectionCheckAll(
            controller: c,
            actions: [
              AppDisabledReason(
                reason: busyReason(l, vpn: c),
                child: FilledButton.icon(
                  key: const ValueKey('awg-add'),
                  onPressed: !c.canMutate ? null : () => edit(context),
                  icon: const Icon(Icons.add),
                  label: Text(l.awgAdd),
                ),
              ),
            ],
            targets: [
              for (final r in interfaces) (target: target, resource: r.id),
            ],
            others: external.length,
            readOthers: r == null || external.isEmpty
                ? null
                : () => readAwgExternal(
                    context,
                    controller: c,
                    runner: r,
                    serverId: serverId,
                    host:
                        network.connectHost(serverId, serverHost) ?? serverHost,
                    external: external,
                  ),
          ),
          const SizedBox(height: 20),
          MissingOnServerNotice(controller: c, target: target),
          AppSectionHeading(
            title: l.uiInterfaces,
            count: interfaces.length,
            action: IconButton(
              tooltip:
                  busyReason(l, vpn: c, runner: r, runnerAction: true) ??
                  l.awgRefresh,
              onPressed: !c.canMutate || r != null && !r.canRequestAction
                  ? null
                  : () async {
                      await c.refreshServer(target);
                      await r?.requestAction(() async {
                        await r.awgRequest('awg_discover');
                      });
                    },
              icon: const Icon(Icons.refresh),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (interfaces.isEmpty)
                AppEmptyState(title: l.awgEmpty, icon: Icons.shield_outlined),
              for (final r in interfaces)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppLayout.smallGap),
                  child: ResourceTile(
                    storageId: 'awg-${r.id}',
                    onTap: !c.canMutate ? null : () => edit(context, r),
                    tapHint: l.vpnEdit,
                    footer: ConnectionCheckView(
                      controller: c,
                      target: (target: target, resource: r.id),
                      onEdit: () => edit(context, r),
                    ),
                    title: r.name,
                    subtitle: '${r.spec['pool']}',
                    badge: l.vpnEnabled,
                    switchValue: r.enabled,
                    onBadgeTap: !c.canMutate ? null : () => toggle(r),
                    note: r.spec.containsKey('adoption')
                        ? c.adoptionConfirmed(target, r.id)
                              ? null
                              : l.vpnAdopting
                        : observed.any(
                            (s) => s['id'] == r.id && s['confirmed'] != true,
                          )
                        ? l.vpnConflict
                        : null,
                    actions: IconButton(
                      tooltip: busyReason(l, vpn: c) ?? l.vpnEdit,
                      onPressed: !c.canMutate ? null : () => edit(context, r),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  ),
                ),
              VpnJobView(showSnapshot: false, controller: c, serverId: target),
            ],
          ),
        ],
      );
    },
  );
}

class AwgForm extends StatefulWidget {
  const AwgForm({
    required this.serverId,
    required this.spec,
    required this.network,
    required this.motion,
    this.existing = false,
    this.serverHost = '',
    super.key,
  });
  final String serverId;
  final Map<String, Object?> spec;
  final NetworkController network;
  final MotionPreference motion;

  /// The SSH address, the endpoint fallback without a public IPv4.
  final String serverHost;

  /// Deletion is offered only for an interface that already exists.
  final bool existing;
  @override
  State<AwgForm> createState() => _AwgFormState();
}

class _AwgFormState extends State<AwgForm> {
  late final spec = Map<String, Object?>.from(widget.spec);
  late final options = Map<String, Object?>.from(spec['options'] as Map);
  late final fields = {
    for (final k in [
      'name',
      'endpoint',
      'port',
      'externalPort',
      'pool',
      'pool6',
      'mtu',
      'keepalive',
    ])
      k: TextEditingController(text: '${spec[k]}'),
    for (final e in options.entries)
      if (e.value is! bool) e.key: TextEditingController(text: '${e.value}'),
  };
  bool invalid = false;
  late bool automaticPort = spec['port'] == spec['externalPort'];

  /// A new interface starts with [NetworkController.connectHost]: the first
  /// public IPv4, or the SSH address until the inventory brings one. The
  /// suggestion follows the inventory until the owner edits the field.
  bool endpointEdited = false;
  String suggested = '';
  @override
  void initState() {
    super.initState();
    if (widget.existing) return;
    suggestEndpoint();
    widget.network.addListener(suggestEndpoint);
  }

  void suggestEndpoint() {
    final endpoint = fields['endpoint']!;
    final text = endpoint.text.trim();
    if (endpointEdited || (text.isNotEmpty && text != suggested)) return;
    final host = widget.network.connectHost(widget.serverId, widget.serverHost);
    if (host == null || host == text) return;
    endpoint.text = suggested = host;
  }

  @override
  void dispose() {
    widget.network.removeListener(suggestEndpoint);
    for (final f in fields.values) {
      f.dispose();
    }
    super.dispose();
  }

  Widget field(String key, String label, {bool number = false}) => TextField(
    key: ValueKey('awg-$key'),
    controller: fields[key],
    keyboardType: number ? TextInputType.number : TextInputType.text,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(labelText: label),
    onChanged: (value) {
      if (key == 'port' && automaticPort) {
        fields['externalPort']!.text = value;
      }
      if (key == 'externalPort') {
        automaticPort = value == fields['port']!.text;
      }
      if (key == 'endpoint') setState(() {});
    },
  );
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AppFormDialog(
      title: const Text('AmneziaWG'),
      icon: protocolIcon('amneziawg'),
      subtitle: widget.existing ? l.vpnEdit : l.awgAdd,
      fullscreenOnCompact: true,
      content: AppFormFields(
        children: [
          AppFormSection(
            title: l.uiConnection,
            children: [
              field('name', l.vpnNodeName),
              ServerAddressField(
                label: l.awgEndpoint,
                fieldKey: const ValueKey('awg-endpoint'),
                network: widget.network,
                controller: fields['endpoint']!,
                motion: widget.motion,
                role: AddressRole.endpoint,
                onChanged: (_) => setState(() => endpointEdited = true),
              ),
              field('port', l.awgPort, number: true),
            ],
          ),
          AppFormSection(
            key: const ValueKey<String>('awg-advanced'),
            title: l.awgAdvanced,
            expandable: true,
            children: [
              AppFormHint(l.awgDefaultsHelp),
              field('externalPort', l.awgExternalPort, number: true),
              field('pool', l.awgPool),
              field('pool6', l.awgPool6),
              field('mtu', 'MTU', number: true),
              field('keepalive', 'PersistentKeepalive', number: true),
              for (final e in awgOptionRules.entries)
                if ((e.value as Map)['type'] == 'boolean')
                  AppFormSwitch(
                    title: '${e.value['config']}',
                    value: options[e.key] as bool,
                    onChanged: (v) =>
                        setState(() => options[e.key as String] = v),
                  )
                else if (e.key == 'i1')
                  AppFormSwitch(
                    title: l.awgCps,
                    value: fields['i1']!.text.isNotEmpty,
                    onChanged: (v) => setState(
                      () => fields['i1']!.text = v
                          ? e.value['default'] as String
                          : '',
                    ),
                  )
                else
                  field(
                    e.key as String,
                    '${e.value['config']}',
                    number: e.value['type'] == 'integer',
                  ),
            ],
          ),
          if (invalid)
            AppNotice(
              message: l.vpnInvalid,
              error: true,
              margin: EdgeInsets.zero,
            ),
        ],
      ),
      actions: [
        // Deleting is its own confirmed action, not a form field (UI-54).
        if (widget.existing)
          AppDangerButton.text(
            key: const ValueKey('awg-delete'),
            onPressed: () async {
              final confirmed = await confirmAppDanger(
                context,
                title: l.awgDelete,
                message: l.awgDeleteHelp,
                confirmLabel: l.vpnDelete,
                cancelLabel: l.sshCancel,
                confirmKey: const ValueKey('awg-delete-confirm'),
              );
              if (!confirmed || !context.mounted) return;
              Navigator.pop(
                context,
                AwgInterface(
                  serverId: widget.serverId,
                  spec: {...widget.spec, 'deleted': true, 'enabled': false},
                ),
              );
            },
            icon: const Icon(Icons.delete_outline),
            child: Text(l.vpnDelete),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.sshCancel),
        ),
        FilledButton(
          key: const ValueKey('awg-save'),
          onPressed: () {
            try {
              for (final k in ['name', 'endpoint', 'pool', 'pool6']) {
                spec[k] = fields[k]!.text.trim();
              }
              for (final k in ['port', 'externalPort', 'mtu', 'keepalive']) {
                spec[k] = int.parse(fields[k]!.text.trim());
              }
              for (final e in awgOptionRules.entries) {
                if (e.value['type'] == 'boolean') continue;
                options[e.key as String] = e.value['type'] == 'integer'
                    ? int.parse(fields[e.key]!.text.trim())
                    : fields[e.key]!.text.trim();
              }
              spec['options'] = options;
              Navigator.pop(
                context,
                AwgInterface(serverId: widget.serverId, spec: spec),
              );
            } on FormatException {
              setState(() => invalid = true);
            }
          },
          child: Text(l.vpnSave),
        ),
      ],
    );
  }
}
