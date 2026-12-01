import 'dart:io';

import 'package:flutter/foundation.dart';

/// Field diagnostics: `adb logcat -s flutter` on Android, the terminal that
/// started the app with `ANTIRKN_DIAG=1` on Linux and Windows. Codes, flags
/// and internal ids only: never hosts, credentials, secrets or upstream text.
/// The same line in a row (each idle autosync exchange) is written once.
final class DiagnosticSink {
  DiagnosticSink({required this.enabled, void Function(String line)? output})
    : _output = output ?? ((line) => debugPrint(line));

  /// Android: always, to logcat, which only adb reads. Linux and Windows:
  /// only with `ANTIRKN_DIAG=1`, so a terminal that merely launched the app
  /// stays clean.
  DiagnosticSink.platform()
    : this(
        enabled: enabledFor(
          android: Platform.isAndroid,
          environment: Platform.environment,
        ),
      );

  static bool enabledFor({
    required bool android,
    required Map<String, String> environment,
  }) => android || environment['ANTIRKN_DIAG'] == '1';

  final bool enabled;
  final void Function(String line) _output;
  String? _last;

  void call(String message) {
    if (!enabled || message == _last) return;
    _last = message;
    _output('sync_diag $message');
  }
}

/// The app's one sink: sync, SSH, VPN and update share it, so a repeat is
/// dropped only when no other line came in between.
var _app = DiagnosticSink.platform();

/// Tests read the lines through their own sink.
@visibleForTesting
void debugSetSyncDiagSink(DiagnosticSink sink) => _app = sink;

/// Writes [message] to the app's [DiagnosticSink].
void syncDiag(String message) => _app(message);
