import 'package:flutter/foundation.dart';

String? _last;

/// Field diagnostics of sync and the server re-read after a cloud pull:
/// `adb logcat -s flutter` on Android, the terminal that started the app on
/// Linux and Windows. Codes, flags and internal ids only: never hosts,
/// credentials, secrets or upstream text. The same line in a row (each idle
/// autosync exchange) is written once.
void syncDiag(String message) {
  if (message == _last) return;
  _last = message;
  debugPrint('sync_diag $message');
}
