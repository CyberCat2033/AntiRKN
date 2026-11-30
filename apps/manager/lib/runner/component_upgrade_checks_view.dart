import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../vpn/connection_check_view.dart';
import 'component_installation_view.dart';
import 'runner_controller.dart';
import 'runner_panel.dart';
import 'device_upgrade_checks.dart' show UpgradeComparison;

/// A 3x-ui, TrustTunnel or AmneziaWG upgrade checked from this device
/// ([RunnerController.upgradeChecks]): its stage while it runs, then the
/// outcome; the before/after of each connection is in the details sheet.
class ComponentUpgradeChecksView extends StatelessWidget {
  const ComponentUpgradeChecksView({
    required this.controller,
    this.progressInCard = false,
    super.key,
  });
  final RunnerController controller;

  /// The running state is drawn by the software card ([softwareProgress]).
  final bool progressInCard;

  @override
  Widget build(BuildContext context) {
    final c = controller, l = AppLocalizations.of(context);
    final phase = c.upgradeCheckPhase;
    if (phase == null) return const SizedBox.shrink();
    final title = componentName(c.activeComponent ?? '');
    final status = upgradeChecksStatus(l, phase);
    final code = c.upgradeCheckCode;
    final problem = upgradeChecksProblem(l, code);
    if (c.upgradeChecking) {
      if (progressInCard) return const SizedBox.shrink();
      return SoftwareProgressCard(
        key: const ValueKey('upgrade-checks'),
        icon: Icons.network_check,
        title: title,
        progress: upgradeChecksProgress(context, c)!,
      );
    }
    return UpgradeOutcomeNotice(
      key: const ValueKey('upgrade-checks'),
      keyPrefix: 'upgrade-checks',
      title: title,
      message: [status, if (problem.isNotEmpty) problem].join('\n'),
      error: phase != 'committed',
      success: phase == 'committed',
      code: code,
      rolledBack: phase == 'rolled_back',
      rows: c.upgradeChecks,
      onClose: c.dismissUpgradeChecks,
    );
  }
}

/// The outcome of a checked upgrade, one for the Xray transaction and for
/// every component: the message, the exact code and the before/after of each
/// connection in the details sheet, Close. [onClose] null keeps it shown
/// (the server still has to recover).
class UpgradeOutcomeNotice extends StatelessWidget {
  const UpgradeOutcomeNotice({
    required this.keyPrefix,
    required this.title,
    required this.message,
    required this.error,
    required this.success,
    required this.code,
    required this.rolledBack,
    required this.rows,
    required this.onClose,
    super.key,
  });
  final String keyPrefix, title, message, code;
  final bool error, success, rolledBack;
  final List<UpgradeComparison> rows;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    String check(ConnectionCheck? result, [int attempts = 1]) {
      if (result == null) return l.xrayUpgradeNotTested;
      final message = attempts > 1
          ? '${connectionCheckMessage(l, result)} '
                '(${l.connectionCheckAttempts(attempts)})'
          : connectionCheckMessage(l, result);
      final traffic = result.traffic;
      if (result.status == ConnectionCheckStatus.working ||
          traffic == null ||
          traffic.failure.isEmpty) {
        return message;
      }
      // Technical detail of a failure, kept for the next diagnosis.
      final kind = l.connectionCheckFailureKind(
        traffic.failure,
        (traffic.milliseconds / 1000).toStringAsFixed(1),
      );
      return traffic.endpoint.isEmpty
          ? '$message\n$kind'
          : '$message\n$kind, ${l.connectionCheckEndpoint(traffic.endpoint)}';
    }

