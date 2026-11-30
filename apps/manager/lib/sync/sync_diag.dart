import 'dart:io';

import 'package:flutter/foundation.dart';

String? _last;

/// Whether [syncDiag] writes. Android: always, to logcat, which only adb
/// reads. Linux and Windows: only when started with `ANTIRKN_DIAG=1`, so a
/// terminal that merely launched the app stays clean.
@visibleForTesting
bool syncDiagEnabled = syncDiagEnabledFor(
  android: Platform.isAndroid,
  environment: Platform.environment,
);

@visibleForTesting
bool syncDiagEnabledFor({
  required bool android,
  required Map<String, String> environment,
}) => android || environment['ANTIRKN_DIAG'] == '1';

/// Field diagnostics of sync and the server re-read after a cloud pull:
/// `adb logcat -s flutter` on Android, the terminal that started the app with
/// `ANTIRKN_DIAG=1` on Linux and Windows. Codes, flags and internal ids only:
/// never hosts, credentials, secrets or upstream text. The same line in a row
/// (each idle autosync exchange) is written once.
void syncDiag(String message) {
  if (!syncDiagEnabled || message == _last) return;
  _last = message;
  debugPrint('sync_diag $message');
}
