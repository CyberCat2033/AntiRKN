import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/l10n/app_localizations.dart';
import 'package:antirkn_manager/publication/publication_controller.dart';
import 'package:antirkn_manager/publication/publication_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'publication_test.dart' as p;
import 'vpn_controller_test.dart' as f;

void main() {
  Future<(PublicationController, p.Repository)> setUp() async {
    final repo = p.Repository();
    final vpn = f.controller(f.MemoryVpn(), {});
    final c = PublicationController(
      repository: repo,
      account: p.Account()..publicationAuthorized = true,
      remote: p.Remote.new,
      vpn: vpn,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await vpn.load();
    await vpn.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
    return (c, repo);
  }

  test('a batch without publication settings reports it, not zero', () async {
    final (c, _) = await setUp();
    expect(c.notConfigured, isTrue);
    final result = await c.forcePublishAll();
    expect(result.skipped, PublicationSkip.notConfigured);
    expect(result.total, 0);
  });

  test('enabled settings are configured and not skipped as such', () async {
    final (c, repo) = await setUp();
    repo.docs['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      ).toJson(),
    );
    await c.reload();
    expect(c.notConfigured, isFalse);
    final result = await c.forcePublishAll();
    expect(result.skipped, isNot(PublicationSkip.notConfigured));
  });

  test('settings not read yet are not reported as missing', () {
    final vpn = f.controller(f.MemoryVpn(), {});
    final c = PublicationController(
      repository: p.Repository(),
      account: p.Account(),
      remote: p.Remote.new,
      vpn: vpn,
    );
    addTearDown(() async {
      await c.ready;
      c.dispose();
      vpn.dispose();
    });
    expect(c.notConfigured, isFalse);
  });

  testWidgets('the client card offers to set publication up', (tester) async {
    final (c, _) = await tester.runAsync(setUp) ?? (throw StateError('setUp'));
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: UserPublicationView(
            controller: c,
            userId: f.alice,
            onSetUp: () => opened++,
          ),
        ),
      ),
    );
    expect(
      find.text('Публикация на Диск не настроена: профили не выгружаются.'),
      findsOne,
    );
    await tester.tap(find.byKey(ValueKey('publication-set-up-${f.alice}')));
    expect(opened, 1);
  });
}
