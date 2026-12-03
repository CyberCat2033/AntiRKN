import 'package:flutter_test/flutter_test.dart';
import 'package:tunhub/vpn/server_check_log.dart';
import 'package:tunhub_domain/tunhub_domain.dart';

class _Settings implements SettingsStore {
  final values = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => values[key];
  @override
  Future<void> writeSetting(String key, String value) async =>
      values[key] = value;
}

void main() {
  var now = DateTime.utc(2026, 12, 3, 12);
  setUp(() => now = DateTime.utc(2026, 12, 3, 12));
  ServerCheckLog log([SettingsStore? store]) =>
      ServerCheckLog(store, clock: () => now);

  test('a check that worked opens no window, a series does', () {
    final checks = log();
    checks.note('one', 'wifi');
    expect(checks.windowUntil('one', 'wifi'), isNull);
    now = now.add(const Duration(minutes: 1));
    checks.note('one', 'wifi');
    expect(checks.windowUntil('one', 'wifi'), isNull);
    now = now.add(const Duration(seconds: 90));
    checks.note('one', 'wifi');
    expect(
      checks.windowUntil('one', 'wifi'),
      now.add(ServerCheckLog.limitWindow),
    );
    // Another server and another network have windows of their own.
    expect(checks.windowUntil('two', 'wifi'), isNull);
    expect(checks.windowUntil('one', 'lte'), isNull);
    now = now.add(ServerCheckLog.limitWindow);
    expect(checks.windowUntil('one', 'wifi'), isNull);
  });

  test('checks spread over more than the series window are no series', () {
    final checks = log();
    for (var i = 0; i < 4; i++) {
      checks.note('one', 'wifi');
      now = now.add(const Duration(seconds: 91));
    }
    expect(checks.windowUntil('one', 'wifi'), isNull);
  });

  test('a failure like a limit opens the window by itself', () {
    final checks = log()..note('one', 'wifi', limited: true);
    expect(
      checks.windowUntil('one', 'wifi'),
      now.add(ServerCheckLog.limitWindow),
    );
    expect(checks.nextWindowEnd(), now.add(ServerCheckLog.limitWindow));
  });

  test('the last check of a server counts from any network', () {
    final checks = log();
    expect(checks.lastCheck('one'), isNull);
    checks.note('one', 'wifi');
    now = now.add(const Duration(seconds: 10));
    checks.note('one', 'lte');
    expect(checks.lastCheck('one'), now);
    expect(checks.lastCheck('two'), isNull);
    checks.forget({'one'});
    expect(checks.lastCheck('one'), isNull);
  });

  test('the log outlives a restart; a damaged entry is ignored', () async {
    final settings = _Settings();
    final checks = log(settings);
    await checks.ready;
    for (var i = 0; i < 2; i++) {
      checks.note('one', 'wifi');
      now = now.add(const Duration(seconds: 30));
    }
    await checks.written;
    final again = log(settings);
    await again.ready;
    expect(again.lastCheck('one'), now.subtract(const Duration(seconds: 30)));
    // The third check of the series is counted with the saved two.
    again.note('one', 'wifi');
    expect(again.windowUntil('one', 'wifi'), isNotNull);
    await again.written;
    final third = log(settings);
    await third.ready;
    expect(third.windowUntil('one', 'wifi'), isNotNull);
    settings.values.updateAll((_, _) => '{"rows": 7}');
    final damaged = log(settings);
    await damaged.ready;
    expect(damaged.lastCheck('one'), isNull);
  });

  test('old rows are not kept', () async {
    final settings = _Settings();
    final checks = log(settings)..note('one', 'wifi');
    now = now.add(ServerCheckLog.burstWindow);
    checks.note('two', 'wifi');
    expect(checks.lastCheck('one'), isNull);
    await checks.written;
    expect(settings.values.values.single, isNot(contains('"one"')));
  });
}
