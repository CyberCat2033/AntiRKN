import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A page with a target button, a plain button and two fields; the
/// spotlight above the navigator shows what [request] returns.
class _Harness extends StatefulWidget {
  const _Harness({required this.events});
  final List<String> events;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final spotlight = AppSpotlightController();
  final field = FocusNode(debugLabel: 'field');
  bool active = false, showTarget = true, hidden = false, veil = true;
  Object target = 'target';
  AppSpotlightFocus focus = AppSpotlightFocus.card;
  Set<Object> reachable = const {};
  double offset = 40, top = 0;
  bool above = false;

  @override
  void initState() {
    super.initState();
    spotlight.source = (context) => !active
        ? null
        : AppSpotlightRequest(
            target: target,
            veil: veil,
            focus: focus,
            reachable: reachable,
            above: above,
            card: AppCoachCard(
              semanticsLabel: 'Guide',
              title: 'Title',
              message: 'Message',
              actions: [
                FilledButton(
                  key: const ValueKey('card-next'),
                  autofocus: focus == AppSpotlightFocus.card,
                  onPressed: () => widget.events.add('next'),
                  child: const Text('Next'),
                ),
              ],
            ),
            onTargetUsed: () {
              widget.events.add('used');
              set(() => active = false);
            },
            onTargetLost: () {
              widget.events.add('lost');
              set(() => active = false);
            },
            onDismiss: () {
              widget.events.add('dismiss');
              set(() => active = false);
            },
          );
  }

  @override
  void dispose() {
    field.dispose();
    spotlight.dispose();
    super.dispose();
  }

  void set(VoidCallback change) {
    setState(change);
    spotlight.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final events = widget.events;
    return MaterialApp(
      builder: (context, child) =>
          AppSpotlight(controller: spotlight, child: child!),
      home: Scaffold(
        body: AppPageSwitch(
          index: hidden ? 1 : 0,
          children: [
            ListView(
              children: [
                SizedBox(height: top),
                AppSpotlightTarget(
                  id: 'field',
                  child: TextField(
                    key: const ValueKey('field'),
                    focusNode: field,
                  ),
                ),
                const AppSpotlightTarget(
                  id: 'second',
                  child: TextField(key: ValueKey('second')),
                ),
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
                Builder(
                  builder: (context) => TextButton(
                    key: const ValueKey('behind'),
                    onPressed: () {
                      events.add('behind pressed');
                      showDialog<void>(
                        context: context,
                        builder: (_) => AlertDialog(
                          content: AppSpotlightTarget(
                            id: 'dialog',
                            child: TextButton(
                              key: const ValueKey('dialog-button'),
                              onPressed: () => events.add('dialog pressed'),
                              child: const Text('In dialog'),
                            ),
                          ),
                        ),
                      );
                    },
                    child: const Text('Behind'),
                  ),
                ),
              ],
            ),
            const SizedBox(),
          ],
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

const _card = ValueKey('app-coach-card');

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
    expect(find.byKey(_card), findsNothing);
  });

  testWidgets('a target inside a dialog is highlighted above it', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    await tester.tap(find.byKey(const ValueKey('behind')));
    await tester.pumpAndSettle();
    harness.set(() {
      harness.target = 'dialog';
      harness.active = true;
    });
    await tester.pumpAndSettle();
    expect(harness.spotlight.shows('dialog'), isTrue);
    // The page under the dialog is not a target while the dialog is up.
    expect(harness.spotlight.shows('target'), isFalse);
    final card = tester.getRect(find.byKey(_card));
    final target = tester.getRect(find.byKey(const ValueKey('dialog-button')));
    expect(card.overlaps(target), isFalse);
    await tester.tap(find.byKey(const ValueKey('dialog-button')));
    await tester.pumpAndSettle();
    expect(events, ['behind pressed', 'used', 'dialog pressed']);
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
      final card = tester.getRect(find.byKey(_card));
      expect(
        find.byKey(const ValueKey('target')).hitTestable(),
        findsOneWidget,
      );
      expect(card.overlaps(target), isFalse, reason: 'offset $offset');
    }
    expect(events, isEmpty);
  });

