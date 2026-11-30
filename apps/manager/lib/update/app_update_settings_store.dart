import 'dart:convert';

import 'package:antirkn_domain/antirkn_domain.dart';

/// A failed read can still return switches loaded before the failure.
typedef AppUpdatePreferences = ({
  bool? automatic,
  bool? suggestions,
  String? skippedVersion,
  bool storageFailed,
});

/// Persists the app updater's preferences and its update record.
final class AppUpdateSettingsStore implements AppUpdateStateStore {
  const AppUpdateSettingsStore(this._settings);

  final SettingsStore _settings;

  static const automaticKey = 'appUpdatesAutomatic';
  static const suggestionsKey = 'appUpdatesSuggestions';
  static const skippedKey = 'appUpdatesSkipped';
  static const recordKey = 'appUpdateState';

  Future<AppUpdatePreferences> readPreferences() async {
    bool? automatic, suggestions;
    String? skippedVersion;
    var storageFailed = false;
    try {
      automatic = await _readSwitch(automaticKey, 'componentUpdatesAutomatic');
      suggestions = await _readSwitch(
        suggestionsKey,
        'componentUpdatesSuggestions',
      );
      skippedVersion = await _settings.readSetting(skippedKey);
    } catch (_) {
      storageFailed = true;
    }
    return (
      automatic: automatic,
      suggestions: suggestions,
      skippedVersion: skippedVersion,
      storageFailed: storageFailed,
    );
  }

  /// Each saved key marks its own migration complete (UI-61).
  Future<bool> _readSwitch(String key, String legacyKey) async {
    var value = await _settings.readSetting(key);
    if (value == null) {
      value = await _settings.readSetting(legacyKey) == 'false'
          ? 'false'
          : 'true';
      await _settings.writeSetting(key, value);
    }
    return value != 'false';
  }

  Future<void> writePreferences({bool? automatic, bool? suggestions}) async {
    if (automatic != null) {
      await _settings.writeSetting(automaticKey, '$automatic');
    }
    if (suggestions != null) {
      await _settings.writeSetting(suggestionsKey, '$suggestions');
    }
  }

  Future<void> writeSkippedVersion(String version) =>
      _settings.writeSetting(skippedKey, version);

  @override
  Future<AppUpdateRecord> read() async {
    try {
      final value = await _settings.readSetting(recordKey);
      return value == null
          ? const AppUpdateRecord()
          : AppUpdateRecord.fromJson(jsonDecode(value));
    } catch (_) {
      return const AppUpdateRecord();
    }
  }

  @override
  Future<void> write(AppUpdateRecord record) async {
    try {
      await _settings.writeSetting(recordKey, jsonEncode(record.toJson()));
    } catch (_) {
      throw const AppUpdateFailure(AppUpdateCode.storage);
    }
  }
}
