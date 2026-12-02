import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';

import '../app_strings.dart';
import '../busy_reason.dart';
import '../l10n/app_localizations.dart';
import '../runner/runner_controller.dart';
import '../runner/runner_panel.dart';
import 'ssh_controller.dart';
import 'ssh_panel.dart';

/// The row of the server's guard against SSH password guessing: its state
/// in words and Retry / Install where the person may ask for it. The
/// numbers (rule, ports, banned addresses, the failure) live in its
/// details. Hidden while the state is unknown or the runner does not offer
/// the guard. While the row is shown, the guard is read and, as long as the
/// runner works on it, read again.
class SshGuardTile extends StatefulWidget {
  const SshGuardTile({
    required this.controller,
    this.motion = MotionPreference.system,
    super.key,
  });
  final SshController controller;
  final MotionPreference motion;

  @override
  State<SshGuardTile> createState() => _SshGuardTileState();
}

class _SshGuardTileState extends State<SshGuardTile> {
  VoidCallback? _unwatch;
  SshGuardController? _watched;

  /// Watches the guard only while the page is the one on screen: the
  /// server page keeps its visited pages built.
  void _watch(bool visible) {
    final guard = visible ? widget.controller.runner.sshGuard : null;
    if (guard == _watched) return;
    _unwatch?.call();
    _unwatch = guard?.watch();
    _watched = guard;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watch(AppPageVisibility.of(context));
  }

  @override
  void didUpdateWidget(SshGuardTile old) {
    super.didUpdateWidget(old);
    _watch(AppPageVisibility.of(context));
  }

  @override
  void dispose() {
    _unwatch?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: Listenable.merge([c, c.runner]),
      builder: (context, _) {
        final guard = c.runner.sshGuard, state = guard.state;
        if (state == null) return const SizedBox.shrink();
        final l = AppLocalizations.of(context);
        final colors = Theme.of(context).colorScheme;
        final failure = _failure(state);
        final issue = guard.retryIssue;
        final live = _live(c);
        return ListTile(
          key: const ValueKey('ssh-guard'),
          leading: Icon(
            Icons.shield_outlined,
            color: failure ? colors.error : null,
          ),
          title: Text(l.sshGuardTitle),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (state.settling)
                AppBusyLine(
                  key: const ValueKey('ssh-guard-status'),
                  label: sshGuardStatusLabel(l, state),
                  busy: live && _working(state),
                  keepLabel: true,
                  motion: widget.motion,
                )
              else
                Text(
                  key: const ValueKey('ssh-guard-status'),
                  sshGuardStatusLabel(l, state),
                  style: failure ? TextStyle(color: colors.error) : null,
                ),
              if (!live)
                Text(
                  key: const ValueKey('ssh-guard-stale'),
                  l.sshGuardStale,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (issue != null)
                Text(
                  key: const ValueKey('ssh-guard-issue'),
                  sshGuardIssueLabel(l, issue),
                  style: TextStyle(color: colors.error),
                ),
              if (state.retryable)
                Padding(
                  padding: const EdgeInsets.only(top: AppLayout.smallGap),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SshGuardRetryButton(controller: c),
                  ),
                ),
            ],
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showAppAdaptiveDetails(
            context,
            title: l.sshGuardTitle,
            builder: (context) => _SshGuardDetails(controller: c),
          ),
        );
      },
    );
  }
}

/// Retry for a failed or broken guard, Install for a removed one. A
/// synchronous request, not a job: only a busy runner or connection holds it.
class SshGuardRetryButton extends StatelessWidget {
  const SshGuardRetryButton({required this.controller, super.key});
  final SshController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller,
        guard = c.runner.sshGuard,
        l = AppLocalizations.of(context);
    final reason =
        busyReason(l, runner: c.runner, ssh: c, needsConnection: true) ??
        // Connected, but the runner cannot be asked (sudo rights wanted).
        (c.runner.transport() == null || !c.runner.installed
            ? (c.needsPrivilegeInput
                  ? l.privilegesRequired
                  : l.uiNeedsConnection)
            : null);
    return AppDisabledReason(
      reason: reason,
      child: FilledButton.tonal(
        key: const ValueKey('ssh-guard-retry'),
        onPressed: reason == null && !guard.retrying ? guard.retry : null,
        child: Text(
          guard.state?.phase == SshGuardPhase.removed
              ? l.sshGuardInstall
              : l.sshGuardRetry,
        ),
      ),
    );
  }
}

/// Failed or broken, and no retry asked for yet: a retry the runner took
/// keeps the old phase until its daemon looks again.
bool _failure(SshGuardState state) =>
    !state.retryRequested &&
    (state.phase == SshGuardPhase.failed ||
        state.phase == SshGuardPhase.degraded);

/// The runner installs or configures now, rather than waiting its turn.
bool _working(SshGuardState state) =>
    state.phase == SshGuardPhase.installing ||
    state.phase == SshGuardPhase.configuring ||
    state.retryRequested && state.phase != SshGuardPhase.pending;

/// The state was just read from the server, not kept from earlier.
bool _live(SshController c) =>
    c.stage == SshStage.connected && !c.runner.sshGuard.readFailed;

