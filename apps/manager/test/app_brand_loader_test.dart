import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget app({
    required ThemeData theme,
    bool still = false,
    Widget child = const AppBrandLoader(semanticsLabel: 'Loading data…'),
  }) => MaterialApp(
    theme: theme,
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(400, 400),
        disableAnimations: still,
      ),
      child: Scaffold(body: Center(child: child)),
    ),
  );

  RenderObject mark(WidgetTester tester) => tester.renderObject(
    find.descendant(
      of: find.byType(AppBrandLoader),
      matching: find.byType(CustomPaint),
    ),
  );

  testWidgets('the brand loader runs only while animations are on', (
    tester,
  ) async {
    final theme = AppTheme.create(Brightness.light);
    await tester.pumpWidget(app(theme: theme, still: true));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(find.bySemanticsLabel('Loading data…'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBrandLoader),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );

    // Turning animations on starts the loop, turning them off stops it.
    await tester.pumpWidget(app(theme: theme));
    expect(tester.binding.transientCallbackCount, 1);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(app(theme: theme, still: true));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);

    // Leaving while it runs disposes the ticker without errors.
    await tester.pumpWidget(app(theme: theme));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(app(theme: theme, child: const SizedBox()));
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the brand loader paints with theme roles in light and dark', (
    tester,
  ) async {
    final themes = [
      AppTheme.create(Brightness.light),
      AppTheme.create(Brightness.dark),
      AppTheme.create(
        Brightness.dark,
        dynamicScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff00897b),
          brightness: Brightness.dark,
        ),
      ),
    ];
    for (final theme in themes) {
      final scheme = theme.colorScheme;
      for (final still in [true, false]) {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(app(theme: theme, still: still));
        // A third into the loop the globe is lit and no arc carries light.
        await tester.pump(const Duration(milliseconds: 891));
        // The ring in primary, then the server blades in secondaryContainer.
        expect(
          mark(tester),
          paints
            ..path(color: scheme.primary)
            ..path(color: scheme.primary)
            ..path(color: scheme.primary)
            ..rrect(color: scheme.secondaryContainer),
          reason: '${scheme.brightness} still=$still',
        );
      }
    }
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
