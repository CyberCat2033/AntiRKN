import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunhub/primary_selection.dart';

const _channel = PrimarySelection.defaultChannel;

void main() {
  late List<String> published;
  String? primary;

  setUp(() {
    published = [];
    primary = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          switch (call.method) {
            case 'setText':
              published.add(call.arguments as String);
              primary = call.arguments as String;
              return null;
            case 'getText':
              return primary;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  Widget app(Widget child, {bool enabled = true}) => MaterialApp(
    builder: (context, page) =>
        PrimarySelection(enabled: enabled, child: page!),
    home: Scaffold(body: Center(child: child)),
  );

  Future<void> middleClick(WidgetTester tester, Offset at) async {
    final gesture = await tester.startGesture(
      at,
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('a selection in a focused field is published', (tester) async {
    final controller = TextEditingController(text: 'alpha beta gamma');
    addTearDown(controller.dispose);
    await tester.pumpWidget(app(TextField(controller: controller)));
    await tester.tap(find.byType(TextField));
    await tester.pump();

    controller.selection = const TextSelection(baseOffset: 6, extentOffset: 10);
    await tester.pump();
    controller.selection = const TextSelection.collapsed(offset: 3);
    controller.selection = const TextSelection(baseOffset: 6, extentOffset: 10);
    await tester.pump();

    expect(published, ['beta', 'beta']);
  });

  testWidgets('an obscured field never publishes', (tester) async {
    final controller = TextEditingController(text: 'secret');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      app(TextField(controller: controller, obscureText: true)),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 6);
    await tester.pump();

    expect(published, isEmpty);
  });

  testWidgets('dragging over selectable text publishes', (tester) async {
    await tester.pumpWidget(app(const SelectableText('fingerprint value')));
    final text = find.byType(SelectableText);
    final gesture = await tester.startGesture(
      tester.getTopLeft(text) + const Offset(1, 5),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(tester.getTopRight(text) + const Offset(-1, 5));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(published, isNotEmpty);
    expect(published.last, 'fingerprint value');
  });

  testWidgets('a middle click pastes at the click point and focuses', (
    tester,
  ) async {
    primary = 'X';
    final controller = TextEditingController(text: 'abcd');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      app(SizedBox(width: 300, child: TextField(controller: controller))),
    );
    final editable = tester.allRenderObjects.whereType<RenderEditable>().single;
    final caret = editable.localToGlobal(
      editable.getLocalRectForCaret(const TextPosition(offset: 2)).center,
    );

    await middleClick(tester, caret);

    expect(controller.text, 'abXcd');
    expect(controller.selection, const TextSelection.collapsed(offset: 3));
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.focusNode.hasFocus, isTrue);
  });

  testWidgets('a pasted line break respects a single-line field', (
    tester,
  ) async {
    primary = 'one\ntwo';
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(app(TextField(controller: controller)));

    await middleClick(tester, tester.getCenter(find.byType(TextField)));

    expect(controller.text, isNot(contains('\n')));
    expect(controller.text, contains('one'));
  });

  testWidgets('read-only fields and other buttons are left alone', (
    tester,
  ) async {
    primary = 'X';
    final controller = TextEditingController(text: 'abcd');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      app(TextField(controller: controller, readOnly: true)),
    );
    await middleClick(tester, tester.getCenter(find.byType(TextField)));
    expect(controller.text, 'abcd');

    await tester.pumpWidget(app(TextField(controller: controller)));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(TextField)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.text, 'abcd');
  });

  testWidgets('off Linux nothing is published or pasted', (tester) async {
    primary = 'X';
    final controller = TextEditingController(text: 'abcd');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      app(TextField(controller: controller), enabled: false),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    await tester.pump();
    await middleClick(tester, tester.getCenter(find.byType(TextField)));

    expect(published, isEmpty);
    expect(controller.text, 'abcd');
  });

  testWidgets('a selection area offers its text', (tester) async {
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => SelectionArea(
            onSelectionChanged: (content) =>
                PrimarySelection.offer(context, content?.plainText),
            child: const Text('license text'),
          ),
        ),
      ),
    );
    final start = tester.getTopLeft(find.text('license text'));
    final gesture = await tester.startGesture(
      start + const Offset(1, 5),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(
      tester.getTopRight(find.text('license text')) + const Offset(-1, 5),
    );
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(published, isNotEmpty);
    expect(published.last, 'license text');
  });
}
