import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter_test/flutter_test.dart';

import 'journal_data.dart';

Future<void> expectServerSessionBehavior(ServerRepository repository) async {
  final id = repository.newServerId();
  final session = await repository.openServer(id);
  final initial = fixtureServer();
  final updated = fixtureServer('updated.example');
  expect(session.isUnlocked, isTrue);
  expect(await session.inspect(), VaultMode.system);
  expect(session.profile, isNull);

  await session.saveProfile(null);
  expect(session.profile, isNull);
  expect(await repository.listServers(), isEmpty);

  await session.saveProfile(initial);
  expect(session.profile?.host, initial.host);
  expect((await repository.listServers()).single.revision, 1);
  final stale = await repository.openServer(id);

  session.lock();
  expect(session.isUnlocked, isFalse);
  expect(stale.isUnlocked, isTrue);
  expect(session.profile?.host, initial.host);
  final locked = throwsA(
    isA<VaultFailure>().having(
      (error) => error.issue,
      'issue',
      VaultIssue.locked,
    ),
  );
  await expectLater(session.saveProfile(updated), locked);
  await expectLater(session.saveProfile(null), locked);
  expect((await repository.listServers()).single.revision, 1);

  await session.unlock();
  expect(session.isUnlocked, isTrue);
  await session.saveProfile(updated);
  expect(session.profile?.host, updated.host);
  expect((await repository.listServers()).single.revision, 2);

  final busy = throwsA(
    isA<VaultFailure>().having(
      (error) => error.issue,
      'issue',
      VaultIssue.busy,
    ),
  );
  await expectLater(stale.saveProfile(initial), busy);
  await expectLater(stale.saveProfile(null), busy);
  expect(stale.profile?.host, initial.host);
  expect((await repository.listServers()).single.profile.host, updated.host);

  await session.saveProfile(null);
  expect(session.profile, isNull);
  expect(await repository.listServers(), isEmpty);
  expect((await repository.openServer(id)).profile, isNull);
}
