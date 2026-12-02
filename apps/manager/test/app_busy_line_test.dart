import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child, {bool still = false, double textScale = 1}) =>
    MaterialApp(
      theme: AppTheme.create(Brightness.dark),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: still,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [child],
            ),
          ),
        ),
      ),
    );

const _label = 'Waiting to be published';

void main() {
  testWidgets('short work does not flash; shown work stays its minimum', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const AppBusyLine(label: _label)));
    expect(find.byType(AppBusyIcon), findsNothing);

    // Work that ends before the delay leaves no trace.
    await tester.pump(AppDelayedStatus.delay ~/ 2);
    await tester.pumpWidget(
      _app(const AppBusyLine(label: _label, busy: false)),
    );
    await tester.pump(AppDelayedStatus.delay);
    expect(find.text(_label), findsNothing);

    await tester.pumpWidget(_app(const AppBusyLine(label: _label)));
    await tester.pump(AppDelayedStatus.delay);
    await tester.pump(AppMotion.standard);
    expect(find.byType(AppBusyIcon), findsOneWidget);
    expect(find.text(_label), findsOneWidget);

    await tester.pumpWidget(
      _app(const AppBusyLine(label: _label, busy: false)),
    );
    await tester.pump();
    expect(find.byType(AppBusyIcon), findsOneWidget, reason: 'held');
    await tester.pump(AppDelayedStatus.hold);
    await tester.pump(AppMotion.standard);
    expect(find.byType(AppBusyIcon), findsNothing);
  });

  testWidgets('keepLabel leaves the status text while nothing runs', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(const AppBusyLine(label: _label, busy: false, keepLabel: true)),
    );
    expect(find.text(_label), findsOneWidget);
    expect(find.byType(AppBusyIcon), findsNothing);

    await tester.pumpWidget(
      _app(const AppBusyLine(label: _label, keepLabel: true)),
    );
    await tester.pump();
    // Before the delay: still the plain text, once.
    expect(find.text(_label), findsOneWidget);
    expect(find.byType(AppBusyIcon), findsNothing);
    await tester.pump(AppDelayedStatus.delay);
    await tester.pump(AppMotion.standard);
    expect(find.text(_label), findsOneWidget);
    expect(find.byType(AppBusyIcon), findsOneWidget);

    await tester.pumpWidget(
      _app(const AppBusyLine(label: _label, busy: false, keepLabel: true)),
    );
    await tester.pump(AppDelayedStatus.hold);
    await tester.pump(AppMotion.standard);
    expect(find.text(_label), findsOneWidget);
    expect(find.byType(AppBusyIcon), findsNothing);
  });

  testWidgets('the pill is as wide as its words and announced', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const AppBusyLine(label: _label)));
    await tester.pump(AppDelayedStatus.delay);
    await tester.pump(AppMotion.standard);

    final pill = find
        .ancestor(of: find.text(_label), matching: find.byType(Material))
        .first;
    expect(tester.getSize(pill).width, lessThan(400));
    final node = tester.getSemantics(pill);
    expect(node.label, _label);
    expect(node.flagsCollection.isLiveRegion, isTrue);
    expect(
      find.descendant(
        of: find.byType(AppBusyIcon),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('long words wrap at width 390 and text ×2', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const long =
        'Returning: the server receives the current client access. '
        'It returns to profiles once the server confirms it.';
    await tester.pumpWidget(_app(const AppBusyLine(label: long), textScale: 2));
    await tester.pump(AppDelayedStatus.delay);
    await tester.pump(AppMotion.standard);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text(long)).height, greaterThan(60));
  });

  testWidgets('with animations off the ring stands still', (tester) async {
    await tester.pumpWidget(
      _app(const AppBusyLine(label: _label), still: true),
    );
    await tester.pump(AppDelayedStatus.delay);
    await tester.pump();
    final ring = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(ring.value, appStillProgress);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the overlay does not move what lies under it', (tester) async {
    Widget overlay(bool busy) => SizedBox(
      height: 300,
      child: AppBusyOverlay(
        busy: busy,
        label: _label,
        child: const Column(
          children: [SizedBox(key: ValueKey('row'), height: 48, width: 200)],
        ),
      ),
    );
    await tester.pumpWidget(_app(overlay(false)));
    final before = tester.getTopLeft(find.byKey(const ValueKey('row')));

    await tester.pumpWidget(_app(overlay(true)));
    await tester.pump(AppDelayedStatus.delay);
    await tester.pump(AppMotion.standard);
    expect(find.text(_label), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey('row'))), before);
    final pill = find
        .ancestor(of: find.text(_label), matching: find.byType(Material))
        .first;
    expect(tester.widget<Material>(pill).elevation, greaterThan(0));
  });

  testWidgets('a busy form action shows the shared ring', (tester) async {
    await tester.pumpWidget(
      _app(
        AppFormAction(
          icon: Icons.refresh,
          label: 'Check',
          onPressed: () {},
          busy: true,
        ),
      ),
    );
    expect(find.byType(AppBusyIcon), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsNothing);
  });
}
