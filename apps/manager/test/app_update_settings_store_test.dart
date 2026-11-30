import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/update/app_update_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';

final class _MemorySettings implements SettingsStore {
  _MemorySettings([Map<String, String> initial = const {}])
    : values = Map.of(initial);

  final Map<String, String> values;
  final reads = <String>[];
  final writes = <String>[];
  String? interruptedWrite;

  @override
  Future<String?> readSetting(String key) async {
    reads.add(key);
    return values[key];
  }

  @override
  Future<void> writeSetting(String key, String value) async {
    writes.add(key);
    if (key == interruptedWrite) throw StateError('interrupted write');
    values[key] = value;
  }
}

void main() {
  const legacyAutomatic = 'componentUpdatesAutomatic';
  const legacySuggestions = 'componentUpdatesSuggestions';
  const automaticKey = 'appUpdatesAutomatic';
  const suggestionsKey = 'appUpdatesSuggestions';
  const skippedKey = 'appUpdatesSkipped';
  const recordKey = 'appUpdateState';

  test('migrates both legacy switches and reads the skipped version', () async {
    final settings = _MemorySettings({
      legacyAutomatic: 'false',
      legacySuggestions: 'false',
      skippedKey: '1.3.0',
    });

    final preferences = await AppUpdateSettingsStore(
      settings,
    ).readPreferences();

    expect(preferences.automatic, isFalse);
    expect(preferences.suggestions, isFalse);
    expect(preferences.skippedVersion, '1.3.0');
    expect(preferences.storageFailed, isFalse);
    expect(settings.values, {
      legacyAutomatic: 'false',
      legacySuggestions: 'false',
      automaticKey: 'false',
      suggestionsKey: 'false',
      skippedKey: '1.3.0',
    });
  });

  test('saved switches are read without revisiting legacy keys', () async {
    final settings = _MemorySettings({
      legacyAutomatic: 'false',
      legacySuggestions: 'true',
    });
    final first = await AppUpdateSettingsStore(settings).readPreferences();
    settings.values[legacyAutomatic] = 'true';
    settings.values[legacySuggestions] = 'false';
    settings.reads.clear();
    settings.writes.clear();

    final second = await AppUpdateSettingsStore(settings).readPreferences();

    expect(second, first);
    expect(settings.reads, [automaticKey, suggestionsKey, skippedKey]);
    expect(settings.writes, isEmpty);
  });

  test('interrupted migration retries only the missing switch', () async {
    final settings = _MemorySettings({
      legacyAutomatic: 'false',
      legacySuggestions: 'false',
      skippedKey: '1.3.0',
    })..interruptedWrite = suggestionsKey;

    final partial = await AppUpdateSettingsStore(settings).readPreferences();

    expect(partial.automatic, isFalse);
    expect(partial.suggestions, isNull);
    expect(partial.storageFailed, isTrue);
    expect(settings.values[automaticKey], 'false');
    expect(settings.values, isNot(contains(suggestionsKey)));

    settings.interruptedWrite = null;
    settings.values[legacyAutomatic] = 'true';
    settings.reads.clear();
    settings.writes.clear();
    final recovered = await AppUpdateSettingsStore(settings).readPreferences();

    expect(recovered.automatic, isFalse);
    expect(recovered.suggestions, isFalse);
    expect(recovered.skippedVersion, '1.3.0');
    expect(recovered.storageFailed, isFalse);
    expect(settings.reads, isNot(contains(legacyAutomatic)));
    expect(settings.writes, [suggestionsKey]);
  });

  test('corrupted record JSON reads as an empty record', () async {
    final settings = _MemorySettings({recordKey: '{"version":1,'});
    final store = AppUpdateSettingsStore(settings);

    expect((await store.read()).toJson(), const AppUpdateRecord().toJson());
    expect(settings.writes, isEmpty);
  });

  test('an interrupted record write leaves the last saved record', () async {
    final settings = _MemorySettings();
    final store = AppUpdateSettingsStore(settings);
    const saved = AppUpdateRecord(
      maxSeenBuild: 104,
      confirmedBuild: 102,
      pendingBuild: 104,
      failedBuild: 103,
    );
    await store.write(saved);
    settings.interruptedWrite = recordKey;

    await expectLater(
      store.write(const AppUpdateRecord(maxSeenBuild: 105)),
      throwsA(
        isA<AppUpdateFailure>().having(
          (error) => error.code,
          'code',
          AppUpdateCode.storage,
        ),
      ),
    );

    expect((await store.read()).toJson(), saved.toJson());
  });
}
