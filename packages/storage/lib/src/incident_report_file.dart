import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

Future<bool> saveRunnerIncidentReport(String report) async {
  const name = 'AntiRKN-runner-report.json';
  final bytes = Uint8List.fromList(utf8.encode(report));
  if (Platform.isAndroid) {
    return await const MethodChannel(
          'org.antirkn/template_picker',
        ).invokeMethod<bool>('saveIncidentReport', {
          'name': name,
          'bytes': bytes,
        }) ??
        false;
  }
  final destination = await getSaveLocation(
    suggestedName: name,
    acceptedTypeGroups: [
      const XTypeGroup(label: 'JSON', extensions: ['json']),
    ],
  );
  if (destination == null) return false;
  await XFile.fromData(
    bytes,
    mimeType: 'application/json',
    name: name,
  ).saveTo(destination.path);
  return true;
}
