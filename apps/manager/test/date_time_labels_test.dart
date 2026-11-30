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
}
