import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:flutter/material.dart';

import '../app_strings.dart';
import '../busy_reason.dart';
import '../l10n/app_localizations.dart';
import '../runner/runner_controller.dart';
import '../runner/runner_panel.dart';
import 'ssh_controller.dart';
import 'ssh_panel.dart';

/// The row of the server's guard against SSH password guessing: its on/off
/// switch, its state in words when the switch alone does not tell it, and
/// Retry / Install where the person may ask for it. The numbers (rule,
/// ports, banned addresses, the failure) live in its details. Hidden while the state is unknown or the runner does not offer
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
        final status = _plain(state, live)
            ? null
            : state.settling
            ? AppBusyLine(
                key: const ValueKey('ssh-guard-status'),
                label: sshGuardStatusLabel(l, state),
                busy: live && _working(state),
                keepLabel: true,
                motion: widget.motion,
              )
            : Text(
                key: const ValueKey('ssh-guard-status'),
                sshGuardStatusLabel(l, state),
                style: failure ? TextStyle(color: colors.error) : null,
              );
        final lines = [
          ?status,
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
        ];
        return ListTile(
          key: const ValueKey('ssh-guard'),
          leading: Icon(
            state.phase == SshGuardPhase.disabled && !state.switching
                ? Icons.remove_moderator_outlined
                : Icons.shield_outlined,
            color: failure ? colors.error : null,
          ),
          title: Text(l.sshGuardTitle),
          subtitle: lines.isEmpty
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: lines,
                ),
          // The one on/off of the guard, on the row as Internet egress has
          // it; the details only describe it.
          trailing: state.switchable
              ? SshGuardSwitch(controller: c)
              : const Icon(Icons.chevron_right),
          onTap: () => showAppAdaptiveDetails(
            context,
            title: l.sshGuardTitle,
            builder: (context) =>
                _SshGuardDetails(controller: c, motion: widget.motion),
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
    final reason = _actionReason(l, c);
    return AppDisabledReason(
      reason: reason,
      child: FilledButton.tonal(
        key: const ValueKey('ssh-guard-retry'),
        onPressed: reason == null && !guard.acting ? guard.retry : null,
        child: Text(
          guard.state?.phase == SshGuardPhase.removed
              ? l.sshGuardInstall
              : l.sshGuardRetry,
        ),
      ),
    );
  }
}

/// The person's on/off for the app's own guard, on its row; turning it off
/// asks first.
class SshGuardSwitch extends StatelessWidget {
  const SshGuardSwitch({required this.controller, super.key});
  final SshController controller;

  Future<void> _set(BuildContext context, bool enabled) async {
    final l = AppLocalizations.of(context);
    final guard = controller.runner.sshGuard;
    if (!enabled &&
        !await confirmAppDanger(
          context,
          title: l.sshGuardOffTitle,
          message: l.sshGuardOffMessage,
          confirmLabel: l.sshGuardOffConfirm,
          cancelLabel: l.sshCancel,
          confirmKey: const ValueKey('ssh-guard-off-confirm'),
        )) {
      return;
    }
    await guard.setEnabled(enabled);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final guard = controller.runner.sshGuard, state = guard.state;
    if (state == null || !state.switchable) return const SizedBox.shrink();
    final reason = _actionReason(l, controller);
    return AppDisabledReason(
      reason: reason,
      child: Semantics(
        label: l.sshGuardSwitch,
        child: Switch(
          key: const ValueKey('ssh-guard-switch'),
          value: state.enabled,
          onChanged: reason == null && !guard.acting
              ? (value) => _set(context, value)
              : null,
        ),
      ),
    );
  }
}

/// Why the guard's actions (Retry, Unblock, on/off) cannot be asked for now, or
/// null: synchronous requests, so only a busy runner or connection holds them.
String? _actionReason(AppLocalizations l, SshController c) =>
    busyReason(l, runner: c.runner, ssh: c, needsConnection: true) ??
    // Connected, but the runner cannot be asked (sudo rights wanted).
    (c.runner.transport() == null || !c.runner.installed
        ? (c.needsPrivilegeInput ? l.privilegesRequired : l.uiNeedsConnection)
        : null);

/// Failed or broken, and no retry asked for yet: a retry the runner took
/// keeps the old phase until its daemon looks again.
bool _failure(SshGuardState state) =>
    !state.retryRequested &&
    (state.phase == SshGuardPhase.failed ||
        state.phase == SshGuardPhase.degraded);

/// Plainly on or off, as the switch already shows: no words needed for it.
bool _plain(SshGuardState state, bool live) =>
    live &&
    state.switchable &&
    !state.switching &&
    !state.retryRequested &&
    state.code == null &&
    (state.phase == SshGuardPhase.active ||
        state.phase == SshGuardPhase.disabled);

/// The runner installs or configures now, rather than waiting its turn.
bool _working(SshGuardState state) =>
    state.switching ||
    state.phase == SshGuardPhase.installing ||
    state.phase == SshGuardPhase.configuring ||
    state.retryRequested && state.phase != SshGuardPhase.pending;

/// The state was just read from the server, not kept from earlier.
bool _live(SshController c) =>
    c.stage == SshStage.connected && !c.runner.sshGuard.readFailed;