  testWidgets('a removed or hidden target is reported once', (tester) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    harness.set(() => harness.showTarget = false);
    await tester.pumpAndSettle();
    expect(events, ['lost']);
    expect(find.byKey(_card), findsNothing);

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

  testWidgets('a field step focuses the field and keeps the form reachable', (
    tester,
  ) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() {
      harness.target = 'field';
      harness.focus = AppSpotlightFocus.target;
      harness.reachable = {'field', 'second'};
      harness.above = true;
      harness.top = 400;
      harness.active = true;
    });
    await tester.pumpAndSettle();
    // Above the field: the next field below stays free.
    expect(
      tester.getRect(find.byKey(_card)).bottom,
      lessThanOrEqualTo(
        tester.getRect(find.byKey(const ValueKey('field'))).top,
      ),
    );
    expect(harness.field.hasFocus, isTrue);
    expect(harness.spotlight.focusedTarget, 'field');
    await tester.enterText(find.byKey(const ValueKey('field')), 'typed');
    expect(find.text('typed'), findsOneWidget);
    // The other field takes a tap; the plain button does not.
    expect(find.byKey(const ValueKey('second')).hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('behind')).hitTestable(), findsNothing);
    await tester.tap(find.byKey(const ValueKey('second')));
    await tester.pump();
    expect(harness.spotlight.focusedTarget, 'second');
    expect(harness.spotlight.focusTarget('field'), isTrue);
    await tester.pump();
    expect(harness.spotlight.focusedTarget, 'field');
  });

  testWidgets('a docked note leaves the whole app usable', (tester) async {
    final events = <String>[];
    final harness = await _pump(tester, events);
    harness.set(() {
      harness.veil = false;
      harness.focus = AppSpotlightFocus.keep;
      harness.active = true;
    });
    await tester.pumpAndSettle();
    expect(find.byKey(_card), findsOneWidget);
    expect(find.byKey(const ValueKey('behind')).hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('target')).hitTestable(), findsOneWidget);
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

  testWidgets('screen readers get the card with its heading', (tester) async {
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
    harness.set(() => harness.active = true);
    await tester.pumpAndSettle();
    expect(labels(), containsAll(['Guide', 'Title', 'Message', 'Next']));
    semantics.dispose();
  });

  testWidgets('the pieces of one rail destination are highlighted together', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1000, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final spotlight = AppSpotlightController();
    addTearDown(spotlight.dispose);
    final selected = <int>[];
    spotlight.source = (_) => const AppSpotlightRequest(
      target: 'section-1',
      focus: AppSpotlightFocus.target,
      card: AppCoachCard(
        semanticsLabel: 'Guide',
        title: 'Open Clients',
        message: 'Message',
        actions: [],
      ),
    );
    Widget part(int i, Widget child) =>
        AppSpotlightTarget(id: 'section-$i', part: true, child: child);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            AppSpotlight(controller: spotlight, child: child!),
        home: Scaffold(
          body: Row(
            children: [
              NavigationRail(
                selectedIndex: 0,
                labelType: NavigationRailLabelType.all,
                onDestinationSelected: selected.add,
                destinations: [
                  for (var i = 0; i < 3; i++)
                    NavigationRailDestination(
                      icon: part(i, Icon(Icons.circle, key: ValueKey('i$i'))),
                      label: part(i, Text('Section $i')),
                    ),
                ],
              ),
              const Expanded(child: SizedBox()),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('i1')).hitTestable(), findsOneWidget);
    expect(find.text('Section 1').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('i0')).hitTestable(), findsNothing);
    expect(find.text('Section 2').hitTestable(), findsNothing);
    final card = tester.getRect(find.byKey(_card));
    final hole = tester
        .getRect(find.byKey(const ValueKey('i1')))
        .expandToInclude(tester.getRect(find.text('Section 1')));
    expect(card.overlaps(hole), isFalse);
    // The rounded opening leaves the label's square corners uncut.
    final label = tester.getRect(find.text('Section 1')).deflate(1);
    final text = tester.renderObject(find.text('Section 1'));
    for (final corner in [
      label.topLeft,
      label.topRight,
      label.bottomLeft,
      label.bottomRight,
    ]) {
      expect(
        tester.hitTestOnBinding(corner).path.any((e) => e.target == text),
        isTrue,
        reason: '$corner',
      );
    }
    // Focus is on the destination itself: the keyboard opens it.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, [1]);
    await tester.tap(find.text('Section 1'));
    expect(selected, [1, 1]);
  });

  testWidgets('a control the guide focused loses focus when the step ends', (
    tester,
  ) async {
    final spotlight = AppSpotlightController();
    addTearDown(spotlight.dispose);
    Object? target = 'button';
    spotlight.source = (_) => target == null
        ? null
        : AppSpotlightRequest(
            target: target,
            focus: AppSpotlightFocus.target,
            card: const AppCoachCard(
              title: 'Title',
              message: 'Message',
              actions: [],
            ),
          );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            AppSpotlight(controller: spotlight, child: child!),
        home: Scaffold(
          body: Column(
            children: [
              AppSpotlightTarget(
                id: 'button',
                child: OutlinedButton(
                  key: const ValueKey('button'),
                  onPressed: () {},
                  child: const Text('Button'),
                ),
              ),
              const AppSpotlightTarget(id: 'field', child: TextField()),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Whether keyboard focus is on [finder]'s widget or inside it.
    bool focused(Finder finder) {
      final focus = FocusManager.instance.primaryFocus?.context;
      final widget = tester.element(finder);
      if (focus == null) return false;
      var inside = focus == widget;
      focus.visitAncestorElements((element) {
        if (element == widget) inside = true;
        return !inside;
      });
      return inside;
    }

    final button = find.byKey(const ValueKey('button'));
    expect(focused(button), isTrue);
    // The guide closes: the button keeps no focus highlight.
    target = null;
    spotlight.refresh();
    await tester.pumpAndSettle();
    expect(focused(button), isFalse);
    // A text field the user may be typing in keeps its focus.
    target = 'field';
    spotlight.refresh();
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    expect(focused(field), isTrue);
    target = null;
    spotlight.refresh();
    await tester.pumpAndSettle();
    expect(focused(field), isTrue);
  });
}
