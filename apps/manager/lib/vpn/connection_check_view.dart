import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import 'connection_checks.dart';
import 'service_test_link_view.dart';
import 'missing_on_server_notice.dart';
import 'vpn_controller.dart';
import 'vpn_strings.dart';

String connectionCheckMessage(AppLocalizations l, ConnectionCheck check) {
  if (check.status == ConnectionCheckStatus.working) return l.connectionWorking;
  if (check.status == ConnectionCheckStatus.failed) {
    return check.code == 'endpoint_unreachable'
        ? l.connectionEndpointUnreachable
        : check.onlyUdpFailed
        ? l.connectionUdpOnly
        : l.connectionFailed;
  }
  if (check.status == ConnectionCheckStatus.cancelled) {
    return l.connectionCancelled;
  }
  return switch (check.code) {
    'busy' || 'probe_busy' => l.connectionBusy,
    'timeout' => l.connectionTimeout,
    'vpn_active' => l.connectionVpnActive,
    'network_changed' => l.connectionNetworkChanged,
    'control_failed' || 'target_unavailable' => l.connectionNetworkProblem,
    'unsupported_route' => l.connectionRouteUnsupported,
    'diagnostic_access' || 'server_unavailable' => l.connectionAccessRequired,
    'cleanup_pending' => l.connectionCleanupPending,
    'changed' => l.connectionChanged,
    'runtime_unavailable' || 'core_failure' => l.connectionCoreUnavailable,
    'input_limit' ||
    'invalid_proxy' ||
    'unsupported' ||
    'udp_unsupported' => l.connectionUnsupported,
    _ => l.connectionNotTested,
  };
}

/// Where an unsuccessful check stopped, for the owner's diagnosis.
String connectionStepText(AppLocalizations l, ConnectionCheckStep step) =>
    switch (step) {
      ConnectionCheckStep.controls => l.connectionStepControls,
      ConnectionCheckStep.endpoint => l.connectionStepEndpoint,
      ConnectionCheckStep.handshake => l.connectionStepHandshake,
      ConnectionCheckStep.transfer => l.connectionStepTransfer,
      ConnectionCheckStep.udp => l.connectionStepUdp,
    };

/// The step a failed [check] stopped at, with the core's failure kind and
/// what the server address answered; null when there is nothing to add.
String? connectionFailureDetail(AppLocalizations l, ConnectionCheck check) {
  if (check.status != ConnectionCheckStatus.failed) return null;
  final step = check.failedStep;
  if (step == null) return null;
  final traffic = check.traffic;
  return [
    connectionStepText(l, step),
    if (traffic != null && traffic.failure.isNotEmpty)
      l.technicalCode(traffic.failure),
    if (traffic != null && traffic.endpoint.isNotEmpty)
      l.connectionCheckEndpoint(traffic.endpoint),
  ].join('\n');
}

