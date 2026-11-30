import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../vpn/vpn_controller.dart';
import '../vpn/vpn_strings.dart';
import 'ssh_controller.dart';
import 'ssh_panel.dart';

/// What a server page waits for now, under its header on every page and in
/// selection mode: a connection in progress, the person's key check, data
/// still loading, a runner request or a change being applied. A tap that
/// waits for the server is never silent, and the reason stays visible while
/// the controls under it are unavailable.
class ServerBusyBanner extends StatelessWidget {
  const ServerBusyBanner({
    required this.session,
    required this.motion,
    this.vpn,
    this.jobTarget,
    this.showConnection = true,
    this.onOpenAccess,
    super.key,
  });
  final SshController session;
  final VpnController? vpn;
  final MotionPreference motion;

  /// The VPN target of this page: while its server job runs, the banner
  /// shows the job's step and progress and offers to cancel it.
  final String? jobTarget;

  /// False on pages that show the connection themselves (overview, access).
  final bool showConnection;

  /// Opens the page where the person confirms the server's key.
  final VoidCallback? onOpenAccess;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, session.runner, ?vpn]),
    builder: (context, _) {
      final l = AppLocalizations.of(context);
      final s = session, runner = session.runner, vpn = this.vpn;
      final target = jobTarget;
      final job = target == null ? null : vpn?.currentJob(target);
      final AppStatusBanner? banner;
      if (showConnection && s.challenge != null) {
        banner = AppStatusBanner(
          key: const ValueKey('server-busy-trust'),
          title: l.sshTrustTitle,
          tone: AppStatusTone.attention,
          actions: [
            if (onOpenAccess != null)
              TextButton(onPressed: onOpenAccess, child: Text(l.uiCheck)),
          ],
        );
      } else if (showConnection && s.busy) {
        banner = AppStatusBanner(
          key: const ValueKey('server-busy-connecting'),
          title: sshStageLabel(l, s.stage),
          message: l.serverBusyAfterConnect,
        );
      } else if (showConnection && s.needsFirstConnect) {
        banner = AppStatusBanner(
          key: const ValueKey('server-busy-first-connect'),
          title: l.uiNeedsFirstConnect,
          tone: AppStatusTone.attention,
          icon: Icons.link_off,
          actions: [
            TextButton(
              onPressed: s.editing ? s.connect : null,
              child: Text(l.sshConnect),
            ),
          ],
        );
      } else if (vpn != null && !vpn.loaded) {
        banner = AppStatusBanner(
          key: const ValueKey('server-busy-loading'),
          title: l.uiBusyLoading,
        );
      } else if (vpn != null && target != null && job?.terminal == false) {
        final state = vpnMessage(
          l,
          job!.cancelRequested ? 'cancel_requested' : job.status,
        );
        final step = job.cancelRequested || job.events.isEmpty
            ? state
            : vpnMessage(l, job.events.last.code);
        banner = AppStatusBanner(
          // The same banner as the change that started the job: it stays
          // in place while the request turns into a job.
          key: const ValueKey('server-busy-applying'),
          title: l.serverBusyApplying,
          message: step,
          // A queued job has not started: no fraction to show yet.
          progress: job.status == 'planned' || job.count <= 0
              ? null
              : job.checkpoint / job.count,
          actions: [
            TextButton(
              key: const ValueKey('server-busy-cancel'),
              onPressed: !vpn.canMutate || job.cancelRequested
                  ? null
                  : () => vpn.cancel(target),
              child: Text(l.runnerCancel),
            ),
          ],
        );
      } else if (runner.busy || runner.actionPending) {
        banner = AppStatusBanner(
          key: const ValueKey('server-busy-request'),
          title: l.serverBusyRequest,
        );
      } else if (vpn != null && vpn.foregroundBusy) {
        banner = AppStatusBanner(
          key: const ValueKey('server-busy-applying'),
          title: l.serverBusyApplying,
        );
      } else {
        banner = null;
      }
      return AppDelayedStatus(
        motion: motion,
        immediate: banner != null && banner.tone != AppStatusTone.progress,
        child: banner == null
            ? null
            : Padding(
                // Aligned with the page content under it.
                padding: EdgeInsets.fromLTRB(
                  AppLayout.screenPadding(context).left,
                  0,
                  AppLayout.screenPadding(context).right,
                  AppLayout.smallGap,
                ),
                child: banner,
              ),
      );
    },
  );
}
