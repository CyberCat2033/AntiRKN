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
            : l.incidentLast(l.formatDateTime(last.at.toLocal())),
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

class _IncidentDetails extends StatelessWidget {
  const _IncidentDetails({required this.controller, this.version});

  final SshController controller;
  final String? version;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final l = AppLocalizations.of(context);
      final snapshot = controller.runnerIncidentSnapshot;
      final report = snapshot?.report;
      final stale = controller.incidentSnapshotStale;
      final failed = !stale && report?.state == 'failed';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppNotice(
            message: _status(l, controller, report),
            error: failed,
            icon: failed ? Icons.error_outline : Icons.info_outline,
          ),
          if (snapshot != null)
            Text(
              l.incidentObserved(l.formatDateTime(snapshot.at.toLocal())),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (controller.incidentReading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppLayout.gap),
              child: LinearProgressIndicator(),
            ),
          AppActionRow(
            children: [
              TextButton.icon(
                onPressed:
                    controller.incidentReading ||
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
                label: Text(l.incidentRefresh),
              ),
              if (snapshot != null || controller.error != null)
                FilledButton.tonal(
                  onPressed: () {
                    final captured =
                        report ?? const RunnerIncidentReport.unobserved();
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
                  },
                  child: Text(l.incidentPreview),
                ),
            ],
          ),
          if (report?.events.isNotEmpty == true)
            for (final group in _groupEvents(report!.events))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.warning_amber_outlined),
                title: Text(
                  group.count == 1
                      ? _eventLabel(l, group.event)
                      : l.incidentRepeated(
                          _eventLabel(l, group.event),
                          group.count,
                        ),
                ),
                subtitle: Text(l.formatDateTime(group.event.at.toLocal())),
              )
          else if (!controller.incidentReading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppLayout.gap),
              child: Text(_history(l, report)),
            ),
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
