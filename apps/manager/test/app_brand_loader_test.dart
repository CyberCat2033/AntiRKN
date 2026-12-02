import 'package:tunhub_design_system/tunhub_design_system.dart';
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

  loadingViewTests();
}

void loadingViewTests() {
  Future<void> show(
    WidgetTester tester, {
    required Size screen,
    TargetPlatform platform = TargetPlatform.android,
    String label = 'Syncing',
    bool still = false,
  }) async {
    tester.view
      ..physicalSize = screen
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        // A changed platform would otherwise arrive through a theme lerp.
        themeAnimationDuration: Duration.zero,
        theme: AppTheme.create(Brightness.dark).copyWith(platform: platform),
        home: MediaQuery(
          data: MediaQueryData(size: screen, disableAnimations: still),
          child: Scaffold(body: AppBrandLoadingView(label: label)),
        ),
      ),
    );
  }

  testWidgets('the loading view keeps the mark centred, caption below', (
    tester,
  ) async {
    const desktop = AppBrandLoadingView.desktopScale;
    for (final (platform, screen, size, scale) in [
      (TargetPlatform.android, const Size(393, 852), 176.0, 1.0),
      (TargetPlatform.linux, const Size(1280, 800), 264.0 * desktop, desktop),
      (TargetPlatform.windows, const Size(1280, 800), 264.0 * desktop, desktop),
    ]) {
      await show(tester, screen: screen, platform: platform);
      final mark = tester.getRect(find.byType(AppBrandLoader));
      expect(mark.width, closeTo(size, 0.001), reason: '$platform');
      expect(mark.height, closeTo(size, 0.001), reason: '$platform');
      expect(mark.center.dx, closeTo(screen.width / 2, 0.001));
      expect(mark.center.dy, closeTo(screen.height / 2, 0.001));
      final caption = tester.getRect(find.byType(AppWaveText));
      // Under the shield tip (35.8 of the 88-unit viewport below centre).
      expect(caption.top, greaterThan(mark.center.dy + size * 35.8 / 88));
      expect(caption.center.dx, closeTo(mark.center.dx, 0.5));
      final letter = tester.widget<Text>(
        find
            .descendant(
              of: find.byType(AppWaveText),
              matching: find.byType(Text),
            )
            .first,
      );
      final titleMedium = AppTheme.create(
        Brightness.dark,
      ).textTheme.titleMedium!.fontSize!;
      expect(
        letter.style!.fontSize,
        closeTo(titleMedium * scale, 0.001),
        reason: '$platform',
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a small window shrinks the mark so the caption fits', (
    tester,
  ) async {
    await show(
      tester,
      screen: const Size(420, 280),
      platform: TargetPlatform.linux,
    );
    final mark = tester.getRect(find.byType(AppBrandLoader));
    expect(mark.width, lessThan(AppBrandLoadingView.desktopMark));
    expect(mark.center, const Offset(210, 140));
    expect(
      tester.getRect(find.byType(AppWaveText)).bottom,
      lessThanOrEqualTo(280.001),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the caption waves only while animations are on', (tester) async {
    const screen = Size(393, 852);
    await show(tester, screen: screen, still: true);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    expect(find.text('Syncing'), findsOneWidget);
    expect(find.bySemanticsLabel('Syncing'), findsOneWidget);

    await show(tester, screen: screen);
    // The mark and the caption each run one loop.
    expect(tester.binding.transientCallbackCount, 2);
    expect(find.text('S'), findsOneWidget);
    double lift(String letter) => tester
        .widget<Transform>(
          find.ancestor(
            of: find.text(letter),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .getTranslation()
        .y;
    // The first letter rises at the start of the wave, the last one later.
    await tester.pump(const Duration(milliseconds: 200));
    expect(lift('S'), lessThan(-1));
    expect(lift('g'), 0);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(lift('S'), 0);
    expect(lift('g'), lessThan(-1));
    expect(find.bySemanticsLabel('Syncing'), findsOneWidget);

    // A new stage fades in over the old one.
    await show(tester, screen: screen, label: 'Loading');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('S'), findsOneWidget);
    expect(find.text('L'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('S'), findsNothing);
    expect(find.bySemanticsLabel('Loading'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });
}
