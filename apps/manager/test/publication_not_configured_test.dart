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

  PublicationSettings settings({required bool enabled}) => PublicationSettings(
    accountKey: 'account',
    folderId: 'test-folder',
    folderName: 'Folder',
    access: PublicationAccess.link,
    enabled: enabled,
    folderReady: true,
  );

  test('enabled settings are configured and not skipped as such', () async {
    final (c, repo) = await setUp();
    repo.docs['settings'] = canonicalJson(settings(enabled: true).toJson());
    await c.reload();
    expect(c.notConfigured, isFalse);
    expect(c.disabled, isFalse);
    final result = await c.forcePublishAll();
    expect(result.skipped, isNull);
  });

  test('switched-off publication is reported and not switched on', () async {
    final (c, repo) = await setUp();
    repo.docs['settings'] = canonicalJson(settings(enabled: false).toJson());
    await c.reload();
    expect(c.notConfigured, isFalse);
    expect(c.disabled, isTrue);
    expect((await c.forcePublishAll()).skipped, PublicationSkip.disabled);
    expect(await c.setUpDefault(), isFalse);
    expect(c.settings?.enabled, isFalse);
  });

  test('the default setup creates the folder shared by link', () async {
    final (c, _) = await setUp();
    expect(await c.setUpDefault(), isTrue);
    expect(c.notConfigured, isFalse);
    expect(c.settings?.folderReady, isTrue);
    expect(c.settings?.enabled, isTrue);
    expect(c.settings?.folderName, 'AntiRKN profiles');
    expect(c.settings?.access, PublicationAccess.link);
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

  testWidgets('the client card sets publication up in place', (tester) async {
    final (c, _) = await tester.runAsync(setUp) ?? (throw StateError('setUp'));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: UserPublicationView(controller: c, userId: f.alice),
        ),
      ),
    );
    expect(
      find.text('Публикация на Диск не настроена: профили не выгружаются.'),
      findsOne,
    );
    await tester.tap(find.byKey(ValueKey('publication-set-up-${f.alice}')));
    await tester.runAsync(() async {
      for (var i = 0; i < 50 && c.settings?.enabled != true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    expect(c.settings?.enabled, isTrue);
    expect(
      find.byKey(ValueKey('publication-not-configured-${f.alice}')),
      findsNothing,
    );
    // The setup queued a publication of every client: stop it here.
    await tester.runAsync(c.suspend);
  });
}
