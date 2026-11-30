import 'dart:async';
import 'dart:io';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_storage/antirkn_storage.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'fixtures/journal_data.dart';
import 'fixtures/server_session.dart';

class _Files implements VaultFileStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> replace(String? expected, String encoded) async {
    if (expected != value) throw const VaultFailure(VaultIssue.busy);
    value = encoded;
  }
}

class _Keys implements VaultKeyStore {
  final data = <String, String>{};
  Future<void> Function()? beforeRead;

  @override
  Future<String?> read(String id) async {
    await beforeRead?.call();
    return data[id];
  }

  @override
  Future<void> write(String id, String value) async {
    data[id] = value;
  }

  @override
  Future<void> delete(String id) async {
    data.remove(id);
  }
}

SshProfile profile(String host, {String name = '', String? jump}) => SshProfile(
  host: host,
  port: 22,
  username: 'private-login-fixture',
  name: name,
  jumpServerId: jump,
  authMethod: SshAuthMethod.password,
  hostKey: TrustedHostKey('ssh-ed25519', 'SHA256:$host'),
  secrets: const {
    ServerSecret.sshPassword: 'private-password-fixture',
    ServerSecret.privateKey: 'private-key-fixture',
    ServerSecret.keyPassphrase: 'private-passphrase-fixture',
    ServerSecret.sudoPassword: 'private-sudo-fixture',
  },
);
void main() {
  late Directory directory;
  late String path;
  final databases = <WorkspaceDatabase>[];
  WorkspaceDatabase open({SecretVault? legacy}) {
    final db = WorkspaceDatabase.open(
      path,
      key: SecretKeyData(List.filled(32, 7)),
      legacy: legacy,
    );
    databases.add(db);
    return db;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('antirkn-database-test-');
    path = '${directory.path}/test.sqlite';
  });
  tearDown(() async {
    for (final db in databases) {
      await db.close();
    }
    databases.clear();
    await directory.delete(recursive: true);
  });

  test('server vault session preserves lock and revision behavior', () async {
    await expectServerSessionBehavior(open());
  });

  test(
    'batch server deletion is atomic, checks revisions and protects unselected jumps',
    () async {
      final db = open();
      final a = db.newServerId(), b = db.newServerId(), c = db.newServerId();
      final one = await db.openServer(a),
          two = await db.openServer(b),
          three = await db.openServer(c);
      await one.saveProfile(profile('one.test'));
      await two.saveProfile(profile('two.test', jump: a));
      await three.saveProfile(profile('three.test'));
      var reviewed = await db.listServers();
      await expectLater(
        db.deleteServers(reviewed.where((s) => s.id == a).toList()),
        throwsA(isA<VaultFailure>()),
      );
      expect(await db.listServers(), hasLength(3));
      final other = open();
      await (await other.openServer(
        b,
      )).saveProfile(profile('two.changed', jump: a));
      await expectLater(
        db.deleteServers(reviewed.where((s) => s.id != c).toList()),
        throwsA(isA<VaultFailure>()),
      );
      expect(await db.listServers(), hasLength(3));
      reviewed = await db.listServers();
      for (final id in [a, b, c]) {
        await db.writeSetting('serverTrafficBaseline:$id', '{}');
      }
      await db.writeSetting('language', 'ru');
      await db.deleteServers(reviewed.where((s) => s.id != c).toList());
      expect((await db.listServers()).map((s) => s.id), [c]);
      // Settings of a deleted server go with it; others stay.
      expect(await db.readSetting('serverTrafficBaseline:$a'), isNull);
      expect(await db.readSetting('serverTrafficBaseline:$b'), isNull);
      expect(await db.readSetting('serverTrafficBaseline:$c'), '{}');
      expect(await db.readSetting('language'), 'ru');
      await expectLater(
        one.saveProfile(profile('stale.test')),
        throwsA(isA<VaultFailure>()),
      );
      expect((await other.listServers()).map((s) => s.id), [c]);
    },
  );

  for (final isolated in [false, true]) {
    test(
      'forget a lost SSH jump detaches references atomically (isolated=$isolated)',
      () async {
        final db = isolated
            ? await WorkspaceDatabase.openIsolated(
                path,
                key: SecretKeyData(List.generate(32, (i) => i)),
              )
            : open();
        if (isolated) databases.add(db);
        final a = db.newServerId(), b = db.newServerId();
        await (await db.openServer(a)).saveProfile(profile('lost.test'));
        await (await db.openServer(
          b,
        )).saveProfile(profile('remaining.test', jump: a));
        final stale = await db.openServer(b);
        var before = await db.listServers();
        final original = before.singleWhere((s) => s.id == b);
        await (await db.openServer(a)).saveProfile(profile('lost-new.test'));
        await expectLater(
          db.deleteServers(
            before.where((s) => s.id == a).toList(),
            detachJumpReferences: true,
          ),
          throwsA(isA<VaultFailure>()),
        );
        expect(
          (await db.listServers())
              .singleWhere((s) => s.id == b)
              .profile
              .jumpServerId,
          a,
        );
        before = await db.listServers();
        final heads = journalHeads(path);
        await db.deleteServers(
          before.where((s) => s.id == a).toList(),
          detachJumpReferences: true,
        );
        final saved = (await db.listServers()).single;
        expect(saved.id, b);
        expect(saved.profile.jumpServerId, isNull);
        expect(saved.profile.secrets, original.profile.secrets);
        expect(
          saved.profile.hostKey?.fingerprint,
          original.profile.hostKey?.fingerprint,
        );
        expect(saved.revision, original.revision + 1);
        expect(movedHeads(heads, journalHeads(path)), {
          'server:$a',
          'server:$b',
        });
        final raw = sqlite3.open(path);
        try {
          expect(
            raw
                .select(
                  "SELECT entity_id FROM sync_heads WHERE entity_kind='server' AND deleted=1",
                )
                .map((r) => r['entity_id']),
            [a],
          );
        } finally {
          raw.dispose();
        }
        await expectLater(
          stale.saveProfile(profile('stale.test', jump: a)),
          throwsA(isA<VaultFailure>()),
        );
      },
    );
  }

  test(
    'runner request and cursor survive restart encrypted and isolated by server',
    () async {
      final db = open();
      const source = '{"pending":"private-runner-fixture","cursor":12}';
      await db.writeRunnerJournal('one', source);
      await db.writeRunnerJournal('two', '{"cursor":3}');
      await db.close();
      expect(
        String.fromCharCodes(await File(path).readAsBytes()),
        isNot(contains('private-runner-fixture')),
      );
      final reopened = open();
      expect(await reopened.readRunnerJournal('one'), source);
      expect(await reopened.readRunnerJournal('two'), '{"cursor":3}');
      expect(await reopened.readRunnerJournal('absent'), isNull);
      expect(await reopened.readDraft(), isNull);
    },
  );

  test(
    'jump reference survives restart and deletion without losing the route',
    () async {
      final db = open();
      final a = db.newServerId(), b = db.newServerId();
      await (await db.openServer(a)).saveProfile(profile('jump.example'));
      await (await db.openServer(
        b,
      )).saveProfile(profile('target.example', jump: a));
      final restarted = open();
      final target = (await restarted.openServer(b)).profile!;
      expect(target.jumpServerId, a);
      expect(
        resolveSshRoute(
          target,
          (await restarted.listServers()).map((s) => s.profile),
        ).map((s) => s.id),
        [a, b],
      );
      await (await restarted.openServer(a)).saveProfile(null);
      final dangling = (await open().openServer(b)).profile!;
      expect(dangling.jumpServerId, a);
      expect(() => resolveSshRoute(dangling, []), throwsA(isA<SshFailure>()));
    },
  );

  test(
    'multiple servers, settings and encrypted template survive reopen; DB/WAL contain no credentials',
    () async {
      final db = open();
      final idA = db.newServerId(), idB = db.newServerId();
      final a = await db.openServer(idA), b = await db.openServer(idB);
      await a.saveProfile(profile('a.example', name: 'A'));
      await b.saveProfile(profile('b.example', name: 'B'));
      await db.writeLanguage(AppLanguage.ru);
      await db.writeSetting('theme', 'dark');
      await db.writeSetting('motion', 'off');
      await db.writeDraft('# private-template-fixture\nproxies: []');
      for (final file in directory.listSync().whereType<File>()) {
        final raw = String.fromCharCodes(await file.readAsBytes());
        for (final secret in [
          'private-login-fixture',
          'private-password-fixture',
          'private-key-fixture',
          'private-passphrase-fixture',
          'private-sudo-fixture',
          'private-template-fixture',
        ]) {
          expect(raw.contains(secret), isFalse, reason: secret);
        }
      }
      await db.close();
      final reopened = open();
      final records = await reopened.listServers();
      expect(records.map((e) => e.id).toSet(), {idA, idB});
      expect(records.map((e) => e.profile.id).toSet(), {idA, idB});
      expect(
        (await reopened.openServer(idA)).profile!.hostKey!.fingerprint,
        'SHA256:a.example',
      );
      expect(await reopened.readLanguage(), AppLanguage.ru);
      expect(await reopened.readSetting('theme'), 'dark');
      expect(await reopened.readSetting('motion'), 'off');
      expect(
        await reopened.readDraft(),
        '# private-template-fixture\nproxies: []',
      );
      expect(
        (await reopened.openServer(
          idA,
        )).profile!.secrets[ServerSecret.sudoPassword],
        'private-sudo-fixture',
      );
      expect(
        (await reopened.openServer(
          idA,
        )).profile!.secrets[ServerSecret.sshPassword],
        'private-password-fixture',
      );
      final editing = await reopened.openServer(idA);
      await editing.saveProfile(profile('a.example', name: 'Renamed'));
      expect(
        (await reopened.listServers())
            .firstWhere((e) => e.id == idA)
            .profile
            .name,
        'Renamed',
      );
      await editing.saveProfile(null);
      expect((await reopened.listServers()).single.id, idB);
    },
  );

  test(
    'last server metrics and addresses survive restart without cached privileges or running state',
    () async {
      final db = open();
      final id = db.newServerId();
      final time = DateTime.utc(2026, 9, 13);
      await (await db.openServer(id)).saveProfile(
        profile('fixture.example').withInfo(
          ServerInfo(
            os: 'Ubuntu 24.04.3 LTS',
            architecture: 'x86_64',
            observedAt: time,
            publicAddresses: [
              IpAddress.parse('93.184.215.15'),
              IpAddress.parse('2606:4700::1111'),
            ],
            software: ServerSoftwareInventory(
              observedAt: time,
              facts: const {
                ServerFact.freeDiskKiB: InventoryValue.ok('1234'),
                ServerFact.totalDiskKiB: InventoryValue.ok('5678'),
                ServerFact.networkTraffic: InventoryValue.ok(
                  '11111111-1111-1111-1111-111111111111\neth0 1024 2048',
                ),
                ServerFact.uid: InventoryValue.ok('0'),
              },
              sockets: const [],
              components: [
                ComponentObservation(
                  component: VpnComponent.amneziaWg,
                  presence: ComponentPresence.detected,
                  issues: const [],
                  installations: const [
                    ComponentInstallation(
                      source: InstallationSource.binary,
                      identity: '/usr/bin/awg',
                      version: InventoryValue.ok('3.1.20260812'),
                    ),
                    ComponentInstallation(
                      source: InstallationSource.docker,
                      identity: 'amnezia-awg2',
                      state: ServiceState.running,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      await db.close();
      final saved = (await open().listServers()).single.profile.lastInfo!;
      expect(saved.os, 'Ubuntu 24.04.3 LTS');
      expect(saved.observedAt, time);
      expect(saved.publicAddresses!.map((ip) => ip.canonical), [
        '93.184.215.15',
        '2606:4700::1111',
      ]);
      expect(saved.software!.facts[ServerFact.freeDiskKiB]!.value, '1234');
      expect(saved.software!.facts[ServerFact.totalDiskKiB]!.value, '5678');
      expect(
        ServerTrafficSnapshot.parse(
          saved.software!.facts[ServerFact.networkTraffic]!.value!,
        ).received,
        1024,
      );
      expect(saved.software!.facts.containsKey(ServerFact.uid), isFalse);
      expect(
        saved.software!.components.single.installations.first.version!.value,
        '3.1.20260812',
      );
      expect(
        saved.software!.components.single.installations.last.state,
        ServiceState.unknown,
      );
    },
  );

  test(
    'stale writers and deleted records cannot overwrite newer credentials or resurrect a server',
    () async {
      final db = open(), other = open();
      final id = db.newServerId();
      await (await db.openServer(id)).saveProfile(profile('a.example'));
      final first = await db.openServer(id), stale = await other.openServer(id);
      await first.saveProfile(profile('new.example'));
      await expectLater(
        stale.saveProfile(profile('stale.example')),
        throwsA(isA<VaultFailure>()),
      );
      await first.saveProfile(null);
      await expectLater(
        stale.saveProfile(profile('stale.example')),
        throwsA(isA<VaultFailure>()),
      );
      expect(await db.listServers(), isEmpty);
    },
  );

  test('failed transaction keeps old profile and its trusted host key', () async {
    final db = open();
    final id = db.newServerId();
    final store = await db.openServer(id);
    await store.saveProfile(profile('a.example'));
    final raw = sqlite3.open(path);
    raw.execute(
      "CREATE TRIGGER reject_update BEFORE UPDATE ON servers BEGIN SELECT RAISE(ABORT, 'fixture'); END",
    );
    raw.dispose();
    await expectLater(
      store.saveProfile(profile('b.example')),
      throwsA(anything),
    );
    expect(store.profile!.host, 'a.example');
    expect(
      (await db.listServers()).single.profile.hostKey!.fingerprint,
      'SHA256:a.example',
    );
  });

  test(
    'authentication binds encrypted payload to the server ID and revision',
    () async {
      final db = open();
      final a = db.newServerId(), b = db.newServerId();
      await (await db.openServer(a)).saveProfile(profile('a.example'));
      await (await db.openServer(b)).saveProfile(profile('b.example'));
      final raw = sqlite3.open(path);
      // Deliberate tampering bypasses the guard against old application writers.
      raw.execute('BEGIN IMMEDIATE');
      raw.execute(
        'UPDATE sync_identity SET write_guard=1, writer_device=device_id, writer_version=7',
      );
      raw.execute(
        'UPDATE servers SET payload = (SELECT payload FROM servers WHERE id = ?) WHERE id = ?',
        [a, b],
      );
      raw.execute('UPDATE sync_identity SET write_guard=0');
      raw.execute('COMMIT');
      raw.dispose();
      await expectLater(db.listServers(), throwsA(isA<VaultFailure>()));
      expect((await db.openServer(a)).profile!.host, 'a.example');
    },
  );

  for (final isolated in [false, true]) {
    group('legacy migration (isolated=$isolated)', () {
      Future<WorkspaceDatabase> openWithLegacy(SecretVault legacy) async {
        if (!isolated) return open(legacy: legacy);
        final db = await WorkspaceDatabase.openIsolated(
          path,
          key: SecretKeyData(List.filled(32, 7)),
          legacy: legacy,
        );
        databases.add(db);
        return db;
      }

      for (final mode in VaultMode.values) {
        test('$mode imports once and keeps the old encrypted file', () async {
          final files = _Files();
          final legacy = EncryptedSecretVault(files: files, keys: _Keys());
          const password = 'fixture-master-password';
          await legacy.create(mode, password: password);
          await legacy.saveProfile(
            profile('legacy.example', name: 'Old server'),
          );
          legacy.lock();
          final original = files.value;
          final db = await openWithLegacy(legacy);
          await db.inspectLegacy();
          if (mode == VaultMode.masterPassword) {
            expect(db.needsLegacyPassword, isTrue);
            await expectLater(
              db.migrateLegacy(password: 'incorrect'),
              throwsA(
                isA<VaultFailure>().having(
                  (error) => error.issue,
                  'issue',
                  VaultIssue.incorrectPasswordOrDamaged,
                ),
              ),
            );
            expect(legacy.isUnlocked, isFalse);
            expect(db.needsLegacyPassword, isTrue);
            expect(await db.listServers(), isEmpty);
            await db.migrateLegacy(password: password);
          }
          final migrated = (await db.listServers()).single;
          expect(migrated.profile.name, 'Old server');
          expect(migrated.profile.secrets, profile('legacy.example').secrets);
          expect(
            migrated.profile.hostKey!.fingerprint,
            'SHA256:legacy.example',
          );
          expect(db.needsLegacyPassword, isFalse);
          expect(legacy.isUnlocked, isFalse);

          await db.migrateLegacy(password: 'incorrect');
          expect((await db.listServers()).single.id, migrated.id);
          final handle = await db.openServer(migrated.id);
          await handle.saveProfile(null);
          await db.close();
          final reopened = await openWithLegacy(legacy);
          await reopened.inspectLegacy();
          expect(await reopened.listServers(), isEmpty);
          expect(files.value, original);
        });
      }

      test('an empty legacy vault is marked as migrated', () async {
        final legacy = EncryptedSecretVault(files: _Files(), keys: _Keys());
        await legacy.create(VaultMode.system);
        legacy.lock();
        final db = await openWithLegacy(legacy);
        await db.migrateLegacy();
        expect(await db.listServers(), isEmpty);
        expect(legacy.isUnlocked, isFalse);
        expect(db.needsLegacyPassword, isFalse);
        await db.close();

        await legacy.unlock();
        await legacy.saveProfile(profile('added-to-legacy.example'));
        legacy.lock();
        final reopened = await openWithLegacy(legacy);
        await reopened.migrateLegacy();
        expect(await reopened.listServers(), isEmpty);
      });

      test('concurrent calls on one database share the legacy vault', () async {
        final keys = _Keys();
        final legacy = EncryptedSecretVault(files: _Files(), keys: keys);
        await legacy.create(VaultMode.system);
        await legacy.saveProfile(profile('legacy.example'));
        legacy.lock();
        final db = await openWithLegacy(legacy);
        final unlockStarted = Completer<void>();
        final allowUnlock = Completer<void>();
        keys.beforeRead = () {
          unlockStarted.complete();
          return allowUnlock.future;
        };

        final first = db.migrateLegacy();
        await unlockStarted.future;
        final migrations = Future.wait([first, db.migrateLegacy()]);
        try {
          // Let a second marker request complete while the caller's vault
          // is busy, without waiting on the vault from inside the worker.
          if (isolated) await db.listServers();
        } finally {
          allowUnlock.complete();
        }
        await migrations;
        expect((await db.listServers()).single.profile.host, 'legacy.example');
        expect(legacy.isUnlocked, isFalse);
      });

      test('concurrent database connections import only once', () async {
        final files = _Files(), keys = _Keys();
        final legacy = EncryptedSecretVault(files: files, keys: keys);
        final otherLegacy = EncryptedSecretVault(files: files, keys: keys);
        await legacy.create(VaultMode.system);
        await legacy.saveProfile(profile('legacy.example'));
        legacy.lock();
        final db = await openWithLegacy(legacy);
        final other = await openWithLegacy(otherLegacy);
        await db.readWorkspaceIdentity();
        await other.readWorkspaceIdentity();
        final heads = journalHeads(path);

        final bothUnlocking = Completer<void>();
        var unlocks = 0;
        keys.beforeRead = () {
          // Both connections pass the first marker check before either imports.
          if (++unlocks == 2) bothUnlocking.complete();
          return bothUnlocking.future;
        };
        await Future.wait([db.migrateLegacy(), other.migrateLegacy()]);

        final imported = (await db.listServers()).single;
        expect(imported.profile.host, 'legacy.example');
        expect((await other.listServers()).single.id, imported.id);
        expect(movedHeads(heads, journalHeads(path)), {
          'server:${imported.id}',
        });
        expect(legacy.isUnlocked, isFalse);
        expect(otherLegacy.isUnlocked, isFalse);
      });
    });
  }

  test(
    'migration rollback cannot leave an imported server without its marker',
    () async {
      final legacy = EncryptedSecretVault(files: _Files(), keys: _Keys());
      await legacy.create(VaultMode.system);
      await legacy.saveProfile(profile('legacy.example'));
      legacy.lock();
      final db = open(legacy: legacy);
      final raw = sqlite3.open(path);
      raw.execute(
        "CREATE TRIGGER reject_marker BEFORE INSERT ON migrations BEGIN SELECT RAISE(ABORT, 'fixture'); END",
      );
      await expectLater(db.migrateLegacy(), throwsA(anything));
      expect(await db.listServers(), isEmpty);
      raw.execute('DROP TRIGGER reject_marker');
      raw.dispose();
      await db.migrateLegacy();
      expect((await db.listServers()).single.profile.host, 'legacy.example');
    },
  );

  test('future schema is rejected without changing its version', () async {
    final raw = sqlite3.open(path);
    raw.userVersion = 99;
    raw.dispose();
    expect(open, throwsA(isA<VaultFailure>()));
    final after = sqlite3.open(path);
    expect(after.userVersion, 99);
    after.dispose();
  });

  test('oversized template does not replace the saved draft', () async {
    final db = open();
    await db.writeDraft('saved');
    await expectLater(
      db.writeDraft('x' * (256 * 1024 + 1)),
      throwsA(isA<VaultFailure>()),
    );
    expect(await db.readDraft(), 'saved');
  });
}
