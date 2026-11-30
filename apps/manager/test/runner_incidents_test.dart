import 'dart:convert';

import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/ssh/runner_incidents_view.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'runner_support.dart';
import 'ssh_support.dart';

Map<String, dynamic> incidentFixture() => {
  'state': 'active',
  'history': 'ready',
  'version': 'v92',
  'server': 'private.example',
  'events': [
    {
      'at': 1700000000,
      'result': 'signal',
      'version': 'v92',
      'signal': 'KILL',
      'stderr': 'private.example TOKEN=canary',
    },
  ],
};

class IncidentTransport extends FakeRunnerTransport {
  IncidentTransport([Map<String, dynamic>? incidents])
    : incidents = incidents ?? incidentFixture(),
      super(MemoryRunnerJournal());

  final Map<String, dynamic> incidents;

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    if (request.json['action'] == 'incident_report') {
      return RunnerResponse.fromJson({
        'version': 1,
        'code': 'ok',
        'jobs': <Object?>[],
        'alive': false,
        'incidents': incidents,
      });
    }
    return super.request(request, cancellation, sudoPassword: sudoPassword);
  }
}

/// Opens the Service history sheet of a connected server whose runner
/// reports [incidents], at [width] and text ×2.
Future<SshController> openSheet(
  WidgetTester tester,
  Map<String, dynamic> incidents, {
  double width = 390,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final vault = FakeVault();
  final connector = FakeConnector();
  final c = controller(vault, connector);
  await prepare(c);
  await c.save();
  vault.saved = vault.saved!.withHostKey(connector.key);
  connector.connection.runner = IncidentTransport(incidents);
  await c.connect();
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      theme: AppTheme.create(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: c,
          builder: (context, _) => RunnerIncidentsTile(controller: c),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Service history'));
  await tester.pumpAndSettle();
  return c;
}

/// [finder] inside the open sheet (compact) or dialog (wider), not on the
/// page behind it.
Finder inSheet(Finder finder) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is BottomSheet || widget is Dialog,
  ),
  matching: finder,
);

/// The report button of the sheet, whose class says its emphasis.
Finder reportButton<T extends ButtonStyleButton>() => find.ancestor(
  of: find.text('Report preview'),
  matching: find.byWidgetPredicate((widget) => widget is T),
);

Future<void> closeSheet(WidgetTester tester, SshController c) async {
  await tester.pumpWidget(const SizedBox.shrink());
  c.dispose();
  c.network.dispose();
}

