import 'dart:async';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';

import '../app_strings.dart';
import '../l10n/app_localizations.dart';
import 'address_availability.dart';
import 'ip_diagnostics_controller.dart';
import 'network_strings.dart';
import 'server_ip_diagnostics.dart';

/// One component for listener/endpoint roles; policy decisions arrive from the
/// controller. Protocol forms can reuse it without duplicating address rules.
class ServerAddressPicker extends StatelessWidget {
  const ServerAddressPicker({
    required this.role,
    required this.choices,
    required this.selected,
    required this.selectionIssue,
    required this.onSelected,
    required this.motion,
    this.enabled = true,
    super.key,
  });
  final AddressRole role;
  final List<AddressChoice> choices;
  final AddressChoice? selected;
  final SelectionIssue? selectionIssue;
  final ValueChanged<AddressChoice?> onSelected;
  final MotionPreference motion;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final listener = role == AddressRole.listener;
    final title = listener ? l.networkListener : l.networkEndpoint;
    return SectionCard(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(listener ? l.networkListenerHelp : l.networkEndpointHelp),
          const SizedBox(height: AppLayout.gap),
          OutlinedButton(
            key: ValueKey('pick-${role.name}'),
            onPressed: enabled ? () => _open(context, title) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppLayout.smallGap),
              child: Column(
                children: [
                  Text(
                    selected?.host ?? l.networkChoose,
                    textAlign: TextAlign.center,
                  ),
                  if (selected case final choice?)
                    Text(
                      choiceDescription(l, choice),
                      textAlign: TextAlign.center,
                    ),
                ],
              ),
            ),
          ),
          if (selectionIssue case final issue?) ...[
            AppNotice(
              key: ValueKey('selection-issue-${role.name}'),
              message:
                  '${l.networkSelectedUnavailable} ${issueLabel(l, issue)}',
              error: true,
              margin: const EdgeInsets.only(top: AppLayout.smallGap),
            ),
          ],
          if (selected != null)
            TextButton(
              key: ValueKey('clear-${role.name}'),
              onPressed: enabled ? () => onSelected(null) : null,
              child: Text(l.networkClear),
            ),
        ],
      ),
    );
  }

  Future<void> _open(BuildContext context, String title) async {
    final result = await showServerAddressChoice(
      context,
      title: title,
      role: role,
      choices: choices,
      selected: selected,
      motion: motion,
    );
    if (result != null && context.mounted) onSelected(result);
  }
}

/// Shared address sheet for full inventory cards and compact protocol fields.
Future<AddressChoice?> showServerAddressChoice(
  BuildContext context, {
  required String title,
  required AddressRole role,
  required List<AddressChoice> choices,
  required AddressChoice? selected,
  required MotionPreference motion,
  AddressDiagnostics? diagnostics,
}) {
  final duration = AppMotion.duration(context, motion);
  return showModalBottomSheet<AddressChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    sheetAnimationStyle: AnimationStyle(
      duration: duration,
      reverseDuration: duration,
    ),
    builder: (context) => diagnostics == null
        ? _addressSheet(context, title, role, choices, selected)
        : ListenableBuilder(
            listenable: diagnostics.controller,
            builder: (context, _) => _addressSheet(
              context,
              title,
              role,
              choices,
              selected,
              diagnostics: diagnostics,
            ),
          ),
  );
}

Widget _addressSheet(
  BuildContext context,
  String title,
  AddressRole role,
  List<AddressChoice> choices,
  AddressChoice? selected, {
  AddressDiagnostics? diagnostics,
}) {
  final l = AppLocalizations.of(context);
  // Indicators need the saved connection and a public IPv4 to check.
  final server = diagnostics?.server(choices);
  AddressAvailability? availability(AddressChoice choice) =>
      server == null ? null : diagnostics!.of(server, choice);
  final rows = <Object>[
    for (final group in AddressClass.values)
      if (choices.any((c) => c.address.addressClass == group)) ...[
        group,
        ...choices.where((c) => c.address.addressClass == group),
      ],
  ];
  // Sized by its content, up to the screen: two or three addresses do
  // not open a mostly empty sheet (UI-69).
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleLarge),
            ),
            IconButton(
              tooltip: l.networkClose,
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
      if (!choices.any((choice) => choice.enabled))
        Padding(
          padding: AppLayout.screenPadding(context),
          child: Text(l.networkNoCandidates),
        ),
      Flexible(
        child: RadioGroup<String>(
          groupValue: selected?.id,
          onChanged: (id) => Navigator.pop(
            context,
            choices.firstWhere((choice) => choice.id == id),
          ),
          child: ListView.builder(
            key: ValueKey('address-options-${role.name}'),
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              if (row is AddressClass) {
                return Padding(
                  padding: AppLayout.screenPadding(context),
                  child: Text(
                    row == AddressClass.external
                        ? l.networkExternal
                        : l.networkInternal,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                );
              }
              final choice = row as AddressChoice;
              // A real radio: state and group are announced (UI-69).
              // Its own clipped Material: the selected tile colour is ink
              // and must not paint over the fixed header while scrolled.
              return Material(
                type: MaterialType.transparency,
                clipBehavior: Clip.hardEdge,
                child: RadioListTile<String>(
                  key: ValueKey('option-${choice.id}'),
                  value: choice.id,
                  enabled: choice.enabled,
                  selected: choice.id == selected?.id,
                  title: Text(choice.host),
                  subtitle: Text(choiceDescription(l, choice)),
                  secondary: switch (availability(choice)) {
                    final value? => _AvailabilityIcon(
                      key: ValueKey('availability-${choice.id}'),
                      availability: value,
                    ),
                    null => null,
                  },
                ),
              );
            },
          ),
        ),
      ),
      if (server != null)
        _AvailabilityFooter(
          diagnostics: diagnostics!,
          server: server,
          states: {for (final choice in choices) ?availability(choice)?.state},
        ),
    ],
  );
}