    final details = [
      if (code.isNotEmpty && code != 'committed')
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SelectableText(l.technicalCode(code)),
        ),
      for (final row in rows)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.name.isEmpty ? '${row.id}' : row.name,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (!row.enabled) Text(l.xrayUpgradeDisabled),
              if (row.enabled) ...[
                Text('${l.xrayUpgradeBefore}: ${check(row.before)}'),
                Text(
                  '${l.xrayUpgradeAfter}: '
                  '${check(row.after, row.afterAttempts)}',
                ),
                if (rolledBack || row.restored != null)
                  Text(
                    '${l.xrayUpgradeRecovery}: '
                    '${check(row.restored, row.restoredAttempts)}',
                  ),
              ],
            ],
          ),
        ),
    ];
    return AppNotice(
      title: title,
      message: message,
      error: error,
      icon: success ? Icons.check_circle_outline : Icons.info_outline,
      liveRegion: true,
      action: Wrap(
        spacing: 8,
        children: [
          if (details.isNotEmpty)
            TextButton(
              key: ValueKey('$keyPrefix-details'),
              onPressed: () =>
                  showAppDetails(context, title: title, children: details),
              child: Text(l.componentsDetails),
            ),
          if (onClose != null)
            TextButton(
              key: ValueKey('$keyPrefix-close'),
              onPressed: onClose,
              child: Text(l.networkClose),
            ),
        ],
      ),
    );
  }
}

/// Stop of a running checked upgrade, the same for the Xray transaction and
/// every component. It rolls the server back after the switch, so it asks
/// first in error colours (UI-55); [stillRunning] is read after the answer.
Widget upgradeStopButton(
  BuildContext context, {
  required String keyPrefix,
  required String title,
  required String message,
  required VoidCallback onStop,
  bool Function()? stillRunning,
}) {
  final l = AppLocalizations.of(context);
  return FilledButton.tonal(
    key: ValueKey('$keyPrefix-stop'),
    onPressed: () async {
      final stop = await confirmAppDanger(
        context,
        title: title,
        message: message,
        confirmLabel: l.softwareStop,
        cancelLabel: l.runnerNotNow,
        confirmKey: ValueKey('$keyPrefix-stop-confirm'),
      );
      if (stop && (stillRunning?.call() ?? true)) onStop();
    },
    child: Text(l.softwareStop),
  );
}

/// A running checked upgrade of [RunnerController.upgradeChecks]: its stage,
/// a problem seen so far and Stop ([upgradeStopButton]).
SoftwareProgress? upgradeChecksProgress(
  BuildContext context,
  RunnerController c,
) {
  final l = AppLocalizations.of(context), phase = c.upgradeCheckPhase;
  if (!c.upgradeChecking || phase == null) return null;
  final problem = upgradeChecksProblem(l, c.upgradeCheckCode);
  return (
    step: upgradeChecksStatus(l, phase),
    note: problem.isEmpty ? null : problem,
    value: null,
    stop: phase == 'rolling_back'
        ? null
        : upgradeStopButton(
            context,
            keyPrefix: 'upgrade-checks',
            title: l.upgradeChecksStopTitle,
            message: l.upgradeChecksStopHelp,
            onStop: c.cancelUpgradeChecks,
          ),
  );
}

String upgradeChecksStatus(AppLocalizations l, String phase) => switch (phase) {
  'baseline' => l.upgradeChecksBaseline,
  'upgrading' => l.upgradeChecksUpgrading,
  'comparison' => l.upgradeChecksComparison,
  'rolling_back' => l.upgradeChecksRollingBack,
  'committed' => l.upgradeChecksCommitted,
  'rolled_back' => l.upgradeChecksRolledBack,
  _ => l.upgradeChecksFailed,
};

String upgradeChecksProblem(AppLocalizations l, String code) => switch (code) {
  '' || 'committed' => '',
  'cancelled' => l.runnerCancelled,
  'upgrade_checks_unavailable' => l.upgradeChecksUnavailable,
  final String v when v.startsWith('upgrade_') => runnerCodeLabel(l, v),
  // A checked install of TrustTunnel or AmneziaWG that failed on its own.
  final String v when v.startsWith('component_') => runnerEventLabel(l, v),
  _ => l.upgradeChecksProblem,
};
