import 'dart:io';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the app knows every failure kind the core worker reports', () {
    final source = File(
      '../../native/mihomo/probe/probe.go',
    ).readAsStringSync();
    final body = source.substring(
      source.indexOf('func failureCode('),
      source.indexOf('\n}\n', source.indexOf('func failureCode(')),
    );
    final kinds = {
      for (final m in RegExp(r'return "([a-z_]+)"').allMatches(body))
        m.group(1)!,
      // Set by Execute itself, outside failureCode.
      for (final m in RegExp(
        r'result\.Failure = "([a-z_]+)"',
      ).allMatches(source))
        m.group(1)!,
    };
    expect(kinds, isNotEmpty);
    expect(coreFailureKinds, kinds);
  });

  test('the Android bridge passes every field the app reads', () {
    // Android dropped `endpoint`: a blocked server address never showed.
    final runtime = File('lib/antirkn_mihomo_runtime.dart').readAsStringSync();
    final read = {
      for (final m in RegExp(r"result\['([a-zA-Z]+)'\]").allMatches(runtime))
        m.group(1)!,
    };
    final bridge = File(
      '../../apps/manager/android/app/src/main/kotlin/org/antirkn/'
      'antirkn_manager/MihomoValidationBridge.kt',
    ).readAsStringSync();
    final passed = {
      for (final m in RegExp(r'"([a-zA-Z]+)"').allMatches(bridge)) m.group(1)!,
    };
    expect(read, isNotEmpty);
    expect(read.difference(passed), isEmpty);
  });
}
