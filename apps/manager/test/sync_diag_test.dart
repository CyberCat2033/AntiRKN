import 'package:antirkn_manager/sync/sync_diag.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('desktop writes sync_diag only with ANTIRKN_DIAG=1, Android always', () {
    bool enabled({bool android = false, Map<String, String> env = const {}}) =>
        DiagnosticSink.enabledFor(android: android, environment: env);
    expect(enabled(), isFalse);
    expect(enabled(env: {'ANTIRKN_DIAG': '0'}), isFalse);
    expect(enabled(env: {'ANTIRKN_DIAG': '1'}), isTrue);
    expect(enabled(android: true), isTrue);
  });

  test('a disabled sink prints nothing', () {
    final printed = <String>[];
    DiagnosticSink(enabled: false, output: printed.add)('off');
    expect(printed, isEmpty);
  });

  test('only adjacent repeats are dropped: A/A once, A/B/A three times', () {
    final printed = <String>[];
    final sink = DiagnosticSink(enabled: true, output: printed.add);
    sink('a');
    sink('a');
    expect(printed, ['sync_diag a']);
    sink('b');
    sink('a');
    expect(printed, ['sync_diag a', 'sync_diag b', 'sync_diag a']);
  });

  test('sinks remember their last line independently', () {
    final one = <String>[], two = <String>[];
    final first = DiagnosticSink(enabled: true, output: one.add);
    final second = DiagnosticSink(enabled: true, output: two.add);
    first('a');
    second('a');
    second('a');
    first('a');
    expect(one, ['sync_diag a']);
    expect(two, ['sync_diag a']);
  });
}
