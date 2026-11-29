import '../l10n/app_localizations.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import '../app_strings.dart';
import '../ssh/ssh_panel.dart';

String vpnMessage(AppLocalizations l, String code) => switch (code) {
  // An SSH refusal recorded for VPN work keeps the connection's own wording.
  final ssh when ssh.startsWith('ssh:') => switch (SshIssue.values
      .where((i) => 'ssh:${i.name}' == ssh)
      .firstOrNull) {
    final issue? => sshIssueLabel(l, issue),
    null => l.vpnConnection,
  },
  'vpn_not_connected' => l.vpnNotConnected,
  'vpn_observing' => l.operationObserving,
  'vpn_applying' => l.vpnApplying,
  'vpn_revocation_pending' => l.vpnRevocationPending,
  'vpn_adoption_invalid' => l.vpnInvalid,
  'vpn_adoption_unsupported' => l.vpnAdoptUnsupported,
  'vpn_adoption_conflict' => l.vpnAdoptConflict,
  'vpn_adoption_failed' => l.vpnAdoptFailed,
  'vpn_user_deleted' => l.vpnUserDeleted,
  'vpn_revocation_failed' => l.vpnRevocationFailed,
  'sync_conflict' => l.syncEffectsBlocked,
  // A relay inbound stays internal and present until relay is off.
  'relay_disable_first' => l.relayDisableFirst,
  'succeeded' => l.runnerSucceeded,
  'planned' => l.runnerPlanned,
  'running' => l.runnerRunning,
  'failed' || 'partially_applied' || 'needs_attention' => l.vpnFailed,
  'cancelled' => l.runnerCancelled,
  'recovered' => l.runnerRecovered,
  'cancel_requested' => l.runnerCancelRequested,
  'vpn_pending' => l.vpnPending,
  'vpn_pending_readback' => l.vpnPendingReadback,
  'vpn_pending_probe' => l.vpnPendingProbe,
  'vpn_pending_settings' => l.vpnPendingSettings,
  'vpn_pending_client' => l.vpnPendingClient,
  'vpn_pending_identity' => l.vpnPendingIdentity,
  'vpn_pending_review' => l.vpnPendingReview,
  'vpn_pending_resource' => l.vpnPendingResource,
  'vpn_duplicate' => l.vpnDuplicate,
  'tt_prerequisites' => l.ttPrerequisites,
  'tt_unsupported' => l.ttUnsupported,
  'tt_socks_failed' => l.ttSocksFailed,
  'tt_certificate_invalid' => l.ttCertInvalid,
  'tt_certificate_in_use' => l.ttCertInUse,
  'tt_restart_failed' => l.ttRestartFailed,
  'tt_dns_failed' => l.ttDnsFailed,
  'tt_dns_mismatch' => l.ttDnsMismatch,
  'tt_acme_port_busy' => l.ttAcmePortBusy,
  'tt_certbot_required' => l.ttCertbotRequired,
  'tt_acme_failed' => l.ttAcmeFailed,
  'tt_acme_rate_limited' => l.ttAcmeRateLimited,
  'tt_acme_dns_failed' => l.ttAcmeDnsFailed,
  'tt_acme_unreachable' => l.ttAcmeUnreachable,
  'tt_busy' => l.runnerBusy,
  'tt_preparing' => l.vpnPrepareStep,
  'tt_applying' || 'tt_certificate_ready' || 'tt_restarting' => l.vpnApplying,
  'tt_checking' => l.vpnChecking,
  'tt_login_conflict' || 'tt_invalid' => l.vpnInvalid,
  'tt_conflict' => l.vpnConflict,
  'tt_port_busy' => l.vpnPortBusy,
  'tt_failed' => l.vpnFailed,
  'awg_prerequisites' => l.awgPrerequisites,
  'awg_pool_conflict' => l.awgPoolConflict,
  'awg_pool_full' => l.awgPoolFull,
  'awg_port_mapping' => l.awgDockerPortHelp,
  'awg_invalid' ||
  'vpn_user_invalid' ||
  'vpn_service_mode_invalid' ||
  'vless_invalid' => l.vpnInvalid,
  'vpn_connection' => l.vpnConnection,
  'vpn_runner_busy' => l.runnerBusy,
  'vpn_runner_not_ready' => l.vpnRunnerNotReady,
  'vpn_panel_login' => l.vpnPanelLogin,
  'vpn_deletion_other_device' => l.vpnDeletionOtherDevice,
  'vpn_restore_review' => l.vpnRestoreReview,
  'vpn_waiting_removal' => l.vpnWaitingRemoval,
  'vpn_service_mode' => l.vpnServiceMode,
  'vpn_service_mode_other_device' => l.vpnServiceModeOtherDevice,
  'vpn_identity' => l.vpnIdentity,
  'vpn_storage' => l.vpnStorage,
  'vpn_storage_conflict' => l.vpnStorageConflict,
  'vpn_conflict' || 'vless_conflict' || 'awg_conflict' => l.vpnConflict,
  'vpn_runner' || 'vpn_panel_required' => l.vpnPanelRequired,
  'vless_port_busy' || 'awg_port_busy' => l.vpnPortBusy,
  'vpn_partially_applied' || 'vless_partial' => l.vpnPartial,
  'vpn_busy' => l.vpnBusy,
  'vpn_failed' ||
  'vpn_missing' ||
  'awg_failed' ||
  'vless_api_failed' ||
  'vpn_cancelled' => l.vpnFailed,
  'vless_preparing' || 'awg_preparing' => l.vpnPrepareStep,
  'vless_applying' || 'awg_applying' => l.vpnApplying,
  'vless_checking' || 'awg_checking' => l.vpnChecking,
  _ => l.diagnostic(code),
};