String sshGuardStatusLabel(AppLocalizations l, SshGuardState state) {
  if (state.switching) {
    return state.enabled ? l.sshGuardTurningOn : l.sshGuardTurningOff;
  }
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
    SshGuardPhase.disabled => l.sshGuardDisabled,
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
  const _SshGuardDetails({required this.controller, required this.motion});
  final SshController controller;
  final MotionPreference motion;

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
        _ when state.retryRequested || state.switching => null,
        final code? => runnerCodeLabel(l, code),
        null => switch (phase) {
          SshGuardPhase.foreign => l.sshGuardForeignHint,
          SshGuardPhase.removed => l.sshGuardRemovedHint,
          SshGuardPhase.unsupported => l.sshGuardUnsupportedHint,
          SshGuardPhase.disabled => l.sshGuardDisabledHint,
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
          // A plain "on" says nothing the rule below does not; "off" keeps
          // its card, since the sheet has no switch to show it.
          if (!_plain(state, live) || phase == SshGuardPhase.disabled)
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
                _ when state.retryRequested || state.switching =>
                  Icons.hourglass_top,
                SshGuardPhase.disabled => Icons.remove_moderator_outlined,
                SshGuardPhase.active => Icons.check,
                SshGuardPhase.failed ||
                SshGuardPhase.degraded => Icons.priority_high,
                SshGuardPhase.pending ||
                SshGuardPhase.installing ||
                SshGuardPhase.configuring => Icons.hourglass_top,
                SshGuardPhase.removed ||
                SshGuardPhase.unsupported => Icons.block,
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
          if (!_plain(state, live) || phase == SshGuardPhase.disabled)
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
          if (state.bans case final bans?) ...[
            const SizedBox(height: AppLayout.gap),
            SshGuardBans(controller: controller, bans: bans, motion: motion),
          ],
        ],
      );
    },
  );
}

/// The addresses the jail blocks now, each with the time left and Unblock.
/// A refused unblock is told here: the details sheet would hide a SnackBar.
class SshGuardBans extends StatefulWidget {
  const SshGuardBans({
    required this.controller,
    required this.bans,
    this.motion = MotionPreference.system,
    super.key,
  });
  final SshController controller;
  final List<SshGuardBan> bans;
  final MotionPreference motion;

  /// Rows shown before "Show all".
  static const shortList = 20;

  @override
  State<SshGuardBans> createState() => _SshGuardBansState();
}

class _SshGuardBansState extends State<SshGuardBans> {
  bool _all = false;
  String? _failure;

  Future<void> _unban(String address) async {
    final l = AppLocalizations.of(context);
    setState(() => _failure = null);
    final issue = await widget.controller.runner.sshGuard.unban(address);
    if (!mounted) return;
    setState(
      () => _failure = issue == null
          ? null
          : l.sshGuardUnbanFailed(address, sshGuardIssueLabel(l, issue)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = widget.controller, guard = c.runner.sshGuard;
    final bans = widget.bans;
    final banned = guard.state?.banned ?? bans.length;
    final shown = _all || bans.length <= SshGuardBans.shortList
        ? bans
        : bans.take(SshGuardBans.shortList).toList();
    final reason = _actionReason(l, c);
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSettingsSection(
          key: const ValueKey('ssh-guard-bans'),
          title: l.sshGuardBansTitle,
          count: banned,
          child: AppAnimatedSize(
            motion: widget.motion,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (bans.isEmpty)
                  ListTile(
                    key: const ValueKey('ssh-guard-bans-none'),
                    title: Text(l.sshGuardBansNone),
                  ),
                for (final (i, ban) in shown.indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  ListTile(
                    key: ValueKey('ssh-guard-ban-${ban.address}'),
                    title: Text(ban.address),
                    subtitle: switch (ban.left) {
                      null => null,
                      final left when left.inSeconds < 60 => Text(
                        l.sshGuardBanEnding,
                      ),
                      final left => Text(l.sshGuardBanLeft(wholeMinutes(left))),
                    },
                    trailing: guard.unbanning == ban.address
                        ? const AppBusyIcon()
                        : AppDisabledReason(
                            reason: reason,
                            child: TextButton(
                              key: ValueKey('ssh-guard-unban-${ban.address}'),
                              onPressed: reason == null && !guard.acting
                                  ? () => _unban(ban.address)
                                  : null,
                              child: Text(l.sshGuardUnban),
                            ),
                          ),
                  ),
                ],
                if (shown.length < bans.length)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('ssh-guard-bans-all'),
                      onPressed: () => setState(() => _all = true),
                      child: Text(l.sshGuardBansShowAll(bans.length)),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (banned > bans.length)
          Padding(
            padding: const EdgeInsets.only(top: AppLayout.smallGap),
            child: Text(
              key: const ValueKey('ssh-guard-bans-more'),
              l.sshGuardBansMore(banned - bans.length),
              style: small,
            ),
          ),
        if (_failure case final failure?)
          AppNotice(
            key: const ValueKey('ssh-guard-unban-failed'),
            message: failure,
            error: true,
          ),
      ],
    );
  }
}