/// Icon, colour role and legend word of each state. Colour never carries the
/// meaning alone: the icon differs and the tooltip says it in words.
(IconData, Color, String) _availabilityStyle(
  BuildContext context,
  IpAvailability state,
) {
  final colors = Theme.of(context).colorScheme;
  final l = AppLocalizations.of(context);
  return switch (state) {
    IpAvailability.checking => (Icons.sync, colors.primary, l.diagTarget),
    IpAvailability.reachable => (
      Icons.check_circle,
      colors.primary,
      l.diagLegendReachable,
    ),
    IpAvailability.blocked => (Icons.block, colors.error, l.diagLegendBlocked),
    IpAvailability.problem => (
      Icons.warning_amber,
      colors.tertiary,
      l.diagLegendProblem,
    ),
    IpAvailability.unreachable => (
      Icons.link_off,
      colors.error,
      l.diagLegendUnreachable,
    ),
    IpAvailability.stale => (Icons.history, colors.tertiary, l.diagLegendStale),
    IpAvailability.untested => (
      Icons.help_outline,
      colors.outline,
      l.diagNotTested,
    ),
    IpAvailability.unsupported => (
      Icons.info_outline,
      colors.outline,
      l.diagLegendUnsupported,
    ),
  };
}

class _AvailabilityIcon extends StatelessWidget {
  const _AvailabilityIcon({required this.availability, super.key});
  final AddressAvailability availability;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final (icon, color, label) = _availabilityStyle(
      context,
      availability.state,
    );
    final measurement = availability.measurement;
    final message = switch (availability.state) {
      IpAvailability.checking ||
      IpAvailability.untested ||
      IpAvailability.unsupported => label,
      _ when measurement == null => label,
      _ => [
        diagnosticAddressLabel(l, measurement.result),
        l.formatDateTime(measurement.at),
        if (availability.state == IpAvailability.stale) label,
      ].join(' · '),
    };
    return Tooltip(
      message: message,
      child: SizedBox.square(
        dimension: 24,
        child: availability.state == IpAvailability.checking
            ? Padding(
                padding: const EdgeInsets.all(3),
                child: CircularProgressIndicator(strokeWidth: 2, color: color),
              )
            : Icon(icon, color: color),
      ),
    );
  }
}

/// When the indicators were measured, what they mean, and the action that
/// measures them again; pinned below the list.
class _AvailabilityFooter extends StatelessWidget {
  const _AvailabilityFooter({
    required this.diagnostics,
    required this.server,
    required this.states,
  });
  final AddressDiagnostics diagnostics;
  final ServerIpDiagnostics server;
  final Set<IpAvailability> states;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final controller = diagnostics.controller;
    final running = diagnostics.running(server);
    final checked = diagnostics.lastChecked(server);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          AppLayout.smallGap,
          12,
          AppLayout.smallGap + MediaQuery.paddingOf(context).bottom,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final info = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  checked == null
                      ? l.diagNeverChecked
                      : l.diagCheckedAt(l.formatDateTime(checked)),
                  key: const ValueKey('address-diagnostics-checked'),
                  style: small,
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    for (final state in IpAvailability.values)
                      if (states.contains(state) &&
                          state != IpAvailability.checking)
                        _legend(context, state, small),
                  ],
                ),
              ],
            );
            final action = TextButton.icon(
              key: const ValueKey('address-diagnostics'),
              onPressed: running
                  ? controller.stop
                  : controller.busy
                  ? null
                  : () => unawaited(
                      showServerIpDiagnostics(context, controller, server),
                    ),
              icon: Icon(running ? Icons.stop : Icons.network_check),
              label: Text(
                running
                    ? '${l.diagStop} · ${controller.current?.completed ?? 0}/${controller.current?.targets.length ?? 0}'
                    : l.diagCheck,
              ),
            );
            // Large text or a narrow sheet moves the action below the legend.
            if (constraints.maxWidth < 360 ||
                MediaQuery.textScalerOf(context).scale(14) > 20) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  info,
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: action,
                  ),
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: info),
                const SizedBox(width: AppLayout.smallGap),
                action,
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _legend(BuildContext context, IpAvailability state, TextStyle? style) {
    final (icon, color, label) = _availabilityStyle(context, state);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Sized with the words it explains.
        Icon(
          icon,
          size: MediaQuery.textScalerOf(context).scale(16),
          color: color,
        ),
        const SizedBox(width: 4),
        Flexible(child: Text(label, style: style)),
      ],
    );
  }
}
