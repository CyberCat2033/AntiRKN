import 'dart:async';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_storage/antirkn_storage.dart';
import 'package:flutter/material.dart';

import '../app_strings.dart';
import '../github_feedback.dart';
import '../l10n/app_localizations.dart';
import '../update/app_update_controller.dart';
import 'ssh_controller.dart';

class RunnerIncidentsTile extends StatelessWidget {
  const RunnerIncidentsTile({required this.controller, super.key});
  final SshController controller;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final snapshot = controller.runnerIncidentSnapshot;
    final report = snapshot?.report;
    final last = report?.events.firstOrNull;
    return ListTile(
      key: const ValueKey('runner-incidents'),
      leading: const Icon(Icons.history),
      title: Text(l.incidentTitle),
      subtitle: Text(
        (controller.incidentSnapshotStale || report?.state == 'failed')
            ? _status(l, controller, report)
            : last == null
            ? _history(l, report)
            : l.incidentLast(l.formatRecentDateTime(last.at.toLocal())),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        final version = AppUpdateScope.of(context)?.installed?.version;
        unawaited(controller.refreshRunnerIncidents());
        showAppAdaptiveDetails(
          context,
          title: l.incidentTitle,
          builder: (context) =>
              _IncidentDetails(controller: controller, version: version),
        );
      },
    );
  }
}

String _status(
  AppLocalizations l,
  SshController c,
  RunnerIncidentReport? report,
) {
  if (!c.incidentSshConnected) return l.incidentSshUnavailable;
  if (c.incidentSnapshotStale) {
    return l.incidentStatusUnavailable;
  }
  return switch (report?.state) {
    'active' => l.incidentRunning,
    'activating' => l.incidentStarting,
    'inactive' || 'deactivating' => l.incidentStopped,
    'failed' when report?.result == 'start-limit-hit' => l.incidentStartLimit,
    'failed' => l.incidentFailed,
    'missing' => l.incidentMissing,
    'unknown' => l.incidentStatusUnavailable,
    _ => l.incidentNotRead,
  };
}

String _history(AppLocalizations l, RunnerIncidentReport? report) =>
    switch (report?.history) {
      'ready' => l.incidentEmpty,
      'unsupported' => l.incidentUnsupported,
      'unavailable' => l.incidentHistoryUnavailable,
      _ => l.incidentNotRead,
    };

String _eventLabel(AppLocalizations l, RunnerIncident event) =>
    switch (event.result) {
      'oom-kill' => l.incidentOutOfMemory,
      'timeout' || 'watchdog' => l.incidentTimeout,
      _ => l.incidentCrash,
    };

IconData _eventIcon(RunnerIncident event) => switch (event.result) {
  'oom-kill' => Icons.memory,
  'timeout' || 'watchdog' => Icons.timer_outlined,
  _ => Icons.warning_amber_outlined,
};

class _IncidentDetails extends StatelessWidget {
  const _IncidentDetails({required this.controller, this.version});

  final SshController controller;
  final String? version;

