import 'package:antirkn_app_update/antirkn_app_update.dart';
import 'package:test/test.dart';

void main() {
  test('FILEVERSION halves decode to build name and number', () {
    // Runner.rc: FILEVERSION 0,1,2,102 from --build-name 0.1.2 --build-number 102.
    expect(windowsFileVersion(0x00000001, 0x00020066), ('0.1.2', 102));
    expect(windowsFileVersion(0x000A0014, 0x001EFFFF), ('10.20.30', 65535));
  });
}
