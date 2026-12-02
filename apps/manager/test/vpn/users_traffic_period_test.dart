import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/vpn/client_traffic_view.dart';
import 'package:antirkn_manager/vpn/users_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../client_traffic_test.dart' as traffic;
import '../vpn_controller_test.dart' as fixtures;

class _Export implements ProfileExporter {
  @override
  Future<bool> save(String name, String source) async => true;
}

void main() {
  // The label, the sort and the rows share one UTC period, whatever the
  // device zone says: 2026-12-31 22:00 UTC is already January in Moscow.
  Future<void> check(
    WidgetTester tester, {
    required String locale,
    required DateTime now,
    required String label,
    required int gibThisMonth,
  }) async {
    final c = fixtures.controller(fixtures.MemoryVpn(), {});
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      await c.load();
      await c.saveUser(
        VpnUser(id: traffic.alice, login: 'alice', name: 'Alice'),
      );
    });
    final t = traffic.controller();
    addTearDown(t.dispose);
    await tester.runAsync(t.load);
    final answer = traffic.runnerAnswer();
    final resources = answer['resources'] as List;
    final users = resources.first['users'] as List;
    users[0] = traffic.user(traffic.alice, 0, 0, {
      '2026-12': [3 * traffic.gib, 0],
      '2027-01': [7 * traffic.gib, 0],
    });
    // The fixture's other resources count in the real current month; keep
    // them out, or the test breaks when the real clock reaches these months.
    resources.removeRange(1, resources.length);
    t.readings = {'s1': ServerTrafficReading.fromRunner(answer)};
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.create(Brightness.light),
        home: Scaffold(
          body: UsersPage(
            controller: c,
            traffic: t,
            clock: () => now,
            serverName: (s) => s,
            exporter: _Export(),
            motion: MotionPreference.off,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(label), findsOneWidget);
    final usage = tester.widget<TrafficUsageText>(
      find.byType(TrafficUsageText),
    );
    expect(usage.usage.down, gibThisMonth * traffic.gib);
  }

  testWidgets('before UTC midnight of the year change, EN', (tester) async {
    await check(
      tester,
      locale: 'en',
      now: DateTime.utc(2026, 12, 31, 22),
      label: 'Traffic for December',
      gibThisMonth: 3,
    );
  });

  testWidgets('before UTC midnight of the year change, RU', (tester) async {
    await check(
      tester,
      locale: 'ru',
      now: DateTime.utc(2026, 12, 31, 22),
      label: 'Трафик за декабрь',
      gibThisMonth: 3,
    );
  });

  testWidgets('after UTC midnight of the year change, EN', (tester) async {
    await check(
      tester,
      locale: 'en',
      now: DateTime.utc(2027, 1, 1, 0, 30),
      label: 'Traffic for January',
      gibThisMonth: 7,
    );
  });

  testWidgets('after UTC midnight of the year change, RU', (tester) async {
    await check(
      tester,
      locale: 'ru',
      now: DateTime.utc(2027, 1, 1, 0, 30),
      label: 'Трафик за январь',
      gibThisMonth: 7,
    );
  });
}
