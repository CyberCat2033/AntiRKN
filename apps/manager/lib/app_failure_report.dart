import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';

import 'app_failure_journal.dart';
import 'app_strings.dart';
import 'github_feedback.dart';
import 'l10n/app_localizations.dart';
import 'update/app_update_controller.dart';

class AppStartupFailureNotice extends StatelessWidget {
  const AppStartupFailureNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final journal = AppFailureScope.of(context);
    if (journal == null || !journal.hasStartupNotice) {
      return const SizedBox.shrink();
    }
    final l = AppLocalizations.of(context);
    return AppNotice(
      key: const ValueKey('app-startup-failure-notice'),
      message: l.appFailureStartupNotice,
      icon: Icons.bug_report_outlined,
      liveRegion: true,
      action: AppActionRow(
        children: [
          TextButton(
            key: const ValueKey('app-startup-failure-open'),
            onPressed: () => showAppFailureReport(context),
            child: Text(l.appFailureViewReport),
          ),
          TextButton(
            onPressed: journal.dismissStartupNotice,
            child: Text(l.appFailureDismiss),
          ),
        ],
      ),
    );
  }
}

Future<void> showAppFailureReport(BuildContext context) {
  final l = AppLocalizations.of(context);
  final version = AppUpdateScope.of(context)?.installed?.version;
  final journal = AppFailureScope.read(context);
  final history = journal?.history();
  final failures = history?.entries.reversed ?? const <AppFailure>[];
  final summary = githubIssueSummary(
    appVersion: version,
    appFailures: failures,
  );
  final preview = showAppAdaptiveDetails(
    context,
    title: l.githubIssueReportProblem,
    builder: (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (failures.isNotEmpty)
          AppExpansionTile(
            title: Text(l.appFailureHistory),
            children: [
              for (final failure in failures)
                ListTile(
                  title: Text(_label(l, failure)),
                  subtitle: Text(
                    '${l.formatDateTime(failure.lastSeen.toLocal())} · ${failure.code.name}',
                  ),
                ),
            ],
          ),
        SelectableText(summary, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: AppLayout.gap),
        GitHubIssueAction(kind: GitHubIssueKind.app, summary: summary),
      ],
    ),
  );
  if (history != null) journal?.review(history.revision);
  return preview;
}

String _label(AppLocalizations l, AppFailure failure) {
  final label = failure.source == AppFailureSource.flutter
      ? l.appFailureFlutter
      : l.appFailureDart;
  return failure.occurrences == 1
      ? label
      : l.incidentRepeated(label, failure.occurrences);
}
