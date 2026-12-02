import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/legal/disclaimer.dart';
import 'package:tunhub/main.dart';
import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_storage/tunhub_storage.dart';

import 'workspace_support.dart';

const _accept = ValueKey('agreement-accept');
const _checkbox = ValueKey('agreement-checkbox');

bool _enabled(WidgetTester tester, Key key) {
  final widget = tester.widget(find.byKey(key));
  return switch (widget) {
    CheckboxListTile(:final onChanged) => onChanged != null,
    ButtonStyleButton(:final onPressed) => onPressed != null,
    _ => throw StateError('$widget'),
  };
}

void main() {
  testWidgets('the first launch asks to read and accept the disclaimer once', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(390, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory directory;
    final opened = <WorkspaceDatabase>[];
    Future<WorkspaceDatabase> open() async {
      final db = await WorkspaceDatabase.openIsolated(
        '${directory.path}/workspace.sqlite',
        key: SecretKeyData(List.filled(32, 7)),
      );
      opened.add(db);
      return db;
    }

    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('disclaimer-');
      final db = await open();
      await db.writeLanguage(AppLanguage.en);
      await db.writeSetting('googleAutoSync', 'false');
      await db.close();
    });
    addTearDown(
      () => tester.runAsync(() async {
        for (final db in opened) {
          await db.close();
        }
        await directory.delete(recursive: true);
      }),
    );

    await tester.pumpWidget(
      WorkspaceLauncher(
        openWorkspace: open,
        backgroundChecks: false,
        disclaimer: true,
      ),
    );
    await settleWorkspaceUntil(
      tester,
      () => find.byKey(const ValueKey('disclaimer')).evaluate().isNotEmpty,
    );
    expect(find.byKey(const ValueKey('disclaimer')), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
    // Unread: neither the checkbox nor the button can be used yet.
    expect(find.text('Scroll the text to the end'), findsOneWidget);
    expect(_enabled(tester, _checkbox), isFalse);
    expect(_enabled(tester, _accept), isFalse);
    await tester.tap(find.byKey(_checkbox));
    await tester.pump();
    expect(_enabled(tester, _accept), isFalse);

    // Half way is not the end.
    await tester.drag(
      find.byKey(const ValueKey('agreement-text')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(_enabled(tester, _checkbox), isFalse);

    await tester.scrollUntilVisible(
      find.text('7. Acceptance'),
      300,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('agreement-text')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.drag(
      find.byKey(const ValueKey('agreement-text')),
      const Offset(0, -2000),
    );
    await tester.pumpAndSettle();
    expect(_enabled(tester, _checkbox), isTrue);
    expect(find.text('Scroll the text to the end'), findsNothing);
    expect(_enabled(tester, _accept), isFalse);

    // Scrolling back up keeps it read.
    await tester.drag(
      find.byKey(const ValueKey('agreement-text')),
      const Offset(0, 600),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_checkbox));
    await tester.pump();
    expect(_enabled(tester, _accept), isTrue);
    await tester.tap(find.byKey(_accept));
    await settleWorkspaceUntil(
      tester,
      () => find.text('Settings').evaluate().isNotEmpty,
    );
    expect(find.byKey(const ValueKey('disclaimer')), findsNothing);
    expect(find.text('Settings'), findsWidgets);
    // The launcher asks only while this is pending: the next launch opens
    // the app directly.
    expect(
      await tester.runAsync(
        () => opened.last.readSetting(disclaimerSettingKey),
      ),
      disclaimerRevision,
    );
    expect(await tester.runAsync(() => disclaimerPending(opened.last)), false);
    await tester.pumpWidget(const SizedBox.shrink());
    await settleWorkspace(tester);
  });

  testWidgets('a text that fits without scrolling counts as read', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1400, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var accepted = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AppAgreementPage(
          title: 'Terms',
          readHint: 'Scroll',
          acknowledgement: 'I accept',
          acceptLabel: 'Accept',
          onAccept: () async => accepted++,
          children: const [Text('Short.')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_enabled(tester, _checkbox), isTrue);
    expect(find.byKey(const ValueKey('agreement-progress')), findsNothing);
    expect(find.byKey(const ValueKey('agreement-decline')), findsNothing);
    await tester.tap(find.byKey(_checkbox));
    await tester.pump();
    await tester.tap(find.byKey(_accept));
    await tester.pump();
    expect(accepted, 1);
  });

  testWidgets('the disclaimer lays out at every width and at text x2', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    for (final locale in const [Locale('ru'), Locale('en')]) {
      for (final width in const [390.0, 700.0, 1000.0, 1400.0]) {
        for (final scale in const [1.0, 2.0]) {
          tester.view
            ..physicalSize = Size(width, 800)
            ..devicePixelRatio = 1;
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: MediaQuery.withClampedTextScaling(
                minScaleFactor: scale,
                maxScaleFactor: scale,
                child: DisclaimerPage(onAccept: () async {}, onDecline: () {}),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '$locale $width x$scale',
          );
          expect(_enabled(tester, _checkbox), isFalse);
          final accept = tester.getRect(find.byKey(_accept));
          expect(accept.bottom, lessThanOrEqualTo(800));
          expect(accept.height, greaterThanOrEqualTo(40));
        }
      }
    }
  });
}
