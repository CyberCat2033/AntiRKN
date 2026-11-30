import 'dart:convert';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_storage/antirkn_storage.dart' show openExternalUrl;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/app_localizations.dart';

final appRepository = Uri.parse('https://github.com/CyberCat2033/AntiRKN');

enum GitHubIssueKind { app, runner }

String githubIssueSummary({
  String? appVersion,
  RunnerIncidentReport? runner,
  bool? sshConnected,
  bool runnerStateCurrent = false,
  ({RunnerIncident event, int count})? latestFailure,
  Iterable<AppFailure> appFailures = const [],
}) {
  final data = {
    'appVersion': ?RunnerIncidentReport.validatedAppVersion(appVersion),
    'platform': defaultTargetPlatform.name,
    if (appFailures.isNotEmpty)
      'appFailures': appFailures
          .take(5)
          .map((failure) => failure.summary)
          .toList(),
    'runnerVersion': ?runner?.version,
    'sshConnected': ?sshConnected,
    'runnerState': ?(runnerStateCurrent ? runner?.state : null),
    'systemdResult': ?(runnerStateCurrent ? runner?.result : null),
    if (latestFailure case (event: final event, count: final count))
      'lastRecordedFailure': {
        'result': event.result,
        'runnerVersion': ?event.version,
        'signal': ?event.signal,
        'exitStatus': ?event.exitStatus,
        'occurrences': count,
      },
  };
  final json = const JsonEncoder.withIndent('  ').convert(data);
  return '```json\n$json\n```';
}

class GitHubIssueAction extends StatefulWidget {
  const GitHubIssueAction({
    required this.kind,
    required this.summary,
    super.key,
  });

  final GitHubIssueKind kind;
  final String summary;

  @override
  State<GitHubIssueAction> createState() => _GitHubIssueActionState();
}

enum _IssueActionState { idle, opening, copied, clipboardFailed, browserFailed }

class _GitHubIssueActionState extends State<GitHubIssueAction> {
  _IssueActionState _state = _IssueActionState.idle;

  Future<void> _openIssue() async {
    final l = AppLocalizations.of(context);
    final issue = appRepository.replace(
      path: '${appRepository.path}/issues/new',
      queryParameters: {
        'title': switch (widget.kind) {
          GitHubIssueKind.app => l.githubIssueAppTitle,
          GitHubIssueKind.runner => l.githubIssueRunnerTitle,
        },
        'body': l.githubIssueTemplate,
      },
    );
    setState(() => _state = _IssueActionState.opening);
    try {
      await Clipboard.setData(ClipboardData(text: widget.summary));
    } catch (_) {
      if (mounted) setState(() => _state = _IssueActionState.clipboardFailed);
      return;
    }
    if (!mounted) return;

    var opened = false;
    try {
      opened = await openExternalUrl(issue);
    } catch (_) {
      // A clipboard copy remains available when the browser cannot start.
    }
    if (mounted) {
      setState(
        () => _state = opened
            ? _IssueActionState.copied
            : _IssueActionState.browserFailed,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final message = switch (_state) {
      _IssueActionState.copied => l.githubIssueSummaryCopied,
      _IssueActionState.clipboardFailed => l.githubIssueCopyFailed,
      _IssueActionState.browserFailed => l.githubIssueBrowserFailed,
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l.githubIssuePublicNotice,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: AppLayout.gap),
        FilledButton.tonalIcon(
          key: const ValueKey('feedback-github'),
          onPressed: _state == _IssueActionState.opening ? null : _openIssue,
          icon: const Icon(Icons.open_in_new),
          label: Text(l.githubIssueCopyAndOpen),
        ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.only(top: AppLayout.gap),
            child: AppNotice(
              message: message,
              error: _state != _IssueActionState.copied,
              liveRegion: true,
              margin: EdgeInsets.zero,
            ),
          ),
      ],
    );
  }
}
