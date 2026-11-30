import 'package:antirkn_manager/app_strings.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('en');
    await initializeDateFormatting('ru');
  });

  test('one UTC instant is shown as local date and minutes, RU and EN', () {
    final at = DateTime.utc(2026, 12, 31, 22, 5);
    final local = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final time = '${two(local.hour)}:${two(local.minute)}';
    final en = lookupAppLocalizations(const Locale('en')).formatDateTime(at);
    final ru = lookupAppLocalizations(const Locale('ru')).formatDateTime(at);
    expect(en, '${local.month}/${local.day}/${local.year} $time');
    expect(ru, '${two(local.day)}.${two(local.month)}.${local.year} $time');
  });

  test('a moment of today is "Today, HH:mm", other days keep the date', () {
    final now = DateTime(2026, 11, 30, 23, 59);
    final en = lookupAppLocalizations(const Locale('en'));
    final ru = lookupAppLocalizations(const Locale('ru'));
    final morning = DateTime(2026, 11, 30, 0, 5);
    expect(en.formatRecentDateTime(morning, now: now), 'Today, 00:05');
    expect(ru.formatRecentDateTime(morning, now: now), 'Сегодня, 00:05');
    final yesterday = DateTime(2026, 11, 29, 23, 59);
    expect(
      en.formatRecentDateTime(yesterday, now: now),
      en.formatDateTime(yesterday),
    );
    final lastYear = DateTime(2025, 11, 30, 12);
    expect(
      ru.formatRecentDateTime(lastYear, now: now),
      ru.formatDateTime(lastYear),
    );
  });
}
