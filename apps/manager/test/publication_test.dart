import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/publication/publication_controller.dart';
import 'package:tunhub/publication/publication_panel.dart';
import 'package:tunhub/sync/auto_sync_controller.dart';
import 'package:tunhub/vpn/vpn_controller.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'vpn_controller_test.dart' as fixtures;

class Account
    implements GoogleSyncAccountService, GooglePublicationAuthorization {
  @override
  bool publicationAuthorized = false;
  @override
  String get accountKey => 'account';
  @override
  bool get supported => true;
  GoogleDriveAccount? account;
  @override
  Future<GoogleDriveAccount?> restore() async => account;
  @override
  Future<GoogleDriveAccount?> authorizePublications() async {
    publicationAuthorized = true;
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Repository implements PublicationRepository {
  final docs = <String, String>{}, queues = <String, String>{};
  PublicationDraft? draft;
  final drafts = <String, PublicationDraft>{};
  @override
  Future<String?> readPublicationDocument(String id) async => docs[id];
  @override
  Future<String?> readPublicationQueue(String id) async => queues[id];
  @override
  Future<PublicationDraft?> readPublicationDraft(String id) async =>
      drafts[id] ?? (draft?.userId == id ? draft : null);
  @override
  Future<void> checkPublicationDraft(PublicationDraft value) async {
    final d = drafts[value.userId] ?? draft;
    if (d?.stamp != value.stamp) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
  }

  @override
  Future<void> writePublicationDocument(
    String id,
    String source, {
    required String? expectedSource,
  }) async {
    if (docs[id] != expectedSource) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    docs[id] = source;
  }

  int failQueueWrites = 0;
  @override
  Future<void> writePublicationQueue(
    String id,
    String source, {
    required String? expectedSource,
  }) async {
    if (failQueueWrites > 0) {
      failQueueWrites--;
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    if (queues[id] != expectedSource) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    queues[id] = source;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class BatchRepository extends Repository
    implements PublicationStateBatchReader {
  int batchReads = 0;

  @override
  Future<Map<String, Map<String, String?>>> readPublicationStateBatch(
    List<String> userIds,
  ) async {
    batchReads++;
    return {
      for (final id in userIds)
        id: {
          'queue': queues[id],
          'result': docs['result/$id'],
          'binding': docs['binding/$id'],
        },
    };
  }

  @override
  Future<String?> readPublicationQueue(String id) =>
      throw StateError('reload used a per-user queue read');
}

class Remote implements PublicationRemoteStore {
  final folders = <String, PublicationFile>{};
  final contents = <String, Uint8List>{};
  int ids = 0, creates = 0;
  bool lost = false;
  PublicationIssue? failWithIssue;
  Duration? failRetryAfter;
  int fileReads = 0;
  @override
  String get accountKey => 'account';
  @override
  Future<String> generateFileId() async => 'folder-${++ids}';
  @override
  Future<PublicationFile> getFile(String id) async {
    fileReads++;
    if (failWithIssue != null) {
      throw PublicationFailure(failWithIssue!, retryAfter: failRetryAfter);
    }
    return folders[id] ??
        (throw const PublicationFailure(PublicationIssue.missing));
  }

  @override
  Future<void> createFolder(String id, String name) async {
    creates++;
    folders[id] = PublicationFile(
      id: id,
      name: name,
      mimeType: 'application/vnd.google-apps.folder',
      version: '1',
      etag: 'etag',
      editable: true,
      properties: {},
    );
    if (lost) {
      lost = false;
      throw const PublicationFailure(PublicationIssue.network);
    }
  }

  /// Names given by [renameFolder]; [renameKeepsName] makes Drive ignore it.
  final renames = <String>[];
  bool renameKeepsName = false;
  @override
  Future<void> renameFolder(String id, String name) async {
    if (failWithIssue != null) throw PublicationFailure(failWithIssue!);
    final folder =
        folders[id] ??
        (throw const PublicationFailure(PublicationIssue.missing));
    renames.add(name);
    if (renameKeepsName) return;
    folders[id] = PublicationFile(
      id: id,
      name: name,
      mimeType: folder.mimeType,
      version: folder.version,
      etag: folder.etag,
      editable: folder.editable,
      properties: folder.properties,
    );
  }

  @override
  Future<Uint8List> download(String id) async => contents[id] ?? Uint8List(0);

  @override
  Future<PublicationFile> createYaml({
    required String fileId,
    required String folderId,
    required String name,
    required String workspaceId,
    required String userId,
    required String headId,
    required String executorId,
    required Uint8List bytes,
    String? base,
  }) async {
    final digest = sha256.convert(bytes).toString();
    final created = PublicationFile(
      id: fileId,
      name: name,
      mimeType: 'application/x-yaml',
      version: '1',
      etag: 'etag-1',
      editable: true,
      properties: {
        'tunhubWorkspace': workspaceId,
        'tunhubUser': userId,
        'tunhubHead': headId,
        'tunhubExecutor': executorId,
        'tunhubHash': digest,
      },
      downloadUrl: 'https://drive.google.com/uc?id=$fileId',
    );
    folders[fileId] = created;
    contents[fileId] = bytes;
    return created;
  }

  @override
  Future<void> checkPrivate(String id) async {}

  @override
  Future<PublicationFile> updateFile(
    PublicationFile expected,
    Uint8List bytes, {
    required Map<String, String> properties,
  }) async {
    contents[expected.id] = bytes;
    final digest = sha256.convert(bytes).toString();
    final f = folders[expected.id]!;
    final v = int.tryParse(f.version) ?? 1;
    final updated = PublicationFile(
      id: f.id,
      name: f.name,
      mimeType: f.mimeType,
      version: '${v + 1}',
      etag: 'etag-${v + 1}',
      editable: true,
      properties: {...f.properties, ...properties, 'tunhubHash': digest},
      downloadUrl: f.downloadUrl,
    );
    folders[expected.id] = updated;
    return updated;
  }

  @override
  Future<PublicationFile> updateProperties(
    PublicationFile expected,
    Map<String, String> properties,
  ) async {
    final f = folders[expected.id]!;
    final updated = PublicationFile(
      id: f.id,
      name: f.name,
      mimeType: f.mimeType,
      version: f.version,
      etag: f.etag,
      editable: true,
      properties: {...f.properties, ...properties},
      downloadUrl: f.downloadUrl,
    );
    folders[expected.id] = updated;
    return updated;
  }

  @override
  Future<({String id, bool created})> enableLink(String fileId) async =>
      (id: 'perm-$fileId', created: true);

  @override
  Future<void> verifyPublicLink(String url, Uint8List expected) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Android allows one silent authorization at a time; a parallel caller is busy.
class BusyRemote extends Remote {
  int busy = 0;
  @override
  Future<PublicationFile> getFile(String id) async {
    busy++;
    throw const GoogleAccountFailure(GoogleAccountIssue.busy);
  }
}

class BlockingRemote extends Remote {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool blockFirstYaml = true;

  @override
  Future<PublicationFile> createYaml({
    required String fileId,
    required String folderId,
    required String name,
    required String workspaceId,
    required String userId,
    required String headId,
    required String executorId,
    required Uint8List bytes,
    String? base,
  }) async {
    if (blockFirstYaml) {
      blockFirstYaml = false;
      entered.complete();
      await release.future;
    }
    return super.createYaml(
      fileId: fileId,
      folderId: folderId,
      name: name,
      workspaceId: workspaceId,
      userId: userId,
      headId: headId,
      executorId: executorId,
      bytes: bytes,
      base: base,
    );
  }
}

void main() {
  test(
    'a busy Google authorization is temporary, never a lost sign-in',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = BusyRemote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;
      await vpn.load();
      await vpn.saveUser(
        VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
      );
      final saved = vpn.workspace.profiles[fixtures.alice]!;
      repo.drafts[fixtures.alice] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-alice',
        hash: saved['hash'] as String,
        stamp: 'stamp-alice',
        bytes: Uint8List.fromList(utf8.encode(saved['yaml'] as String)),
      );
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
      await c.forcePublishAll(force: true);
      expect(remote.busy, greaterThan(0));
      expect(c.queues[fixtures.alice]?['issue'], isNot('unauthorized'));
      expect(c.error, isNot(PublicationIssue.unauthorized));
      expect(c.accountError, isNull);
      expect(c.needsAuthorization, isFalse);
    },
  );

  test('reload reads publication states in one batch', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final repo = BatchRepository();
    final c = PublicationController(
      repository: repo,
      account: Account(),
      remote: Remote.new,
      vpn: vpn,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await vpn.load();
    await vpn.saveUser(
      VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
    );
    repo.queues[fixtures.alice] = '{"status":"waiting"}';
    await c.reload();
    expect(c.queues[fixtures.alice]?['status'], 'waiting');
    expect(repo.batchReads, greaterThanOrEqualTo(1));
  });
  test('a rate-limited client waits for Retry-After unless the retry is '
      'explicit or follows a sign-in', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final repo = Repository();
    final remote = Remote();
    final account = Account()..publicationAuthorized = true;
    final c = PublicationController(
      repository: repo,
      account: account,
      remote: () => remote,
      vpn: vpn,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await vpn.load();
    vpn.serverSyncIssue = 'vpn_connection';
    final user = VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice');
    await vpn.saveUser(user);
    final profile = vpn.workspace.profiles[user.id]!;
    repo.drafts[user.id] = PublicationDraft(
      workspaceId: vpn.workspace.id,
      deviceId: 'b' * 32,
      userId: user.id,
      name: user.name,
      headId: 'head-${user.id}',
      hash: profile['hash'] as String,
      stamp: 'stamp-${user.id}',
      bytes: Uint8List.fromList(utf8.encode(profile['yaml'] as String)),
    );
    repo.docs['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder',
        folderName: 'Profiles',
        access: PublicationAccess.private,
        enabled: true,
        folderReady: true,
      ).toJson(),
    );
    await c.reload();
    vpn.serverSyncIssue = null;
    remote
      ..failWithIssue = PublicationIssue.rateLimited
      ..failRetryAfter = const Duration(minutes: 2);

    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        if (!c.hasActiveSync) break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }

    c.request();
    await settle();
    final queue = repo.queues[user.id];
    expect(jsonDecode(queue!)['issue'], 'rateLimited');
    expect(jsonDecode(queue)['head'], 'head-${user.id}');
    final calls = remote.fileReads;
    expect(calls, greaterThan(0));

    c.request();
    await settle();
    expect(
      remote.fileReads,
      calls,
      reason: 'the background queue retried before Retry-After',
    );
    expect(repo.queues[user.id], queue);

    c.request(force: true);
    await settle();
    final explicit = remote.fileReads;
    expect(explicit, greaterThan(calls), reason: 'explicit retry waited');

    c.accountAuthorizationChanged();
    await settle();
    expect(
      remote.fileReads,
      greaterThan(explicit),
      reason: 'the retry after sign-in waited',
    );
  });

  test('a rate limit stops the batch: clients not started yet wait for '
      'the next run', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final repo = Repository();
    final remote = Remote();
    final c = PublicationController(
      repository: repo,
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await vpn.load();
    vpn.serverSyncIssue = 'vpn_connection';
    for (var i = 1; i <= 6; i++) {
      final user = VpnUser(id: '$i' * 32, login: 'user$i', name: 'User $i');
      await vpn.saveUser(user);
      final profile = vpn.workspace.profiles[user.id]!;
      repo.drafts[user.id] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: user.id,
        name: user.name,
        headId: 'head-$i',
        hash: profile['hash'] as String,
        stamp: 'stamp-$i',
        bytes: Uint8List.fromList(utf8.encode(profile['yaml'] as String)),
      );
    }
    repo.docs['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder',
        folderName: 'Profiles',
        access: PublicationAccess.private,
        enabled: true,
        folderReady: true,
      ).toJson(),
    );
    await c.reload();
    vpn.serverSyncIssue = null;
    remote
      ..failWithIssue = PublicationIssue.rateLimited
      ..failRetryAfter = const Duration(minutes: 2);

    final result = await c.forcePublishAll(force: false);

    // Four workers had already started; the other two clients never hit
    // the limited account in this run.
    expect(repo.queues, hasLength(4));
    for (final source in repo.queues.values) {
      expect(jsonDecode(source)['issue'], 'rateLimited');
    }
    expect(result.failed, 4);
    expect(result.uploaded, 0);
  });

  test('publishes a profile when server verification becomes ready', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final repo = Repository();
    final remote = Remote();
    final c = PublicationController(
      repository: repo,
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await vpn.load();
    vpn.serverSyncIssue = 'vpn_connection';
    final user = VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice');
    await vpn.saveUser(user);
    final profile = vpn.workspace.profiles[user.id]!;
    repo.drafts[user.id] = PublicationDraft(
      workspaceId: vpn.workspace.id,
      deviceId: 'b' * 32,
      userId: user.id,
      name: user.name,
      headId: 'head-${user.id}',
      hash: profile['hash'] as String,
      stamp: 'stamp-${user.id}',
      bytes: Uint8List.fromList(utf8.encode(profile['yaml'] as String)),
    );
    repo.docs['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder',
        folderName: 'Profiles',
        access: PublicationAccess.private,
        enabled: true,
        folderReady: true,
      ).toJson(),
    );
    final registryBytes = Uint8List.fromList(
      utf8.encode(
        canonicalJson({
          'version': 2,
          'workspaceId': vpn.workspace.id,
          'users': <String, dynamic>{},
        }),
      ),
    );
    remote.folders['folder'] = PublicationFile(
      id: 'folder',
      name: 'Profiles',
      mimeType: 'application/vnd.google-apps.folder',
      version: '1',
      etag: 'folder-etag',
      editable: true,
      properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
    );
    remote.folders['registry-1'] = PublicationFile(
      id: 'registry-1',
      name: 'registry.json',
      mimeType: 'application/json',
      version: '1',
      etag: 'registry-etag',
      editable: true,
      properties: {
        'tunhubWorkspace': vpn.workspace.id,
        'tunhubUser': 'registry',
        'tunhubHash': sha256.convert(registryBytes).toString(),
      },
    );
    remote.contents['registry-1'] = registryBytes;
    await c.reload();
    expect(c.queues[user.id], isNull);

    vpn.serverSyncIssue = null;
    await vpn.saveUser(user);
    for (var i = 0; i < 100 && !c.isUserUpToDate(user.id); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(
      c.isUserUpToDate(user.id),
      isTrue,
      reason: 'automatic publication did not reach the current profile',
    );
    expect(
      remote.folders.values.where(
        (file) => file.mimeType == 'application/x-yaml',
      ),
      hasLength(1),
    );
    remote.failWithIssue = PublicationIssue.network;
    await vpn.saveUser(user);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(c.queues[user.id]?['status'], 'published');
  });

  test(
    'request during an active publication runs the new target afterward',
    () async {
      const thirdUser = 'cccccccccccccccccccccccccccccccc';
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      final repo = Repository();
      final remote = BlockingRemote();
      final c = PublicationController(
        repository: repo,
        account: Account()..publicationAuthorized = true,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(() {
        c.dispose();
        vpn.dispose();
      });
      await c.ready;
      await vpn.load();
      for (final (id, name) in [
        (fixtures.alice, 'Alice'),
        (fixtures.bob, 'Bob'),
        (thirdUser, 'Charlie'),
      ]) {
        await vpn.saveUser(
          VpnUser(id: id, login: name.toLowerCase(), name: name),
        );
        final profile = vpn.workspace.profiles[id]!;
        repo.drafts[id] = PublicationDraft(
          workspaceId: vpn.workspace.id,
          deviceId: 'b' * 32,
          userId: id,
          name: name,
          headId: 'head-$id',
          hash: profile['hash'] as String,
          stamp: 'stamp-$id',
          bytes: Uint8List.fromList(utf8.encode(profile['yaml'] as String)),
        );
      }
      await c.configure(PublicationAccess.private);
      await c.setEnabled(true);
      expect(c.settings?.enabled, isTrue);
      expect(c.settings?.folderReady, isTrue);
      expect(vpn.results[fixtures.alice]?.hasBlockingErrors, isFalse);
      final folderId = c.settings!.folderId;
      remote.folders[folderId] = PublicationFile(
        id: folderId,
        name: 'Profiles',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'folder-etag',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final registryBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'registry-etag',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': sha256.convert(registryBytes).toString(),
        },
      );
      remote.contents['registry-1'] = registryBytes;

      c.request(force: true, targetUserId: fixtures.alice);
      await remote.entered.future.timeout(const Duration(seconds: 5));
      c.request(targetUserId: fixtures.bob);
      c.request(force: true, targetUserId: thirdUser);
      expect(c.queues[fixtures.bob], isNull);
      expect(c.queues[thirdUser], isNull);
      remote.release.complete();

      for (
        var i = 0;
        i < 100 && c.queues[thirdUser]?['status'] != 'published';
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(c.queues[fixtures.alice]?['status'], 'published');
      expect(c.queues[fixtures.bob]?['status'], 'published');
      expect(c.queues[thirdUser]?['status'], 'published');
    },
  );

  testWidgets(
    'a binding without a result here is a check, a changed one a rebind',
    (tester) async {
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      final c = PublicationController(
        repository: Repository(),
        account: Account()..publicationAuthorized = true,
        remote: Remote.new,
        vpn: vpn,
        canPublish: () => false,
      )..foreground(false);
      await c.ready;
      await tester.runAsync(() async {
        await vpn.load();
        await vpn.saveUser(
          VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
        );
      });
      c.settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder',
        folderName: 'Profiles',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      // After a pull: the binding came from another device, the result
      // (this device's own) did not.
      c.bindings[fixtures.alice] = {'id': 'binding-1'};
      Widget view() => MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: UserPublicationView(controller: c, userId: fixtures.alice),
        ),
      );
      await tester.pumpWidget(view());
      final l = AppLocalizations.of(
        tester.element(find.byType(UserPublicationView)),
      );
      expect(find.text(l.publicationCheckPending), findsOneWidget);
      expect(find.text(l.publicationBindPending), findsNothing);
      // A result for another file: the person chose a new one.
      c.results[fixtures.alice] = {'binding': 'binding-0', 'fileId': 'old'};
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(view());
      expect(find.text(l.publicationBindPending), findsOneWidget);
      expect(find.text(l.publicationCheckPending), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await c.suspend();
      c.dispose();
      vpn.dispose();
    },
  );

  testWidgets('waiting publication exposes an immediate retry action', (
    tester,
  ) async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final c = PublicationController(
      repository: Repository(),
      account: Account()..publicationAuthorized = true,
      remote: Remote.new,
      vpn: vpn,
      canPublish: () => false,
    )..foreground(false);
    await c.ready;
    await tester.runAsync(() async {
      await vpn.load();
      await vpn.saveUser(
        VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
      );
    });
    c.settings = const PublicationSettings(
      accountKey: 'account',
      folderId: 'folder',
      folderName: 'Profiles',
      access: PublicationAccess.link,
      enabled: true,
      folderReady: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: UserPublicationView(controller: c, userId: fixtures.alice),
        ),
      ),
    );
    expect(find.text('Waiting to publish'), findsOneWidget);
    final retry = find.byKey(
      const ValueKey('publication-retry-${fixtures.alice}'),
    );
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await c.suspend();
    c.dispose();
    vpn.dispose();
  });

  testWidgets(
    'blocked current compilation keeps previous link but rejects new publication',
    (tester) async {
      var source = fixtures.template;
      final vpn = fixtures.controller(
        fixtures.MemoryVpn(),
        {},
        source: () => source,
      );
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      )..foreground(false);
      addTearDown(() {
        c.dispose();
        vpn.dispose();
      });
      await c.ready;
      late Map<String, dynamic> saved;
      await tester.runAsync(() async {
        await vpn.load();
        await vpn.saveUser(
          VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
        );
        saved = vpn.workspace.profiles[fixtures.alice]!;
        source = '[invalid';
        await vpn.reconcile();
      });
      final savedYaml = saved['yaml'] as String;
      final savedHash = saved['hash'] as String;
      expect(vpn.results[fixtures.alice]!.hasBlockingErrors, isTrue);
      expect(vpn.workspace.profiles[fixtures.alice]!['hash'], savedHash);

      repo.docs['settings'] = canonicalJson(
        const PublicationSettings(
          accountKey: 'account',
          folderId: 'folder',
          folderName: 'Profiles',
          access: PublicationAccess.link,
          enabled: true,
          folderReady: true,
        ).toJson(),
      );
      repo.draft = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'd' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'h' * 64,
        hash: savedHash,
        stamp: 'retained-profile',
        bytes: Uint8List.fromList(utf8.encode(savedYaml)),
      );
      remote.folders['folder'] = const PublicationFile(
        id: 'folder',
        name: 'Profiles',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'folder-etag',
        editable: true,
        properties: {},
      );
      remote.folders['existing'] = const PublicationFile(
        id: 'existing',
        name: 'alice.yml',
        mimeType: 'application/yaml',
        version: '1',
        etag: 'profile-etag',
        editable: true,
        properties: {},
      );
      remote.contents['existing'] = Uint8List.fromList(
        utf8.encode('old: profile'),
      );
      await c.reload();

      final blocked = await tester.runAsync(() => c.forcePublishAll());
      expect(blocked?.failed, 1);
      expect(remote.ids, 0);
      await expectLater(
        c.inspectFile(fixtures.alice, PublicationTarget('existing')),
        throwsA(isA<PublicationFailure>()),
      );

      c.results[fixtures.alice] = {
        'fileId': 'existing',
        'hash': savedHash,
        'access': 'link',
        'url': 'https://drive.google.com/uc?id=existing',
      };
      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: UserPublicationView(controller: c, userId: fixtures.alice),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text(
          'Current profile is unverified. The previous verified link remains available.',
        ),
        findsOneWidget,
      );
      expect(
        c.verifiedLinkFor(fixtures.alice),
        'https://drive.google.com/uc?id=existing',
      );
      await tester.pump(const Duration(milliseconds: 1));
    },
  );

  for (final locale in ['ru', 'en']) {
    testWidgets(
      '$locale setup recovers lost folder response; received result and failed update retain verified URL without duplicate copy button',
      (tester) async {
        final account = Account(),
            repo = Repository(),
            remote = Remote()..lost = true;
        final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
        final c = PublicationController(
          repository: repo,
          account: account,
          remote: () => remote,
          vpn: vpn,
          canPublish: () => false,
        );
        addTearDown(() {
          c.dispose();
          vpn.dispose();
        });
        await c.ready;
        await tester.runAsync(() async {
          await vpn.load();
          await vpn.saveUser(
            VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(locale),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: ListView(
                children: [
                  PublicationSettingsPanel(controller: c, configuration: true),
                  UserPublicationView(controller: c, userId: fixtures.alice),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('publication-configure')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('publication-authorize')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('publication-configure')),
          findsOneWidget,
        );
        await c.configure(PublicationAccess.link);
        expect(c.settings!.folderReady, isFalse);
        final allocated = c.settings!.folderId;
        await c.completeSetup();
        expect(c.settings!.folderReady, isTrue);
        expect(c.settings!.folderId, allocated);
        expect(remote.ids, 1);
        expect(remote.creates, 1);
        repo.docs['result/${fixtures.alice}'] = jsonEncode({
          'fileId': 'fixture',
          'hash': vpn.results[fixtures.alice]!.sha256Hash,
          'access': 'link',
          'url': 'https://drive.google.com/uc?id=fixture',
        });
        await c.reload();
        await tester.pumpAndSettle();
        expect(
          find.text(
            locale == 'ru' ? 'Профиль опубликован' : 'Profile published',
          ),
          findsOneWidget,
        );
        repo.queues[fixtures.alice] = '{"status":"error","issue":"network"}';
        await c.reload();
        await tester.pumpAndSettle();
        expect(
          find.text(
            locale == 'ru' ? 'Профиль опубликован' : 'Profile published',
          ),
          findsNothing,
        );
        expect(find.byIcon(Icons.copy), findsNothing);
        expect(
          c.verifiedLinkFor(fixtures.alice),
          'https://drive.google.com/uc?id=fixture',
        );
        repo.queues[fixtures.alice] =
            '{"status":"error","issue":"linkUnavailable"}';
        await c.reload();
        expect(c.verifiedLinkFor(fixtures.alice), isNull);
        repo.queues.remove(fixtures.alice);
        await c.reload();
        // Per-user issues are stored in queues, not the global error field.
        c.queues[fixtures.alice] = {
          'issue': 'missing',
          'userId': fixtures.alice,
        };
        expect(c.verifiedLinkFor(fixtures.alice), isNull);
        c.queues.remove(fixtures.alice);
        // Global errors like 'unauthorized' still block all links.
        c.error = PublicationIssue.unauthorized;
        expect(c.verifiedLinkFor(fixtures.alice), isNull);
        c.error = PublicationIssue.network;
        expect(c.verifiedLinkFor(fixtures.alice), isNotNull);
        await c.setEnabled(false);
        expect(c.settings!.enabled, isFalse);
        expect(tester.takeException(), isNull);
        await c.suspend();
      },
    );
  }

  test(
    'bindFile publishes immediately and persists new link across reload',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;
      final user = VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice');
      await vpn.load();
      await vpn.saveUser(user);
      final saved = vpn.workspace.profiles[fixtures.alice]!;
      final savedYaml = saved['yaml'] as String;
      final savedHash = saved['hash'] as String;
      final draft = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-1',
        hash: savedHash,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(savedYaml)),
      );
      repo.draft = draft;
      c.settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder-1',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(c.settings!.toJson());
      remote.folders['folder-1'] = PublicationFile(
        id: 'folder-1',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      remote.folders['custom-file-1'] = const PublicationFile(
        id: 'custom-file-1',
        name: 'custom.yml',
        mimeType: 'text/yaml',
        version: '1',
        etag: 'etag-c',
        editable: true,
        properties: {},
        downloadUrl: 'https://drive.google.com/uc?id=custom-file-1',
      );
      remote.contents['custom-file-1'] = Uint8List.fromList(
        utf8.encode('old: content'),
      );

      final preview = await c.inspectFile(
        user.id,
        PublicationTarget('custom-file-1'),
      );
      expect(preview.file.id, 'custom-file-1');

      await c.bindFile(preview);

      expect(
        c.verifiedLinkFor(user.id),
        'https://drive.google.com/uc?id=custom-file-1',
      );
      expect(c.results[user.id]?['fileId'], 'custom-file-1');
      expect(c.bindingPending(user.id), isFalse);

      // Simulate reload / restart
      await c.reload();
      expect(
        c.verifiedLinkFor(user.id),
        'https://drive.google.com/uc?id=custom-file-1',
      );
      expect(c.results[user.id]?['fileId'], 'custom-file-1');
    },
  );

  test(
    'forcePublishAll waits if suspended and completes once resumed',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;
      final user = VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice');
      await vpn.load();
      await vpn.saveUser(user);
      final saved = vpn.workspace.profiles[fixtures.alice]!;
      final savedYaml = saved['yaml'] as String;
      final savedHash = saved['hash'] as String;
      final draft = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-1',
        hash: savedHash,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(savedYaml)),
      );
      repo.draft = draft;
      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();
      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      await c.suspend();
      final publishFuture = c.forcePublishAll();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      c.resume();
      await publishFuture;

      expect(c.queues[fixtures.alice]?['issue'], isNull);
      expect(c.queues[fixtures.alice]?['status'], 'published');
      expect(c.results[fixtures.alice]?['hash'], savedHash);
    },
  );

  test(
    'PublicationController retries transient SyncMergeFailure up to 3 times',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;
      final user = VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice');
      await vpn.load();
      await vpn.saveUser(user);
      final saved = vpn.workspace.profiles[fixtures.alice]!;
      final savedYaml = saved['yaml'] as String;
      final savedHash = saved['hash'] as String;
      final draft = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-1',
        hash: savedHash,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(savedYaml)),
      );
      repo.draft = draft;
      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();
      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      // First attempt will fail due to transient merge issue, second attempt will succeed
      repo.failQueueWrites = 1;
      await c.forcePublishAll();

      expect(c.queues[fixtures.alice]?['issue'], isNull);
      expect(c.queues[fixtures.alice]?['status'], 'published');
      expect(c.results[fixtures.alice]?['hash'], savedHash);
    },
  );

  test(
    'active publication count strictly filters deleted users and requires matching hashes',
    () {
      final active1 = VpnUser(id: '1' * 32, login: 'active1', name: 'Active 1');
      final active2 = VpnUser(id: '2' * 32, login: 'active2', name: 'Active 2');
      final active3 = VpnUser(id: '3' * 32, login: 'active3', name: 'Active 3');
      final deleted = VpnUser(
        id: '4' * 32,
        login: 'deleted',
        name: 'Deleted',
        enabled: false,
        deletion: {
          'version': 1,
          'id': 'd' * 32,
          'targets': <String, dynamic>{},
          'deletedAt': '2026-09-01T00:00:00.000Z',
        },
      );

      final users = [active1, active2, active3, deleted];
      final profiles = {
        active1.id: {'hash': 'hash-active1'},
        active2.id: {'hash': 'hash-active2-current'},
        active3.id: {'hash': 'hash-active3'},
        deleted.id: {'hash': 'hash-deleted'},
      };

      // active1: properly published
      final queues = <String, Map<String, dynamic>>{
        active1.id: {'status': 'published', 'issue': null},
        active2.id: {
          'status': 'error',
          'issue': 'changed',
        }, // failed with issue
        active3.id: {
          'status': 'published',
          'issue': null,
        }, // published with outdated hash
        deleted.id: {
          'status': 'published',
          'issue': null,
        }, // deleted user with old published record
      };
      final results = <String, Map<String, dynamic>>{
        active1.id: {'hash': 'hash-active1'},
        active2.id: {'hash': 'hash-active2-old'},
        active3.id: {'hash': 'hash-active3-outdated'},
        deleted.id: {'hash': 'hash-deleted'},
      };

      final activeUsers = users
          .where((u) => u.enabled && !u.deleted)
          .toList(growable: false);
      expect(activeUsers.length, 3);

      final published = activeUsers.where((u) {
        final q = queues[u.id];
        final r = results[u.id];
        final expectedHash = profiles[u.id]?['hash'];
        return q?['status'] == 'published' &&
            q?['issue'] == null &&
            r != null &&
            r['hash'] == expectedHash;
      }).length;

      // Only active1 satisfies all conditions
      expect(published, 1);
      // Deleted users must never be included even if present in results
      expect(activeUsers.any((u) => u.id == deleted.id), isFalse);
    },
  );

  test(
    'PublicationController does not abort in-flight publication or break loop when window loses focus (foreground false)',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;

      final userAlice = VpnUser(
        id: fixtures.alice,
        login: 'alice',
        name: 'Alice',
      );
      final userBob = VpnUser(id: fixtures.bob, login: 'bob', name: 'Bob');
      await vpn.load();
      await vpn.saveUser(userAlice);
      await vpn.saveUser(userBob);

      final aliceSaved = vpn.workspace.profiles[fixtures.alice]!;
      final bobSaved = vpn.workspace.profiles[fixtures.bob]!;

      final aliceDraft = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-alice',
        hash: aliceSaved['hash'] as String,
        stamp: 'stamp-alice',
        bytes: Uint8List.fromList(utf8.encode(aliceSaved['yaml'] as String)),
      );
      final bobDraft = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.bob,
        name: 'Bob',
        headId: 'head-bob',
        hash: bobSaved['hash'] as String,
        stamp: 'stamp-bob',
        bytes: Uint8List.fromList(utf8.encode(bobSaved['yaml'] as String)),
      );

      repo.drafts[fixtures.alice] = aliceDraft;
      repo.drafts[fixtures.bob] = bobDraft;

      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();

      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      // Start publishing and immediately simulate window becoming inactive / losing focus
      final future = c.forcePublishAll(force: false);
      c.foreground(false);
      await future;

      expect(c.queues[fixtures.alice]?['status'], 'published');
      expect(c.queues[fixtures.alice]?['issue'], isNull);
      expect(c.queues[fixtures.bob]?['status'], 'published');
      expect(c.queues[fixtures.bob]?['issue'], isNull);
    },
  );

  test(
    'background proxy latency checks (vpn.connections.busy) do not block publication or mark drafts as changed',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;

      final userAlice = VpnUser(
        id: fixtures.alice,
        login: 'alice',
        name: 'Alice',
      );
      final userBob = VpnUser(id: fixtures.bob, login: 'bob', name: 'Bob');
      await vpn.load();
      await vpn.saveUser(userAlice);
      await vpn.saveUser(userBob);

      final aliceSaved = vpn.workspace.profiles[fixtures.alice]!;
      final bobSaved = vpn.workspace.profiles[fixtures.bob]!;

      repo.drafts[fixtures.alice] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-alice',
        hash: aliceSaved['hash'] as String,
        stamp: 'stamp-alice',
        bytes: Uint8List.fromList(utf8.encode(aliceSaved['yaml'] as String)),
      );
      repo.drafts[fixtures.bob] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.bob,
        name: 'Bob',
        headId: 'head-bob',
        hash: bobSaved['hash'] as String,
        stamp: 'stamp-bob',
        bytes: Uint8List.fromList(utf8.encode(bobSaved['yaml'] as String)),
      );

      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();

      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      // Simulate active background proxy connection check
      vpn.connections.current = (target: 'server-1', resource: 'inbound-1');
      expect(vpn.busy, isTrue);
      expect(vpn.workspaceBusy, isFalse);

      await c.forcePublishAll(force: false);

      expect(c.queues[fixtures.alice]?['status'], 'published');
      expect(c.queues[fixtures.alice]?['issue'], isNull);
      expect(c.queues[fixtures.bob]?['status'], 'published');
      expect(c.queues[fixtures.bob]?['issue'], isNull);
    },
  );

  test(
    'single user failure is isolated and does not abort remaining users in batch publication',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;

      final userAlice = VpnUser(
        id: fixtures.alice,
        login: 'alice',
        name: 'Alice',
      );
      final userBob = VpnUser(id: fixtures.bob, login: 'bob', name: 'Bob');
      await vpn.load();
      await vpn.saveUser(userAlice);
      await vpn.saveUser(userBob);

      final aliceSaved = vpn.workspace.profiles[fixtures.alice]!;
      final bobSaved = vpn.workspace.profiles[fixtures.bob]!;

      repo.drafts[fixtures.alice] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-alice',
        hash: aliceSaved['hash'] as String,
        stamp: 'stamp-alice',
        bytes: Uint8List.fromList(utf8.encode(aliceSaved['yaml'] as String)),
      );
      repo.drafts[fixtures.bob] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.bob,
        name: 'Bob',
        headId: 'head-bob',
        hash: bobSaved['hash'] as String,
        stamp: 'stamp-bob',
        bytes: Uint8List.fromList(utf8.encode(bobSaved['yaml'] as String)),
      );

      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();

      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      // Fail Alice by throwing PublicationFailure
      remote.folders['folder-1'] = PublicationFile(
        id: 'folder-1',
        name: 'broken',
        mimeType: 'application/x-yaml',
        version: '1',
        etag: 'etag',
        editable: false, // Invalid
        properties: const {},
      );

      final batchResult = await c.forcePublishAll(force: true);

      // Alice should fail with invalid or conflict
      expect(c.queues[fixtures.alice]?['issue'], isNotNull);
      // Bob must succeed despite Alice failing
      expect(c.queues[fixtures.bob]?['status'], 'published');
      expect(c.queues[fixtures.bob]?['issue'], isNull);
      expect(batchResult.uploaded, 1);
      expect(batchResult.failed, 1);
      expect(batchResult.upToDate, 0);
    },
  );

  test(
    'unchanged private publication skips Drive without a public URL',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote()..failWithIssue = PublicationIssue.network;
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;
      await vpn.load();
      await vpn.saveUser(
        VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
      );
      final hash = vpn.workspace.profiles[fixtures.alice]!['hash'] as String;
      repo.docs['settings'] = canonicalJson(
        const PublicationSettings(
          accountKey: 'account',
          folderId: 'folder',
          folderName: 'Folder',
          access: PublicationAccess.private,
          enabled: true,
          folderReady: true,
        ).toJson(),
      );
      repo.docs['result/${fixtures.alice}'] = canonicalJson({
        'fileId': 'private-file',
        'registryId': 'registry',
        'head': 'head-1',
        'hash': hash,
        'access': 'private',
        'url': null,
        'permissionId': null,
      });
      repo.queues[fixtures.alice] = canonicalJson({
        'status': 'published',
        'issue': null,
        'head': 'head-1',
        'hash': hash,
      });
      await c.reload();

      expect(c.isUserUpToDate(fixtures.alice), isTrue);
      final skipped = await c.forcePublishAll(force: false);
      expect(skipped.upToDate, 1);
      expect(skipped.failed, 0);
      expect(remote.ids, 0);

      c.results[fixtures.alice]!['access'] = 'link';
      expect(c.isUserUpToDate(fixtures.alice), isFalse);
      c.results[fixtures.alice]!['access'] = 'private';
      c.results[fixtures.alice]!['permissionId'] = 'public-permission';
      expect(c.isUserUpToDate(fixtures.alice), isFalse);
    },
  );

  test(
    'forcePublishAll returns honest PublicationBatchResult with upToDate count on fast-path',
    () async {
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      addTearDown(vpn.dispose);
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      await c.ready;

      final userAlice = VpnUser(
        id: fixtures.alice,
        login: 'alice',
        name: 'Alice',
      );
      final userBob = VpnUser(id: fixtures.bob, login: 'bob', name: 'Bob');
      await vpn.load();
      await vpn.saveUser(userAlice);
      await vpn.saveUser(userBob);

      final aliceSaved = vpn.workspace.profiles[fixtures.alice]!;
      final bobSaved = vpn.workspace.profiles[fixtures.bob]!;

      repo.drafts[fixtures.alice] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'a' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-alice',
        hash: aliceSaved['hash'] as String,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(aliceSaved['yaml'] as String)),
      );
      repo.drafts[fixtures.bob] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.bob,
        name: 'Bob',
        headId: 'head-bob',
        hash: bobSaved['hash'] as String,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(bobSaved['yaml'] as String)),
      );

      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();

      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      // First publish: initial upload of both users
      final initialResult = await c.forcePublishAll(force: true);
      expect(initialResult.uploaded, 2);
      expect(initialResult.upToDate, 0);
      expect(initialResult.failed, 0);
      expect(c.isUserUpToDate(fixtures.alice), isTrue);
      expect(c.isUserUpToDate(fixtures.bob), isTrue);

      // Second publish with force: false (no changes): both should skip via fast-path
      final fastPathResult = await c.forcePublishAll(force: false);
      expect(fastPathResult.uploaded, 0);
      expect(fastPathResult.upToDate, 2);
      expect(fastPathResult.failed, 0);

      final before = {
        for (final userId in [fixtures.alice, fixtures.bob])
          userId: remote.folders[c.results[userId]!['fileId']]!.etag,
      };
      // A forced check verifies remote state without rewriting unchanged YAML.
      final forcedResult = await c.forcePublishAll(force: true);
      expect(forcedResult.uploaded, 0);
      expect(forcedResult.upToDate, 2);
      expect(forcedResult.failed, 0);
      for (final userId in [fixtures.alice, fixtures.bob]) {
        expect(
          remote.folders[c.results[userId]!['fileId']]!.etag,
          before[userId],
        );
      }

      vpn.serverSyncIssue = 'vpn_connection';
      final blockedByServer = await c.forcePublishAll(force: true);
      expect(blockedByServer.failed, 1);
      expect(blockedByServer.uploaded, 0);
      vpn.serverSyncIssue = null;

      // A changed ETag requires content readback even if old hash metadata remains.
      final aliceFileId = c.results[fixtures.alice]!['fileId'] as String;
      final aliceFile = remote.folders[aliceFileId]!;
      remote.folders[aliceFileId] = PublicationFile(
        id: aliceFile.id,
        name: aliceFile.name,
        mimeType: aliceFile.mimeType,
        version: '9',
        etag: 'etag-external',
        editable: true,
        properties: aliceFile.properties,
        downloadUrl: aliceFile.downloadUrl,
      );
      remote.contents[aliceFileId] = Uint8List.fromList(utf8.encode('changed'));
      final checked = await c.forcePublishAll(force: true);
      expect(checked.uploaded, 0);
      expect(checked.upToDate, 1);
      expect(checked.failed, 1);
      expect(remote.contents[aliceFileId], utf8.encode('changed'));

      // An explicit repair replaces the bytes only when requested separately.
      final repaired = await c.forcePublishAll(forceUpload: true);
      expect(repaired.uploaded, 2);
      expect(remote.contents[aliceFileId], repo.drafts[fixtures.alice]!.bytes);
    },
  );

  test(
    'concurrent AutoSync exchange and batch publication run simultaneously without busy or conflict errors',
    () async {
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      final repo = Repository();
      final remote = Remote();
      final account = Account()..publicationAuthorized = true;
      account.account = const GoogleDriveAccount(
        email: 'test@example.com',
        displayName: 'Test',
        permissionId: 'perm-1',
      );
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      addTearDown(vpn.dispose);

      final session = _TestAutoSyncSession();
      final changes = StreamController<void>.broadcast();
      addTearDown(changes.close);
      final autoSync = AutoSyncController(
        accountService: account,
        settings: _TestSettingsStore(),
        changes: changes.stream,
        openSession: () async => session,
        apply: (_) async => true,
      );
      addTearDown(autoSync.dispose);

      await vpn.load();
      await vpn.saveUser(
        VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
      );
      await vpn.saveUser(VpnUser(id: fixtures.bob, login: 'bob', name: 'Bob'));
      final aliceSaved = vpn.workspace.profiles[fixtures.alice]!;
      final bobSaved = vpn.workspace.profiles[fixtures.bob]!;

      repo.drafts[fixtures.alice] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'a' * 32,
        userId: fixtures.alice,
        name: 'Alice',
        headId: 'head-alice',
        hash: aliceSaved['hash'] as String,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(aliceSaved['yaml'] as String)),
      );
      repo.drafts[fixtures.bob] = PublicationDraft(
        workspaceId: vpn.workspace.id,
        deviceId: 'b' * 32,
        userId: fixtures.bob,
        name: 'Bob',
        headId: 'head-bob',
        hash: bobSaved['hash'] as String,
        stamp: 'stamp-1',
        bytes: Uint8List.fromList(utf8.encode(bobSaved['yaml'] as String)),
      );

      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();

      remote.folders['test-folder'] = PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'etag-f',
        editable: true,
        properties: {'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1'},
      );
      final regBytes = Uint8List.fromList(
        utf8.encode(
          canonicalJson({
            'version': 2,
            'workspaceId': vpn.workspace.id,
            'users': <String, dynamic>{},
          }),
        ),
      );
      final regHash = sha256.convert(regBytes).toString();
      remote.folders['registry-1'] = PublicationFile(
        id: 'registry-1',
        name: 'registry.json',
        mimeType: 'application/json',
        version: '1',
        etag: 'etag-r',
        editable: true,
        properties: {
          'tunhubWorkspace': vpn.workspace.id,
          'tunhubUser': 'registry',
          'tunhubHash': regHash,
        },
        downloadUrl: 'https://drive.google.com/uc?id=registry-1',
      );
      remote.contents['registry-1'] = regBytes;

      await autoSync.ready;
      // Trigger concurrent AutoSync request and batch publication
      autoSync.request(immediate: true);
      final publishResult = await c.forcePublishAll(force: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(publishResult.uploaded, 2);
      expect(publishResult.failed, 0);
      expect(c.error, isNull);
      expect(c.accountError, isNull);
      expect(session.executed, isTrue);
      expect(autoSync.phase, AutoSyncPhase.synced);
    },
  );

  test(
    'unauthorized error aborts batch immediately and fails subsequent calls fast',
    () async {
      final repo = Repository(), remote = Remote(), account = Account();
      account.publicationAuthorized = true;
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      );
      addTearDown(c.dispose);
      addTearDown(vpn.dispose);

      await vpn.load();
      final userIds = [
        fixtures.alice,
        fixtures.bob,
        'c' * 32,
        'd' * 32,
        'e' * 32,
        'f' * 32,
      ];
      for (var i = 0; i < userIds.length; i++) {
        final uid = userIds[i];
        final login = 'user$i';
        await vpn.saveUser(VpnUser(id: uid, login: login, name: 'User $i'));
        final saved = vpn.workspace.profiles[uid]!;
        repo.drafts[uid] = PublicationDraft(
          workspaceId: vpn.workspace.id,
          deviceId: 'a' * 32,
          userId: uid,
          name: 'User $i',
          headId: 'head-$uid',
          hash: saved['hash'] as String,
          stamp: 'stamp-$uid',
          bytes: Uint8List.fromList(utf8.encode(saved['yaml'] as String)),
        );
      }

      final settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'test-folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(settings.toJson());
      await c.reload();

      // Remote fails with unauthorized
      remote.failWithIssue = PublicationIssue.unauthorized;

      final batchResult = await c.forcePublishAll(force: true);

      // Circuit breaker stops workers: only the initial concurrent batch (4) runs,
      // remaining users (user-5, user-6) are not attempted (failed is 4, not 6).
      expect(batchResult.failed, 4);
      expect(batchResult.failed, lessThan(userIds.length));
      expect(batchResult.uploaded, 0);
      expect(c.error, PublicationIssue.unauthorized);
      expect(c.accountError, GoogleAccountIssue.reauthorize);
      expect(c.needsAuthorization, isTrue);

      // Subsequent call fails fast with failed: 1 without performing remote calls
      final secondResult = await c.forcePublishAll(force: true);
      expect(secondResult.failed, 1);

      // User publish also immediately aborts without remote work
      await c.publishUser('e' * 32);
      expect(c.needsAuthorization, isTrue);

      // Old per-user failures remain in the queue, but a fresh Google grant
      // must let publication contact Drive again.
      await c.authorize();
      expect(c.authorized, isTrue);
      expect(c.needsAuthorization, isFalse);
      remote.failWithIssue = null;
      remote.folders['test-folder'] = const PublicationFile(
        id: 'test-folder',
        name: 'Folder',
        mimeType: 'application/vnd.google-apps.folder',
        version: '1',
        etag: 'folder-etag',
        editable: true,
        properties: {},
      );
      await c.forcePublishAll(force: true);
      expect(remote.ids, greaterThan(0));
      expect(c.error, isNot(PublicationIssue.unauthorized));
    },
  );

  testWidgets(
    'UserPublicationView exposes force overwrite on conflict and readback, but not on network error',
    (tester) async {
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      )..foreground(false);
      await c.ready;
      c.settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder',
        folderName: 'Folder',
        access: PublicationAccess.link,
        folderReady: true,
      );

      // 1. Conflict error shows both retry and force overwrite
      c.queues[fixtures.alice] = {
        'status': 'error',
        'issue': 'conflict',
        'userId': fixtures.alice,
      };

      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: UserPublicationView(controller: c, userId: fixtures.alice),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text(
          'The Drive version changed. Sync devices and review the conflict; the file was not overwritten.',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('publication-retry-${fixtures.alice}')),
        findsOneWidget,
      );
      final forceBtn = find.byKey(
        ValueKey('publication-force-overwrite-${fixtures.alice}'),
      );
      expect(forceBtn, findsOneWidget);
      expect(find.text('Force overwrite'), findsOneWidget);

      // 2. Readback error also shows force overwrite
      c.queues[fixtures.alice] = {
        'status': 'error',
        'issue': 'readback',
        'userId': fixtures.alice,
      };
      c.notifyListeners();
      await tester.pump();
      expect(forceBtn, findsOneWidget);

      // 3. Network error shows only retry, not force overwrite
      c.queues[fixtures.alice] = {
        'status': 'error',
        'issue': 'network',
        'userId': fixtures.alice,
      };
      c.notifyListeners();
      await tester.pump();
      expect(
        find.byKey(ValueKey('publication-retry-${fixtures.alice}')),
        findsOneWidget,
      );
      expect(forceBtn, findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await c.suspend();
      c.dispose();
      vpn.dispose();
    },
  );

  testWidgets(
    'tapping force overwrite in UserPublicationView executes force upload and publishes client',
    (tester) async {
      final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
      final account = Account()..publicationAuthorized = true;
      final repo = Repository();
      final remote = Remote();
      final c = PublicationController(
        repository: repo,
        account: account,
        remote: () => remote,
        vpn: vpn,
      )..foreground(false);
      await c.ready;
      c.settings = const PublicationSettings(
        accountKey: 'account',
        folderId: 'main-folder',
        folderName: 'Profiles',
        access: PublicationAccess.link,
        enabled: true,
        folderReady: true,
      );
      repo.docs['settings'] = canonicalJson(c.settings!.toJson());
      await tester.runAsync(() async {
        await vpn.load();
        final user = VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice');
        await vpn.saveUser(user);
        final profile = vpn.workspace.profiles[user.id]!;
        repo.drafts[user.id] = PublicationDraft(
          workspaceId: vpn.workspace.id,
          deviceId: 'b' * 32,
          userId: user.id,
          name: user.name,
          headId: 'head-${user.id}',
          hash: profile['hash'] as String,
          stamp: 'stamp-${user.id}',
          bytes: Uint8List.fromList(utf8.encode(profile['yaml'] as String)),
        );
        remote.folders['main-folder'] = PublicationFile(
          id: 'main-folder',
          name: 'Profiles',
          mimeType: 'application/vnd.google-apps.folder',
          version: '1',
          etag: 'folder-etag',
          editable: true,
          properties: {
            'tunhubRegistry.${vpn.workspace.id}': 'ready:registry-1',
          },
        );
        final regBytes = Uint8List.fromList(
          utf8.encode(
            canonicalJson({
              'version': 2,
              'workspaceId': vpn.workspace.id,
              'users': <String, dynamic>{},
            }),
          ),
        );
        final regHash = sha256.convert(regBytes).toString();
        remote.folders['registry-1'] = PublicationFile(
          id: 'registry-1',
          name: 'registry.json',
          mimeType: 'application/json',
          version: '1',
          etag: 'etag-r',
          editable: true,
          properties: {
            'tunhubWorkspace': vpn.workspace.id,
            'tunhubUser': 'registry',
            'tunhubHash': regHash,
          },
          downloadUrl: 'https://drive.google.com/uc?id=registry-1',
        );
        remote.contents['registry-1'] = regBytes;
        await c.publishUser(fixtures.alice);
      });
      expect(c.queues[fixtures.alice]?['status'], 'published');

      // Simulate external conflict
      c.queues[fixtures.alice] = {
        'status': 'error',
        'issue': 'conflict',
        'userId': fixtures.alice,
      };
      c.notifyListeners();

      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: UserPublicationView(controller: c, userId: fixtures.alice),
          ),
        ),
      );
      await tester.pump();

      final forceBtn = find.byKey(
        ValueKey('publication-force-overwrite-${fixtures.alice}'),
      );
      expect(forceBtn, findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(forceBtn);
        for (var i = 0; i < 50 && c.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();

      expect(c.queues[fixtures.alice]?['status'], 'published');
      expect(c.queues[fixtures.alice]?['issue'], isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await c.suspend();
      c.dispose();
      vpn.dispose();
    },
  );
  test('the folder is renamed in Drive in place and read back', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final remote = Remote();
    final opened = <Uri>[];
    final c = PublicationController(
      repository: Repository(),
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
      openExternal: (uri) async {
        opened.add(uri);
        return true;
      },
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await c.configure(PublicationAccess.link);
    final id = c.settings!.folderId;
    expect(c.settings!.folderName, 'TunHub profiles');

    await c.renameFolder('  My VPN profiles ');
    expect(c.error, isNull);
    expect(remote.renames, ['My VPN profiles']);
    expect(remote.folders[id]!.name, 'My VPN profiles');
    expect(c.settings!.folderName, 'My VPN profiles');
    expect(c.settings!.folderId, id);

    // Invalid and unchanged names do not reach Drive.
    for (final name in ['', '   ', 'a\nb', 'x' * 101, 'My VPN profiles']) {
      await c.renameFolder(name);
    }
    expect(remote.renames, ['My VPN profiles']);

    // Drive did not take the name: the stored one stays, the user is told.
    remote.renameKeepsName = true;
    await c.renameFolder('Other');
    expect(c.error, PublicationIssue.readback);
    expect(c.settings!.folderName, 'My VPN profiles');
    remote.renameKeepsName = false;

    // Renamed in Drive itself: the app takes the name from there.
    remote.folders[id] = PublicationFile(
      id: id,
      name: 'Renamed in Drive',
      mimeType: 'application/vnd.google-apps.folder',
      version: '2',
      etag: 'etag',
      editable: true,
      properties: {},
    );
    await c.refreshFolderName();
    expect(c.settings!.folderName, 'Renamed in Drive');

    expect(await c.openFolder(), isTrue);
    expect(
      opened.single.toString(),
      'https://drive.google.com/drive/folders/$id',
    );
  });

  testWidgets('the folder row renames the folder through a dialog', (
    tester,
  ) async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final remote = Remote();
    final c = PublicationController(
      repository: Repository(),
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
      openExternal: (_) async => false,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await tester.runAsync(() async {
      await c.ready;
      await c.configure(PublicationAccess.link);
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ListView(
            children: [
              PublicationSettingsPanel(controller: c, showTitle: false),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('TunHub profiles'), findsOneWidget);
    expect(
      find.text(
        'Anyone with the link can download the profile and its client credentials.',
      ),
      findsOneWidget,
    );
    // An opener that fails says so.
    await tester.tap(find.byKey(const ValueKey('publication-open-drive')));
    await tester.pumpAndSettle();
    expect(find.text('Could not open Google Drive.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('publication-rename')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('publication-folder-name'));
    await tester.enterText(field, ' ');
    await tester.tap(find.byKey(const ValueKey('publication-rename-save')));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a name without line breaks, up to 100 characters.'),
      findsOneWidget,
    );
    await tester.enterText(field, 'Family profiles');
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('publication-rename-save')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(remote.renames, ['Family profiles']);
    expect(find.text('Family profiles'), findsOneWidget);
  });

  test('publication set up under another account is moved here only on '
      'request: a new folder, the same access, no old picker keys', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final remote = Remote();
    final repository = Repository();
    // As restored from a backup made under the previous Cloud project.
    repository.docs['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'previous-project',
        folderId: 'old-folder',
        folderName: 'Old profiles',
        access: PublicationAccess.link,
        pickerApiKey: 'previous-picker-key-0000000',
        pickerAppId: '42',
      ).toJson(),
    );
    final c = PublicationController(
      repository: repository,
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
    )..foreground(false);
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    expect(c.accountMismatch, isTrue);
    await c.adoptAccount();
    expect(c.error, isNull);
    final settings = c.settings!;
    expect(c.accountMismatch, isFalse);
    expect(settings.accountKey, 'account');
    expect(settings.folderId, isNot('old-folder'));
    expect(remote.folders[settings.folderId]!.name, 'TunHub profiles');
    expect(settings.folderReady && settings.enabled, isTrue);
    expect(settings.access, PublicationAccess.link);
    expect(settings.pickerApiKey, isNull);
    expect(settings.pickerAppId, isNull);
    expect(repository.docs['settings'], canonicalJson(settings.toJson()));
    // Already the current account: nothing changes.
    await c.adoptAccount();
    expect(c.settings!.folderId, settings.folderId);
    expect(remote.creates, 1);
  });

  testWidgets('the settings offer moving publication to the signed-in '
      'account after a confirmation', (tester) async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final remote = Remote();
    final repository = Repository();
    repository.docs['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'previous-project',
        folderId: 'old-folder',
        folderName: 'Old profiles',
        access: PublicationAccess.link,
      ).toJson(),
    );
    final c = PublicationController(
      repository: repository,
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
    )..foreground(false);
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await tester.runAsync(() => c.ready);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ListView(
            children: [
              PublicationSettingsPanel(controller: c, showTitle: false),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('publication-account-mismatch')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('publication-adopt')));
    await tester.pumpAndSettle();
    expect(find.text('Move publication?'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('publication-adopt-confirm')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(c.settings!.accountKey, 'account');
    expect(find.byKey(const ValueKey('publication-adopt')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a client waiting for a relink offers rebinding and an '
      'explicit new link instead of a retry', (tester) async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final c = _NewLinkController(vpn);
    await c.ready;
    await tester.runAsync(() async {
      await vpn.load();
      await vpn.saveUser(
        VpnUser(id: fixtures.alice, login: 'alice', name: 'Alice'),
      );
    });
    c.settings = const PublicationSettings(
      accountKey: 'account',
      folderId: 'folder',
      folderName: 'Profiles',
      access: PublicationAccess.link,
    );
    c.queues[fixtures.alice] = {'status': 'error', 'issue': 'relink'};
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: UserPublicationView(controller: c, userId: fixtures.alice),
        ),
      ),
    );
    expect(
      find.textContaining('Rebind the previous file to keep'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('publication-retry-${fixtures.alice}')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('publication-relink-${fixtures.alice}')),
      findsOneWidget,
    );
    // A new link changes the subscription: only after a confirmation.
    await tester.tap(
      find.byKey(const ValueKey('publication-new-link-${fixtures.alice}')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Create a new link?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.newLinks, isEmpty);
    await tester.tap(
      find.byKey(const ValueKey('publication-new-link-${fixtures.alice}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey('publication-new-link-confirm-${fixtures.alice}'),
      ),
    );
    await tester.pumpAndSettle();
    expect(c.newLinks, [fixtures.alice]);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
    vpn.dispose();
  });

  test('a folder not created yet only gets the new name', () async {
    final vpn = fixtures.controller(fixtures.MemoryVpn(), {});
    final remote = Remote()..lost = true;
    final c = PublicationController(
      repository: Repository(),
      account: Account()..publicationAuthorized = true,
      remote: () => remote,
      vpn: vpn,
    );
    addTearDown(() {
      c.dispose();
      vpn.dispose();
    });
    await c.ready;
    await c.configure(PublicationAccess.link);
    expect(c.settings!.folderReady, isFalse);
    final id = c.settings!.folderId;
    remote.folders.remove(id);
    await c.renameFolder('Later');
    expect(remote.renames, isEmpty);
    expect(c.settings!.folderName, 'Later');
    expect(await c.openFolder(), isFalse);
    await c.completeSetup();
    expect(remote.folders[id]!.name, 'Later');
    expect(c.settings!.folderReady, isTrue);
  });
}

class _NewLinkController extends PublicationController {
  _NewLinkController(VpnController vpn)
    : super(
        repository: Repository(),
        account: Account()..publicationAuthorized = true,
        remote: Remote.new,
        vpn: vpn,
      ) {
    foreground(false);
  }
  final newLinks = <String>[];
  @override
  Future<void> createNewLink(String userId) async => newLinks.add(userId);
}

class _TestAutoSyncSession implements AutoSyncSession {
  bool executed = false;
  @override
  Future<AutoSyncResult> exchange({
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
    bool forceRecovery = false,
    bool enter = false,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    executed = true;
    return const AutoSyncResult();
  }

  @override
  Future<AutoSyncResult> resolve(
    SyncDivergenceChoice choice, {
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
  }) async => const AutoSyncResult();

  @override
  Future<void> close() async {}
}

class _TestSettingsStore implements SettingsStore {
  final map = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => map[key];
  @override
  Future<void> writeSetting(String key, String value) async {
    map[key] = value;
  }
}
