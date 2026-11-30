import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The sheet and the dialog of details share one header and one scroll
/// layout: the same title, close button and bounded height on both.
void main() {
  Future<void> open(
    WidgetTester tester, {
    required double width,
    required double scale,
    required bool adaptive,
    bool disableAnimations = false,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.create(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: disableAnimations,
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open'),
                onPressed: () => adaptive
                    ? showAppAdaptiveDetails(
                        context,
                        title: 'A long title of the details window',
                        builder: (_) => Column(
                          children: [
                            for (var i = 0; i < 40; i++) Text('line $i'),
                          ],
                        ),
                      )
                    : showAppDetails(
                        context,
                        title: 'A long title of the details window',
                        children: [
                          for (var i = 0; i < 40; i++) Text('line $i'),
                        ],
                      ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
  }

  for (final adaptive in [false, true]) {
    for (final width in [390.0, 1000.0]) {
      for (final scale in [1.0, 2.0]) {
        for (final still in [false, true]) {
          testWidgets('details ${adaptive ? 'adaptive' : 'sheet'} at $width, '
              'text x$scale${still ? ', animations off' : ''}', (tester) async {
            await open(
              tester,
              width: width,
              scale: scale,
              adaptive: adaptive,
              disableAnimations: still,
            );
            expect(tester.takeException(), isNull);
            // The sheet on a phone, the dialog on a wide window.
            final dialog = adaptive && width >= AppLayout.compact;
            expect(find.byType(Dialog), dialog ? findsOneWidget : findsNothing);
            expect(
              find.byType(BottomSheet),
              dialog ? findsNothing : findsOneWidget,
            );
            // One header: the title and a localized close button.
            expect(
              find.text('A long title of the details window'),
              findsOneWidget,
            );
            expect(find.byTooltip('Закрыть'), findsOneWidget);
            // The body scrolls inside 80% of the window.
            final scroll = tester.getSize(
              find.byType(SingleChildScrollView).last,
            );
            expect(scroll.height, lessThanOrEqualTo(800 * .8 + .01));
            expect(scroll.width, lessThanOrEqualTo(dialog ? 560 : 680));
            await tester.tap(find.byTooltip('Закрыть'));
            await tester.pumpAndSettle();
            expect(find.byType(Dialog), findsNothing);
            expect(find.byType(BottomSheet), findsNothing);
          });
        }
      }
    }
  }
}
