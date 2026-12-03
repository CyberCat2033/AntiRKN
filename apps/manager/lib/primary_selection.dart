import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The Linux PRIMARY selection, which Flutter's GTK embedder lacks: text
/// selected in a field or in selectable text becomes the selection other apps
/// paste with the middle mouse button, and a middle click on a text field
/// pastes theirs at the click point. Ctrl+C/V (CLIPBOARD) is not touched.
///
/// Obscured fields never publish their text, as in GTK. Elsewhere — other
/// platforms, or [enabled] false — the widget only returns [child].
class PrimarySelection extends StatefulWidget {
  const PrimarySelection({
    required this.child,
    this.enabled,
    this.channel = defaultChannel,
    super.key,
  });

  static const defaultChannel = MethodChannel('org.tunhub/primary_selection');

  final Widget child;

  /// Defaults to running on Linux.
  final bool? enabled;
  final MethodChannel channel;

  /// Offers [text] (a selection made outside text fields, such as in a
  /// [SelectionArea]) as the PRIMARY selection; empty or null is ignored.
  static void offer(BuildContext context, String? text) =>
      context.findAncestorStateOfType<_PrimarySelectionState>()?._publish(text);

  @override
  State<PrimarySelection> createState() => _PrimarySelectionState();
}

class _PrimarySelectionState extends State<PrimarySelection> {
  EditableTextState? _field;
  TextEditingController? _controller;
  String? _published;

  bool get _enabled =>
      widget.enabled ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusChanged);
    _focusChanged();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    _controller?.removeListener(_selectionChanged);
    super.dispose();
  }

  /// Follows the focused text field: its selection is the one to publish.
  void _focusChanged() {
    final field = _enabled
        ? FocusManager.instance.primaryFocus?.context
              ?.findAncestorStateOfType<EditableTextState>()
        : null;
    final controller = field?.widget.controller;
    if (identical(controller, _controller)) {
      _field = field;
      return;
    }
    _controller?.removeListener(_selectionChanged);
    _field = field;
    _published = null;
    _controller = controller?..addListener(_selectionChanged);
    _selectionChanged();
  }

  void _selectionChanged() {
    final field = _field, controller = _controller;
    if (field == null || controller == null || !field.mounted) return;
    if (field.widget.obscureText) return;
    final selection = controller.selection;
    if (!selection.isValid || selection.isCollapsed) {
      // Selecting the same text again publishes it again: another app may
      // have taken the selection meanwhile.
      _published = null;
      return;
    }
    if (selection.end > controller.text.length) return;
    _publish(selection.textInside(controller.text));
  }

  void _publish(String? text) {
    if (!_enabled || text == null || text.isEmpty || text == _published) {
      return;
    }
    _published = text;
    unawaited(_call<void>('setText', text));
  }

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    try {
      return await widget.channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  void _pointerDown(PointerDownEvent event) {
    if (!_enabled ||
        event.kind != PointerDeviceKind.mouse ||
        event.buttons != kMiddleMouseButton) {
      return;
    }
    final result = HitTestResult();
    RendererBinding.instance.hitTestInView(
      result,
      event.position,
      event.viewId,
    );
    RenderEditable? target;
    for (final entry in result.path) {
      if (entry.target case final RenderEditable editable) {
        target = editable;
        break;
      }
    }
    if (target == null) return;
    final field = _fieldOf(target);
    if (field == null || field.widget.readOnly) return;
    final at = target.getPositionForPoint(event.position).offset;
    unawaited(_paste(field, at));
  }

  /// The field that owns [editable], searched below this widget; dialogs and
  /// sheets live in the navigator, so they are below it too.
  EditableTextState? _fieldOf(RenderEditable editable) {
    Element? owner;
    void visit(Element element) {
      if (owner != null) return;
      if (element is RenderObjectElement &&
          identical(element.renderObject, editable)) {
        owner = element;
        return;
      }
      element.visitChildElements(visit);
    }

    (context as Element).visitChildElements(visit);
    return owner?.findAncestorStateOfType<EditableTextState>();
  }

  Future<void> _paste(EditableTextState field, int at) async {
    final text = await _call<String>('getText');
    if (text == null || text.isEmpty || !field.mounted) return;
    if (field.widget.readOnly) return;
    field.widget.focusNode.requestFocus();
    final value = field.textEditingValue;
    final offset = at.clamp(0, value.text.length);
    field.userUpdateTextEditingValue(
      value.copyWith(
        text: value.text.replaceRange(offset, offset, text),
        selection: TextSelection.collapsed(offset: offset + text.length),
        composing: TextRange.empty,
      ),
      SelectionChangedCause.tap,
    );
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _pointerDown,
    child: widget.child,
  );
}