  void _preview(
    BuildContext context,
    ({RunnerIncidentReport report, DateTime at})? snapshot,
  ) {
    final l = AppLocalizations.of(context);
    final stale = controller.incidentSnapshotStale;
    final captured =
        snapshot?.report ?? const RunnerIncidentReport.unobserved();
    final sshConnected = controller.incidentSshConnected;
    final export = captured.export(
      observedAt: snapshot?.at ?? DateTime.now(),
      stale: snapshot != null && stale,
      sshConnected: sshConnected,
      appVersion: version,
    );
    final summary = githubIssueSummary(
      appVersion: version,
      runner: captured,
      sshConnected: sshConnected,
      runnerStateCurrent: !stale,
      latestFailure: _groupEvents(captured.events).firstOrNull,
    );
    showAppAdaptiveDetails(
      context,
      title: l.incidentPreview,
      builder: (_) => _ReportPreview(export, summary),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final l = AppLocalizations.of(context);
      final colors = Theme.of(context).colorScheme;
      final snapshot = controller.runnerIncidentSnapshot;
      final report = snapshot?.report;
      final reading = controller.incidentReading;
      final connected = controller.incidentSshConnected;
      final state = connected && !controller.incidentSnapshotStale
          ? report?.state
          : null;
      final failed = state == 'failed';
      final groups = _groupEvents(report?.events ?? const []).toList();
      final preview = snapshot != null || controller.error != null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppStatusCard(
            title: _status(l, controller, report),
            message: snapshot == null
                ? null
                : l.incidentObserved(
                    l.formatRecentDateTime(snapshot.at.toLocal()),
                  ),
            tone: switch (state) {
              'active' => AppStatusCardTone.ok,
              'failed' => AppStatusCardTone.error,
              _ => AppStatusCardTone.neutral,
            },
            icon: switch (state) {
              _ when !connected => Icons.cloud_off_outlined,
              'active' => Icons.check,
              'failed' => Icons.priority_high,
              'activating' => Icons.hourglass_top,
              'inactive' || 'deactivating' => Icons.stop,
              'missing' => Icons.block,
              _ => Icons.question_mark,
            },
            busy: reading,
            action: IconButton(
              tooltip: l.incidentRefresh,
              onPressed:
                  reading ||
                      controller.busy ||
                      controller.runner.pollingPaused ||
                      controller.needsPrivilegeInput
                  ? null
                  : () async {
                      if (await controller.ensureConnected()) {
                        await controller.refreshRunnerIncidents();
                      }
                    },
              icon: const Icon(Icons.refresh),
            ),
          ),
          const SizedBox(height: AppLayout.gap),
          AppSectionHeading(
            title: l.incidentRecent,
            subheader: true,
            count: groups.isEmpty ? null : report!.events.length,
          ),
          if (groups.isNotEmpty)
            Card.filled(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final group in groups)
                    ListTile(
                      leading: Icon(
                        _eventIcon(group.event),
                        color: colors.error,
                      ),
                      title: Text(_eventLabel(l, group.event)),
                      subtitle: Text(
                        l.formatRecentDateTime(group.event.at.toLocal()),
                      ),
                      trailing: group.count == 1
                          ? null
                          : AppBadge(label: l.incidentTimes(group.count)),
                    ),
                ],
              ),
            )
          else if (!reading)
            AppEmptyState(
              icon: report?.history == 'ready'
                  ? Icons.verified_user_outlined
                  : Icons.history,
              title: _history(l, report),
              message: report?.history == 'ready' ? l.incidentEmptyHint : null,
            ),
          if (preview) ...[
            const SizedBox(height: AppLayout.gap),
            if (failed)
              FilledButton.tonalIcon(
                onPressed: () => _preview(context, snapshot),
                icon: const Icon(Icons.description_outlined),
                label: Text(l.incidentPreview),
              )
            else
              OutlinedButton.icon(
                onPressed: () => _preview(context, snapshot),
                icon: const Icon(Icons.description_outlined),
                label: Text(l.incidentPreview),
              ),
          ],
        ],
      );
    },
  );
}

Iterable<({RunnerIncident event, int count})> _groupEvents(
  List<RunnerIncident> events,
) sync* {
  var first = 0;
  while (first < events.length) {
    final event = events[first];
    var end = first + 1;
    while (end < events.length) {
      final other = events[end];
      final age = event.at.difference(other.at);
      if (other.result != event.result ||
          other.version != event.version ||
          other.signal != event.signal ||
          other.exitStatus != event.exitStatus ||
          age.isNegative ||
          age > const Duration(minutes: 5)) {
        break;
      }
      end++;
    }
    yield (event: event, count: end - first);
    first = end;
  }
}

class _ReportPreview extends StatefulWidget {
  const _ReportPreview(this.report, this.summary);

  final String report;
  final String summary;

  @override
  State<_ReportPreview> createState() => _ReportPreviewState();
}

class _ReportPreviewState extends State<_ReportPreview> {
  bool _saving = false;
  bool _failed = false;
  bool _saved = false;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _failed = false;
      _saved = false;
    });
    try {
      final saved = await saveRunnerIncidentReport(widget.report);
      if (mounted) setState(() => _saved = saved);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GitHubIssueAction(
          kind: GitHubIssueKind.runner,
          summary: widget.summary,
        ),
        const SizedBox(height: AppLayout.gap),
        Text(l.incidentPreviewInfo),
        const SizedBox(height: AppLayout.gap),
        SelectableText(
          widget.report,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (_failed) AppNotice(message: l.incidentSaveFailed, error: true),
        if (_saved) AppNotice(message: l.incidentSaved),
        AppActionRow(
          children: [
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(l.incidentSave),
            ),
          ],
        ),
      ],
    );
  }
}
