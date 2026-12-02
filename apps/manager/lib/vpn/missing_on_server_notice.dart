import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import 'vpn_controller.dart';
import 'vpn_strings.dart';

/// Resources the app keeps for [target] that the server does not have (never
/// sent, or the server was reinstalled). Without this they would only read
/// "not confirmed" forever; the button sends the app's configuration.
class MissingOnServerNotice extends StatelessWidget {
  const MissingOnServerNotice({
    required this.controller,
    required this.target,
    this.authorize,
    super.key,
  });
  final VpnController controller;
  final String target;

  /// Runs before sending, e.g. the 3x-ui panel login for VLESS.
  final Future<bool> Function()? authorize;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final count = controller.missingOnServer(target);
      if (count == 0) return const SizedBox.shrink();
      final l = AppLocalizations.of(context);
      // The app sends missing resources by itself once per change; this shows
      // why that attempt did not land and lets the person retry. The promise
      // is made only when the automatic pass will keep it.
      final status = controller.sendStatus(target);
      final issue =
          controller.workspace.servers[target]?['error'] as String? ??
          controller.sendIssue(target) ??
          status.blocker;
      return AppNotice(
        key: ValueKey('vpn-missing-$target'),
        icon: Icons.cloud_upload_outlined,
        message: [
          status.sendsByItself
              ? l.vpnMissingNotice(count)
              : l.vpnMissingNoticeBlocked(count),
          if (issue != null) vpnMessage(l, issue),
        ].join('\n'),
        action: FilledButton.tonal(
          key: ValueKey('vpn-send-$target'),
          onPressed: !controller.canMutate
              ? null
              : () async {
                  if (authorize != null && !await authorize!()) {
                    // Never a silent press (RU 2026-12-02, "no effect"): a
                    // runner not ready, a failed 3x-ui check or an unknown
                    // panel stopped it before anything was planned.
                    final code = controller.noteSendRefused(target);
                    if (context.mounted) {
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        SnackBar(content: Text(vpnMessage(l, code))),
                      );
                    }
                    return;
                  }
                  await controller.prepareAndApply(serverIds: {target});
                },
          child: Text(l.vpnSendToServer),
        ),
      );
    },
  );
}

/// The card's "not on the server yet" for a resource of [target]: it says
/// the app sends it by itself only when that holds, otherwise why not.
String missingOnServerText(
  AppLocalizations l,
  VpnController controller,
  String target,
) {
  final status = controller.sendStatus(target);
  if (status.sendsByItself) return l.vpnMissingOnServer;
  final issue = controller.sendIssue(target) ?? status.blocker;
  return [
    l.vpnMissingOnServerBlocked,
    if (issue != null) vpnMessage(l, issue),
  ].join('\n');
}
