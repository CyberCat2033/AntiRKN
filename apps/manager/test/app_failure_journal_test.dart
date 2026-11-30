import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/app_failure_journal.dart';
import 'package:antirkn_manager/app_failure_report.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/main.dart';
import 'package:antirkn_storage/antirkn_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _fixtureTrace = StackTrace.fromString(
  '#0 secret (file:///home/person/credential.dart:17:2)\n'
  '#1 execute (package:antirkn_manager/ssh/controller.dart:214:3)',
);

void main() {
  late Directory directory;
  late LocalAppFailureStore store;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('antirkn-app-failure-');
    store = LocalAppFailureStore(directory);
  });

  tearDown(() => directory.deleteSync(recursive: true));

  AppFailureJournal journal() {
    final journal = AppFailureJournal(openStore: () async => store);
    addTearDown(journal.dispose);
    return journal;
  }

  test(
    'first launch buffers safely, restart reads and acknowledges the journal',
    () async {
      final first = journal()..appVersion = '0.1.5+105';
      first.record(
        AppFailureSource.flutter,
        StateError('secret-token'),
        _fixtureTrace,
      );
      await first.initialise();
      expect(first.hasStartupNotice, isFalse);
      first.record(
        AppFailureSource.flutter,
        StateError('other-token'),
        _fixtureTrace,
      );
      first.flush();
      final file = File('${directory.path}/app-failures-v1.json');
      expect(file.readAsStringSync(), isNot(contains('token')));
      expect(file.readAsStringSync(), isNot(contains('/home/person')));
      expect(file.readAsStringSync(), isNot(contains('controller.dart')));

      final restarted = journal();
      await restarted.initialise();
      expect(restarted.hasStartupNotice, isTrue);
      final report = restarted.history();
      final failure = report.entries.single;
      expect(failure.source, AppFailureSource.flutter);
      expect(failure.code, AppFailureCode.state);
      expect(failure.area, AppFailureArea.ssh);
      expect(failure.line, 214);
      expect(failure.occurrences, 2);
      expect(failure.appVersion, '0.1.5+105');

      // A new error between opening and acknowledging an older report stays new.
      restarted.record(AppFailureSource.dart, ArgumentError('secret'), null);
      restarted.review(report.revision);
      expect(restarted.hasStartupNotice, isFalse);
      final next = journal();
      await next.initialise();
      expect(next.hasStartupNotice, isTrue);
      expect(next.history().entries.last.code, AppFailureCode.argument);
      next.dismissStartupNotice();

      final reviewed = journal();
      await reviewed.initialise();
      expect(reviewed.hasStartupNotice, isFalse);
      expect(reviewed.history().entries, hasLength(2));
    },
  );

  test('a bounded journal recovers after a damaged file', () {
    final file = File('${directory.path}/app-failures-v1.json');
    file.writeAsStringSync('garbage that contains a fake secret');
    expect(store.read().entries, isEmpty);
    for (var index = 0; index < appFailureJournalLimit + 5; index++) {
      store.append([
        AppFailure(
          source: AppFailureSource.dart,
          code: AppFailureCode.format,
          area: AppFailureArea.storage,
          line: index + 1,
          lastSeen: DateTime.utc(2026),
        ),
      ]);
    }
    final entries = store.read().entries;
    expect(entries, hasLength(appFailureJournalLimit));
    expect(entries.first.line, 6);
    expect(entries.last.line, appFailureJournalLimit + 5);
    expect(file.readAsStringSync(), isNot(contains('fake secret')));
  });

  testWidgets(
    'Flutter and root Dart callbacks preserve their previous handlers',
    (tester) async {
      final capture = AppFailureJournal(openStore: () async => store);
      // TestPlatformDispatcher's onError setter is a no-op in this SDK.
      final dispatcher = PlatformDispatcher.instance;
      final previousFlutter = FlutterError.onError;
      final previousDart = dispatcher.onError;
      var flutterCalls = 0;
      var dartCalls = 0;
      try {
        await capture.initialise();
        FlutterError.onError = (_) => flutterCalls++;
        dispatcher.onError = (_, _) {
          dartCalls++;
          return true;
        };
        installAppFailureHandlers(capture, dispatcher);
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: StateError('secret'),
            stack: _fixtureTrace,
          ),
        );
        expect(
          dispatcher.onError!(ArgumentError('secret'), _fixtureTrace),
          isTrue,
        );
        expect(flutterCalls, 1);
        expect(dartCalls, 1);
        expect(store.read().entries.map((failure) => failure.source), [
          AppFailureSource.flutter,
          AppFailureSource.dart,
        ]);
      } finally {
        FlutterError.onError = previousFlutter;
        dispatcher.onError = previousDart;
        capture.dispose();
      }
    },
  );

  testWidgets('a workspace startup failure still allows opening the report', (
    tester,
  ) async {
    store.append([
      AppFailure(
        source: AppFailureSource.dart,
        code: AppFailureCode.state,
        lastSeen: DateTime.utc(2026),
      ),
    ]);
    final restarted = AppFailureJournal(openStore: () async => store);
    try {
      await restarted.initialise();
      await tester.pumpWidget(
        AppFailureScope(
          journal: restarted,
          child: WorkspaceLauncher(
            openWorkspace: () async =>
                throw StateError('workspace unavailable'),
            backgroundChecks: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('database-open-retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('app-startup-failure-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feedback-github')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('app-startup-failure-notice')),
        findsNothing,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      restarted.dispose();
    }
  });

  for (final width in [390.0, 700.0, 1000.0, 1400.0]) {
    testWidgets(
      'startup notice opens the local report at width $width and text ×2',
      (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        store.append([
          AppFailure(
            source: AppFailureSource.flutter,
            code: AppFailureCode.state,
            lastSeen: DateTime.utc(2026, 11, 30, 12),
          ),
        ]);
        final restarted = AppFailureJournal(openStore: () async => store);
        try {
          await restarted.initialise();
          await tester.pumpWidget(
            AppFailureScope(
              journal: restarted,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: const TextScaler.linear(2)),
                  child: child!,
                ),
                home: const Scaffold(body: AppStartupFailureNotice()),
              ),
            ),
          );
          final notice = find.byKey(
            const ValueKey('app-startup-failure-notice'),
          );
          expect(notice, findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('app-startup-failure-open')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Recent errors'), findsOneWidget);
          final summary = tester.widget<SelectableText>(
            find.byType(SelectableText),
          );
          expect(summary.data, contains('"appFailures"'));
          expect(summary.data, contains('"code": "state"'));
          expect(summary.data, isNot(contains('2026-11-30')));
          expect(store.read().hasUnreviewed, isFalse);
          expect(store.read().entries, hasLength(1));
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          restarted.dispose();
        }
      },
    );
  }
}
