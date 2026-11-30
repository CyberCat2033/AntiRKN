import 'package:antirkn_manager/sync/sync_diag.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('desktop writes sync_diag only with ANTIRKN_DIAG=1, Android always', () {
    expect(syncDiagEnabledFor(android: false, environment: {}), isFalse);
    expect(
      syncDiagEnabledFor(android: false, environment: {'ANTIRKN_DIAG': '0'}),
      isFalse,
    );
    expect(
      syncDiagEnabledFor(android: false, environment: {'ANTIRKN_DIAG': '1'}),
      isTrue,
    );
    expect(syncDiagEnabledFor(android: true, environment: {}), isTrue);
  });

  test('a disabled sync_diag prints nothing; an enabled one dedupes', () {
    final printed = <String?>[];
    final previous = debugPrint;
    final enabled = syncDiagEnabled;
    debugPrint = (message, {wrapWidth}) => printed.add(message);
    addTearDown(() {
      debugPrint = previous;
      syncDiagEnabled = enabled;
    });

    syncDiagEnabled = false;
    syncDiag('off');
    expect(printed, isEmpty);

    syncDiagEnabled = true;
    syncDiag('on');
    syncDiag('on');
    expect(printed, ['sync_diag on']);
  });
}