String sshGuardStatusLabel(AppLocalizations l, SshGuardState state) {
  if (state.retryRequested && state.phase != SshGuardPhase.pending) {
    return l.sshGuardInstalling;
  }
  return switch (state.phase) {
    SshGuardPhase.active => l.sshGuardActive,
    SshGuardPhase.installing ||
    SshGuardPhase.configuring => l.sshGuardInstalling,
    SshGuardPhase.pending
        when state.waitsAfterFailure && !state.retryRequested =>
      l.sshGuardNextAttempt(
        l.formatRecentDateTime(state.nextAttempt!.toLocal()),
      ),
    SshGuardPhase.pending => l.sshGuardPending,
    SshGuardPhase.failed => l.sshGuardFailed,
    SshGuardPhase.degraded => l.sshGuardDegraded,
    SshGuardPhase.removed => l.sshGuardRemoved,
    SshGuardPhase.foreign => l.sshGuardForeign,
    SshGuardPhase.unsupported => l.sshGuardUnsupported,
  };
}

/// Why a retry was refused: a runner code, or an SSH or runner failure as
/// `ssh:<issue>` / `runner:<issue>`.
String sshGuardIssueLabel(AppLocalizations l, String code) {
  if (code.startsWith('ssh:')) {
    final issue = SshIssue.values.where((i) => 'ssh:${i.name}' == code);
    if (issue.isNotEmpty) return sshIssueLabel(l, issue.first);
  }
  if (code.startsWith('runner:')) {
    final issue = RunnerIssue.values.where((i) => 'runner:${i.name}' == code);
    if (issue.isNotEmpty) return runnerIssueLabel(l, issue.first);
  }
  return runnerCodeLabel(l, code);
}

class _SshGuardDetails extends StatelessWidget {
  const _SshGuardDetails({required this.controller});
  final SshController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, controller.runner]),
    builder: (context, _) {
      final l = AppLocalizations.of(context);
      final guard = controller.runner.sshGuard;
      final state = guard.state;
      // The runner stopped offering the guard (another server, an older
      // runner after a restore): nothing left to describe.
      if (state == null) return const SizedBox.shrink();
      final phase = state.phase;
      final live = _live(controller);
      // A retry the runner took starts anew: the old failure is behind it.
      final message = switch (state.code) {
        _ when !live => l.sshGuardStale,
        _ when state.retryRequested => null,
        final code? => runnerCodeLabel(l, code),
        null => switch (phase) {
          SshGuardPhase.foreign => l.sshGuardForeignHint,
          SshGuardPhase.removed => l.sshGuardRemovedHint,
          SshGuardPhase.unsupported => l.sshGuardUnsupportedHint,
          _ => null,
        },
      };
      Widget fact(Key key, String title, String value) => ListTile(
        key: key,
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        trailing: Text(value),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppStatusCard(
            title: sshGuardStatusLabel(l, state),
            message: message,
            tone: switch (phase) {
              _ when _failure(state) => AppStatusCardTone.error,
              SshGuardPhase.active when !state.retryRequested =>
                AppStatusCardTone.ok,
              _ => AppStatusCardTone.neutral,
            },
            icon: switch (phase) {
              _ when state.retryRequested => Icons.hourglass_top,
              SshGuardPhase.active => Icons.check,
              SshGuardPhase.failed ||
              SshGuardPhase.degraded => Icons.priority_high,
              SshGuardPhase.pending ||
              SshGuardPhase.installing ||
              SshGuardPhase.configuring => Icons.hourglass_top,
              SshGuardPhase.removed || SshGuardPhase.unsupported => Icons.block,
              SshGuardPhase.foreign => Icons.info_outline,
            },
            busy: guard.reading || live && _working(state),
          ),
          if (guard.retryIssue case final issue?)
            AppNotice(
              key: const ValueKey('ssh-guard-details-issue'),
              message: sshGuardIssueLabel(l, issue),
              error: true,
            ),
          if (state.retryable) ...[
            const SizedBox(height: AppLayout.gap),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: SshGuardRetryButton(controller: controller),
            ),
          ],
          const SizedBox(height: AppLayout.gap),
          Text(
            l.sshGuardRule(
              state.maxRetry,
              wholeMinutes(state.findTime),
              wholeMinutes(state.banTime),
            ),
          ),
          const SizedBox(height: AppLayout.smallGap),
          Text(l.sshGuardSelfBan, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: AppLayout.smallGap),
          if (state.ports.isNotEmpty)
            fact(
              const ValueKey('ssh-guard-ports'),
              l.sshGuardPorts,
              state.ports.join(', '),
            ),
          if (state.banned case final banned?)
            fact(
              const ValueKey('ssh-guard-banned'),
              l.sshGuardBanned,
              '$banned',
            ),
          if (state.attempts > 0 && phase != SshGuardPhase.active)
            fact(
              const ValueKey('ssh-guard-attempts'),
              l.sshGuardAttempts,
              l.sshGuardAttemptsValue(state.attempts, state.maxAttempts),
            ),
          if (state.nextAttempt case final at?
              when phase == SshGuardPhase.pending && !state.retryRequested)
            fact(
              const ValueKey('ssh-guard-next'),
              l.sshGuardNextAttemptTitle,
              l.formatRecentDateTime(at.toLocal()),
            ),
        ],
      );
    },
  );
}
