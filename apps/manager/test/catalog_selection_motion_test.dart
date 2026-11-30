import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_manager/catalog_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'selection moves content continuously and reverses without a jump',
    (tester) async {
      final active = ValueNotifier(false);
      addTearDown(active.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: active,
              builder: (context, selecting, _) => ListTile(
                leading: CatalogSelectionLeading(
                  active: selecting,
                  selected: false,
                  onChanged: (_) {},
                  child: const SizedBox(width: 40, height: 40),
                ),
                title: const Text('Server'),
              ),
            ),
          ),
        ),
      );
      double x() => tester.getTopLeft(find.text('Server')).dx;
      final initial = x();
      active.value = true;
      await tester.pump();
      expect(x(), initial);
      await tester.pump(const Duration(milliseconds: 110));
      expect(x(), greaterThan(initial));
      // The checkbox slot is the full 48 dp target (UI-67).
      expect(x(), lessThan(initial + 48));
      final halfway = x();
      active.value = false;
      await tester.pump();
      expect(x(), halfway);
      await tester.pumpAndSettle();
      expect(x(), initial);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'collapsing the head of a scrolled list leaves the rows in view in place',
    (tester) async {
      final selection = CatalogSelection();
      addTearDown(selection.dispose);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      // A progress banner that may appear in the head.
      final banner = ValueNotifier<double>(0);
      addTearDown(banner.dispose);
      // Nested as on the pages: padding with a top inset, then a group.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([selection, banner]),
              builder: (context, _) => CustomScrollView(
                controller: scroll,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.only(top: 16),
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        AppAnchoredSliver(
                          child: Column(
                            children: [
                              SizedBox(height: banner.value),
                              CatalogNormalContent(
                                selection: selection,
                                child: const SizedBox(height: 300),
                              ),
                            ],
                          ),
                        ),
                        SliverList.list(
                          children: [
                            for (var i = 0; i < 40; i++)
                              SizedBox(height: 72, child: Text('row $i')),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      double y() => tester.getTopLeft(find.text('row 3')).dy;

      scroll.jumpTo(500);
      await tester.pump();
      final scrolled = y();
      selection.start();
      // Every frame of the collapse, not only its end.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        expect(y(), moreOrLessEquals(scrolled));
      }
      await tester.pumpAndSettle();
      expect(y(), moreOrLessEquals(scrolled));
      expect(scroll.offset, moreOrLessEquals(200));
      selection.exit();
      await tester.pumpAndSettle();
      expect(y(), moreOrLessEquals(scrolled));
      expect(scroll.offset, moreOrLessEquals(500));

      // Wholly above the view, a growing head stays out of sight too.
      banner.value = 50;
      await tester.pump();
      expect(y(), moreOrLessEquals(scrolled));
      expect(scroll.offset, moreOrLessEquals(550));
      banner.value = 0;
      await tester.pump();
      expect(scroll.offset, moreOrLessEquals(500));

      // Partly in view: the offset cannot go above the head, the rest of it
      // leaves as usual.
      scroll.jumpTo(100);
      await tester.pump();
      final partial = y();
      selection.start();
      await tester.pumpAndSettle();
      expect(scroll.offset, moreOrLessEquals(16));
      expect(y(), moreOrLessEquals(partial - 216));
      selection.exit();
      await tester.pumpAndSettle();

      // A banner appearing in a head still in view is seen: the rows make
      // room for it.
      scroll.jumpTo(100);
      await tester.pump();
      final shown = y();
      banner.value = 50;
      await tester.pump();
      expect(scroll.offset, moreOrLessEquals(100));
      expect(y(), moreOrLessEquals(shown + 50));
      banner.value = 0;
      await tester.pump();

      // At the start the head collapses in view and the rows follow it.
      scroll.jumpTo(0);
      await tester.pump();
      final top = y();
      selection.start();
      await tester.pumpAndSettle();
      expect(scroll.offset, moreOrLessEquals(0));
      expect(y(), moreOrLessEquals(top - 300));
      expect(tester.takeException(), isNull);
    },
  );
}