class ConnectionCheckView extends StatelessWidget {
  const ConnectionCheckView({
    required this.controller,
    required this.target,
    required this.onEdit,
    super.key,
  });
  final VpnController controller;
  final ConnectionTarget target;
  final VoidCallback onEdit;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context), c = controller.connections;
    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: Listenable.merge([controller, c]),
        builder: (context, _) {
          final state = c.viewState(target);
          final running = state.running, result = state.result;
          final available = state.available, reasonCode = state.reasonCode;
          final detail = running || result == null
              ? null
              : connectionFailureDetail(l, result);
          final small = Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.outline,
          );
          String clock(DateTime at) => MaterialLocalizations.of(
            context,
          ).formatTimeOfDay(TimeOfDay.fromDateTime(at.toLocal()));
          final reasonText = switch (reasonCode) {
            'vpn_disabled' => l.vpnDisabled,
            'vpn_pending' => l.vpnApplying,
            'vpn_pending_readback' => l.vpnPendingReadback,
            'vpn_missing' => missingOnServerText(l, controller, target.target),
            'vpn_not_sent' => l.vpnNotSent,
            'vpn_conflict' ||
            'vless_conflict' ||
            'awg_conflict' => l.vpnConflict,
            'vpn_user_deleted' => l.vpnUserDeleted,
            'target_unavailable' => l.connectionNetworkProblem,
            null => null,
            final code => vpnMessage(l, code),
          };
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (running) Text(l.connectionChecking),
                if (!running && result != null)
                  Text(switch (state.limit) {
                    null => connectionCheckMessage(l, result),
                    LimitCause.handshake => l.connectionMaybeLimited,
                    LimitCause.search => l.connectionMaybeBlocked,
                    LimitCause.checks => l.connectionMaybeLimitedAfterChecks,
                  }),
                if (detail != null)
                  Text(
                    detail,
                    key: ValueKey(
                      'connection-detail-${target.target}-${target.resource}',
                    ),
                    style: small,
                  ),
                if (!running && result != null && c.retrying(target))
                  Text(l.connectionRetrySoon, style: small),
                if (!running && result != null)
                  if (c.limitRetryAt(target) case final at?)
                    Text(l.connectionLimitRetryAt(clock(at)), style: small),
                // A manual check stays allowed while the window is open; a
                // working connection needs no advice.
                if (!running && result?.status != ConnectionCheckStatus.working)
                  if (c.limitWindowUntil(target) case final until?)
                    Text(
                      l.connectionLimitWindowWait(clock(until)),
                      key: ValueKey(
                        'connection-wait-${target.target}-${target.resource}',
                      ),
                      style: small,
                    ),
                if (!running && result == null && reasonText != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      reasonText,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color:
                            reasonCode == 'vpn_conflict' ||
                                reasonCode == 'vless_conflict' ||
                                reasonCode == 'awg_conflict' ||
                                (reasonCode?.contains('conflict') ?? false) ||
                                (reasonCode?.contains('failed') ?? false)
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      key: ValueKey(
                        'connection-check-${target.target}-${target.resource}',
                      ),
                      onPressed: running
                          ? c.cancel
                          : c.busy ||
                                controller.busy ||
                                c.queueRunning ||
                                !available
                          ? null
                          : () => c.check(target),
                      icon: Icon(
                        running
                            ? Icons.stop_circle_outlined
                            : Icons.network_check,
                      ),
                      label: Text(
                        running ? l.connectionStop : l.connectionCheck,
                      ),
                    ),
                    ServiceTestLinkButton(
                      controller: controller,
                      target: target,
                    ),
                    // A likely temporary block is no reason to change
                    // the settings, and no setting brings UDP back.
                    if (!running &&
                        !state.maybeBlocked &&
                        result?.status == ConnectionCheckStatus.failed &&
                        !result!.onlyUdpFailed)
                      TextButton.icon(
                        onPressed: controller.busy ? null : onEdit,
                        icon: const Icon(Icons.tune),
                        label: Text(l.connectionReconfigure),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The action row of a protocol page: its own actions ([actions], e.g.
/// "Add") and "Check all", sized to their labels and wrapping on narrow
/// screens, with the check progress under them. One row for every protocol.
/// "Check all" appears from two connections: a single one has its own check.
class ConnectionCheckAll extends StatefulWidget {
  const ConnectionCheckAll({
    required this.controller,
    required this.targets,
    this.readOthers,
    this.others = 0,
    this.actions = const [],
    super.key,
  });
  final VpnController controller;
  final List<ConnectionTarget> targets;
  final Future<List<ConnectionTarget>> Function()? readOthers;

  /// How many connections [readOthers] adds to [targets].
  final int others;
  final List<Widget> actions;
  @override
  State<ConnectionCheckAll> createState() => _ConnectionCheckAllState();
}

class _ConnectionCheckAllState extends State<ConnectionCheckAll> {
  bool reading = false, ran = false, readFailed = false;

  Future<void> _run(ConnectionChecks c) async {
    setState(() {
      reading = true;
      ran = true;
      readFailed = false;
    });
    var others = <ConnectionTarget>[];
    try {
      others = await widget.readOthers?.call() ?? <ConnectionTarget>[];
    } catch (e) {
      // A malformed panel row must not leave the button "checking" forever.
      debugPrint('connection_targets_failed type=${e.runtimeType}');
      if (mounted) setState(() => readFailed = true);
      return;
    } finally {
      if (mounted) setState(() => reading = false);
    }
    if (!mounted) return;
    await c.checkAll({...widget.targets, ...others});
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Check progress is not forwarded through the VPN controller.
    listenable: Listenable.merge([
      widget.controller,
      widget.controller.connections,
    ]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l = AppLocalizations.of(context), c = widget.controller.connections;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppLayout.smallGap,
          runSpacing: AppLayout.smallGap,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ...widget.actions,
            // A running check keeps its stop even if the list shrank.
            if (c.queueRunning || widget.targets.length + widget.others > 1)
              _checkAll(l, c),
          ],
        ),
        if (readFailed)
          Padding(
            padding: const EdgeInsets.only(top: AppLayout.smallGap),
            child: Semantics(
              liveRegion: true,
              child: AppNotice(
                key: const ValueKey('connection-check-all-failed'),
                message: l.connectionTargetsFailed,
                error: true,
                margin: EdgeInsets.zero,
              ),
            ),
          )
        else if (ran && !reading && c.total > 0)
          Padding(
            padding: const EdgeInsets.only(top: AppLayout.smallGap),
            child: Text(
              l.connectionProgress(c.completed, c.total, c.skipped.length),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  Widget _checkAll(AppLocalizations l, ConnectionChecks c) =>
      OutlinedButton.icon(
        onPressed: c.queueRunning
            ? c.cancel
            : reading || widget.controller.busy
            ? null
            : () => _run(c),
        icon: Icon(
          c.queueRunning ? Icons.stop_circle_outlined : Icons.network_check,
        ),
        label: Text(
          c.queueRunning
              ? l.connectionStop
              : reading
              ? l.connectionChecking
              : l.connectionCheckAll,
        ),
      );
}
