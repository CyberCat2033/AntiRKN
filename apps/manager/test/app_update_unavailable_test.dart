import 'package:antirkn_manager/update/app_update_platform.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the reason updates are unavailable is a code, never a message', () {
    expect(
      appUpdateUnavailableCode(const AppUpdateUnavailable('windows_version')),
      'windows_version',
    );
    // An unexpected failure is named by its type; its text may quote paths.
    final code = appUpdateUnavailableCode(
      const FormatException('C:\\Users\\private\\antirkn_manager.exe'),
    );
    expect(code, 'FormatException');
    expect(code, isNot(contains('private')));
  });
}