void main() {
  test('exports only allowed fields and keeps SSH loss distinct', () {
    final report = RunnerIncidentReport.fromJson(incidentFixture());
    final json = jsonDecode(
      report.export(
        observedAt: DateTime.utc(2026, 11, 30, 12),
        sshConnected: false,
        stale: true,
        appVersion: '0.1.5+105',
      ),
    );
    expect(json, {
      'formatVersion': 1,
      'appVersion': '0.1.5+105',
      'observedAt': '2026-11-30T12:00:00.000Z',
      'stale': true,
      'sshConnected': false,
      'runnerState': 'active',
      'history': 'ready',
      'runnerVersion': 'v92',
      'incidents': [
        {
          'at': '2023-11-14T22:13:20.000Z',
          'result': 'signal',
          'runnerVersion': 'v92',
          'signal': 'KILL',
        },
      ],
    });
  });

  test('rejects unrestricted strings inside allowed fields', () {
    final raw = incidentFixture();
    raw['events'][0]['signal'] = 'private.example';
    expect(() => RunnerIncidentReport.fromJson(raw), throwsFormatException);
  });

  for (final width in [390.0, 700.0, 1000.0, 1400.0]) {
    testWidgets(
      'SSH loss retains the last report at width $width and text ×2',
      (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final vault = FakeVault();
        final connector = FakeConnector();
        final c = controller(vault, connector);
        try {
          await prepare(c);
          await c.save();
          vault.saved = vault.saved!.withHostKey(connector.key);
          connector.connection.runner = IncidentTransport();
          await c.connect();
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              theme: AppTheme.create(Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: c,
                  builder: (context, _) => RunnerIncidentsTile(controller: c),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('Last failure'), findsOneWidget);
          connector.connection.close();
          await tester.pumpAndSettle();
          const outage = 'No SSH connection. Service status is unknown.';
          expect(find.text(outage), findsOneWidget);

          await tester.tap(find.text('Service history'));
          await tester.pumpAndSettle();
          expect(find.text(outage), findsWidgets);
          expect(find.byType(AppStatusCard), findsOneWidget);
          expect(find.text('Recent failures'), findsOneWidget);
          expect(find.text('Unexpected exit'), findsOneWidget);
          final preview = find.text('Report preview');
          await tester.ensureVisible(preview);
          await tester.pumpAndSettle();
          await tester.tap(preview);
          await tester.pumpAndSettle();
          final report = tester.widget<SelectableText>(
            find.byType(SelectableText),
          );
          expect(report.data, contains('"sshConnected": false'));
          expect(report.data, contains('"stale": true'));
          expect(report.data, isNot(contains('private.example')));
          if (width == 390.0) {
            final messenger = TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger;
            const launcher = MethodChannel('plugins.flutter.io/url_launcher');
            final actions = <String>[];
            String? summary;
            Uri? opened;
            messenger.setMockMethodCallHandler(SystemChannels.platform, (
              call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                actions.add('copy');
                summary = call.arguments['text'] as String;
              }
              return null;
            });
            messenger.setMockMethodCallHandler(launcher, (call) async {
              expect(call.method, 'launch');
              actions.add('open');
              opened = Uri.parse(call.arguments['url'] as String);
              return true;
            });
            addTearDown(() {
              messenger.setMockMethodCallHandler(SystemChannels.platform, null);
              messenger.setMockMethodCallHandler(launcher, null);
            });
            final github = find.byKey(const ValueKey('feedback-github'));
            await tester.ensureVisible(github);
            await tester.tap(github);
            await tester.pumpAndSettle();

            expect(actions, ['copy', 'open']);
            expect(summary, contains('"sshConnected": false'));
            expect(summary, contains('"occurrences": 1'));
            expect(summary, contains('"signal": "KILL"'));
            expect(summary, isNot(contains('private.example')));
            expect(summary, isNot(contains('runnerState')));
            expect(summary, isNot(contains('2023-11-14')));
            expect(opened?.scheme, 'https');
            expect(opened?.host, 'github.com');
            expect(opened?.path, '/CyberCat2033/AntiRKN/issues/new');
            expect(
              opened?.queryParameters.keys,
              unorderedEquals(['title', 'body']),
            );
            expect(opened?.queryParameters['title'], '[Bug] Runner service');
            expect(
              opened?.queryParameters['body'],
              contains('Paste the copied summary.'),
            );
            expect(opened.toString(), isNot(contains('KILL')));
          }
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          c.dispose();
          c.network.dispose();
        }
      },
    );
  }

  for (final width in [390.0, 1000.0]) {
    testWidgets('a failed service leads with an error card at width $width', (
      tester,
    ) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final c = await openSheet(tester, {
        'state': 'failed',
        'result': 'start-limit-hit',
        'history': 'ready',
        'version': 'v92',
        // Recorded order, oldest first, as the runner sends it.
        'events': [
          {'at': now - 86400 * 3, 'result': 'timeout', 'version': 'v92'},
          {'at': now - 120, 'result': 'oom-kill', 'version': 'v92'},
          {'at': now - 60, 'result': 'oom-kill', 'version': 'v92'},
        ],
      }, width: width);
      try {
        final card = tester.widget<AppStatusCard>(find.byType(AppStatusCard));
        expect(card.tone, AppStatusCardTone.error);
        expect(card.title, 'Service failed. Restart limit reached.');
        expect(card.message, startsWith('Last checked · Today, '));
        expect(inSheet(find.text('Out of memory')), findsOneWidget);
        expect(inSheet(find.text('2 times')), findsOneWidget);
        expect(inSheet(find.text('Timed out')), findsOneWidget);
        expect(find.textContaining('Today, '), findsWidgets);
        expect(reportButton<FilledButton>(), findsOneWidget);
        expect(reportButton<OutlinedButton>(), findsNothing);
        expect(find.byType(AppEmptyState), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await closeSheet(tester, c);
      }
    });

    testWidgets('a running service without failures at width $width', (
      tester,
    ) async {
      final c = await openSheet(tester, {
        'state': 'active',
        'history': 'ready',
        'version': 'v92',
        'events': <Object?>[],
      }, width: width);
      try {
        final card = tester.widget<AppStatusCard>(find.byType(AppStatusCard));
        expect(card.tone, AppStatusCardTone.ok);
        expect(card.title, 'Service is running');
        expect(inSheet(find.text('No failures recorded yet')), findsOneWidget);
        expect(
          inSheet(
            find.text(
              'Crashes, out-of-memory stops and timeouts will show up here.',
            ),
          ),
          findsOneWidget,
        );
        expect(reportButton<OutlinedButton>(), findsOneWidget);
        expect(reportButton<FilledButton>(), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await closeSheet(tester, c);
      }
    });
  }
}
