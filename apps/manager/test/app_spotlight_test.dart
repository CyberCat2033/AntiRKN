import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page with a target button, a plain button and a focusable field; the
/// spotlight shows while [active] is set.
class _Harness extends StatefulWidget {
  const _Harness({required this.events});
  final List<String> events;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  bool active = false, showTarget = true, hidden = false;
  double offset = 40;
  final field = FocusNode(debugLabel: 'field');

  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  void set(VoidCallback change) => setState(change);

  @override
  Widget build(BuildContext context) {
    final events = widget.events;
    return MaterialApp(
      home: AppSpotlight(
        target: 'target',
        card: active
            ? AppCoachCard(
                semanticsLabel: 'Guide',
                title: 'Title',
                message: 'Message',
                actions: [
                  FilledButton(
                    key: const ValueKey('card-next'),
                    autofocus: true,
                    onPressed: () => events.add('next'),
                    child: const Text('Next'),
                  ),
                ],
              )
            : null,
        onTargetUsed: () {
          events.add('used');
          setState(() => active = false);
        },
        onTargetLost: () {
          events.add('lost');
          setState(() => active = false);
        },
        onDismiss: () {
          events.add('dismiss');
          setState(() => active = false);
        },
        child: Scaffold(
          body: AppPageSwitch(
            index: hidden ? 1 : 0,
            children: [
              ListView(
                children: [
                  TextField(focusNode: field),
                  SizedBox(height: offset),
                  if (showTarget)
                    AppSpotlightTarget(
                      id: 'target',
                      child: FilledButton(
                        key: const ValueKey('target'),
                        onPressed: () => events.add('target pressed'),
                        child: const Text('Target'),
                      ),
                    ),
                  TextButton(
                    key: const ValueKey('behind'),
                    onPressed: () => events.add('behind pressed'),
                    child: const Text('Behind'),
                  ),
                ],
              ),
              const SizedBox(),
            ],
          ),
        ),
      ),
    );
  }
}

Future<_HarnessState> _pump(WidgetTester tester, List<String> events) async {
  tester.view
    ..physicalSize = const Size(390, 844)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_Harness(events: events));
  return tester.state<_HarnessState>(find.byType(_Harness));
}

void main() {
  testWidgets('the target takes the press, everything else is veiled', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('behind')).hitTestable(), findsNothing);
    await tester.tap(find.byKey(const ValueKey('behind')), warnIfMissed: false);
    expect(events, isEmpty);
    await tester.tap(find.byKey(const ValueKey('target')));
    await tester.pumpAndSettle();
    expect(events, ['used', 'target pressed']);
    expect(find.byKey(const ValueKey('app-coach-card')), findsNothing);
  });

  testWidgets('a moved target is followed and the card avoids it', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    for (final offset in [400.0, 20.0, 600.0]) {
      harness.set(() => harness.offset = offset);
      await tester.pumpAndSettle();
      final target = tester.getRect(find.byKey(const ValueKey('target')));
      final card = tester.getRect(find.byKey(const ValueKey('app-coach-card')));
      expect(
        find.byKey(const ValueKey('target')).hitTestable(),
        findsOneWidget,
      );
      expect(card.overlaps(target), isFalse, reason: 'offset $offset');
    }
    expect(events, isEmpty);
  });

  testWidgets('a removed or hidden target ends the spotlight once', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    harness.set(() => harness.showTarget = false);
    await tester.pumpAndSettle();
    expect(events, ['lost']);
    expect(find.byKey(const ValueKey('app-coach-card')), findsNothing);

    harness.set(() {
      harness.showTarget = true;
      harness.active = true;
    });
    await tester.pumpAndSettle();
    // Still built, but on a page the page switch hides.
    harness.set(() => harness.hidden = true);
    await tester.pumpAndSettle();
    expect(events, ['lost', 'lost']);
  });

  testWidgets('focus moves into the card and returns after Escape', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.field.requestFocus();
    await tester.pump();
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    expect(harness.field.hasFocus, isFalse);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('card-next')),
        matching: find.byWidget(
          FocusManager.instance.primaryFocus!.context!.widget,
        ),
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(events, ['dismiss']);
    expect(harness.field.hasFocus, isTrue);
  });

  testWidgets('system Back dismisses instead of leaving the route', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(events, ['dismiss']);
    expect(find.byKey(const ValueKey('target')), findsOneWidget);
  });

  testWidgets('screen readers get the card, not the veiled page', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    List<String> labels() {
      final found = <String>[];
      bool visit(SemanticsNode node) {
        if (node.label.isNotEmpty) found.add(node.label);
        node.visitChildren(visit);
        return true;
      }

      visit(
        tester
            .renderObject(find.byType(MaterialApp))
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!,
      );
      return found;
    }

    final events = <String>[];
    final harness = await _pump(tester, events);
    expect(labels(), contains('Behind'));
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    expect(labels(), isNot(contains('Behind')));
    expect(labels(), containsAll(['Guide', 'Title', 'Message', 'Next']));
    semantics.dispose();
  });
}
