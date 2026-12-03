import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_sync/tunhub_sync.dart';
import 'package:cryptography/cryptography.dart';
import 'package:test/test.dart';

const workspace = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    user = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));
Future<String> hash(Uint8List b) async => (await Sha256().hash(
  b,
)).bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
Future<PublicationDraft> draft(
  String head, {
  String? content,
  String device = 'cccccccccccccccccccccccccccccccc',
  String? user,
}) async {
  final b = bytes(content ?? 'proxies: []\n# $head');
  return PublicationDraft(
    workspaceId: workspace,
    deviceId: device,
    userId: user ?? 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    name: 'alice',
    headId: head,
    hash: await hash(b),
    stamp: head,
    bytes: b,
  );
}

class Repository implements PublicationRepository {
  Repository(this.current) {
    documents['settings'] = canonicalJson(
      const PublicationSettings(
        accountKey: 'account',
        folderId: 'folder',
        folderName: 'Test',
        access: PublicationAccess.link,
      ).toJson(),
    );
  }
  PublicationDraft? current;
  final documents = <String, String>{}, queues = <String, String>{};
  bool reject = false;
  @override
  Future<String?> readPublicationDocument(String id) async => documents[id];
  @override
  Future<void> writePublicationDocument(
    String id,
    String source, {
    required String? expectedSource,
  }) async {
    if (documents[id] != expectedSource) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    documents[id] = source;
  }

  bool failErrorQueueWrite = false;
  @override
  Future<String?> readPublicationQueue(String id) async => queues[id];
  @override
  Future<void> writePublicationQueue(
    String id,
    String source, {
    required String? expectedSource,
  }) async {
    if (failErrorQueueWrite && !source.contains('"issue":null')) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    if (queues[id] != expectedSource) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    queues[id] = source;
  }

  final drafts = <String, PublicationDraft>{};
  @override
  Future<PublicationDraft?> readPublicationDraft(String id) async =>
      drafts[id] ?? current;
  @override
  Future<void> checkPublicationDraft(PublicationDraft d) async {
    final expected = drafts[d.userId] ?? current;
    if (reject || expected?.headId != d.headId) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
  }
}

/// A repository bound to cloud sync: [snapshot] is the version it last
/// uploaded or received, [clean] whether its intent still equals it.
class SyncedRepository extends Repository implements PublicationBaselineReader {
  SyncedRepository(
    super.current, {
    this.snapshot = 'snap:5',
    this.clean = true,
  });
  String snapshot;
  bool clean;
  int baselineReads = 0;
  @override
  Future<PublicationBaseline?> readPublicationBaseline() async {
    baselineReads++;
    return PublicationBaseline(
      snapshot: snapshot,
      clean: clean,
      profiles: {
        for (final d in [?current, ...drafts.values]) d.userId: d.hash,
      },
    );
  }
}

class Blob {
  Blob(this.content, this.properties, {this.folder = false});
  Uint8List content;
  Map<String, String> properties;
  final bool folder;
  int version = 1;
}

class Remote implements PublicationRemoteStore {
  @override
  Future<void> trashFile(PublicationFile expected, String deletionId) async =>
      throw UnimplementedError();
  final blobs = <String, Blob>{'folder': Blob(bytes(''), {}, folder: true)};
  int ids = 0,
      createdProfiles = 0,
      updatedProfiles = 0,
      enableLinkCalls = 0,
      verifyPublicLinkCalls = 0,
      downloadCalls = 0,
      registryDownloadCalls = 0,
      profileDownloadCalls = 0,
      profilePropertyWrites = 0;
  bool loseCreate = false, loseUpdate = false, linkBroken = false;

  /// Whether metadata carries Drive's SHA-256 of the content.
  bool checksums = false;
  String? pauseContent;
  final paused = Completer<void>(), release = Completer<void>();
  final shared = <String>{};

  /// Remote calls in order, one per round trip, as `method:kind`.
  final calls = <String>[];

  /// Simulated round-trip time of getFile, download and writes.
  Duration latency = Duration.zero;
  int inFlight = 0, maxInFlight = 0;
  Future<void> _rtt() async {
    if (latency == Duration.zero) return Future<void>.value();
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      await Future<void>.delayed(latency);
    } finally {
      inFlight--;
    }
  }

  String _kind(String id) {
    final b = blobs[id];
    if (b == null) return 'missing';
    if (b.folder) return 'folder';
    return b.properties['tunhubUser'] == 'registry' ? 'registry' : 'profile';
  }

  void _call(String method, String id) => calls.add('$method:${_kind(id)}');
  @override
  String accountKey = 'account';
  @override
  Future<String> generateFileId() async {
    calls.add('generateFileId');
    return 'id-${++ids}';
  }

  @override
  Future<PublicationFile> getFile(String id) async {
    _call('getFile', id);
    await _rtt();
    return _read(id);
  }

  PublicationFile _read(String id) {
    final b = blobs[id];
    if (b == null) throw const PublicationFailure(PublicationIssue.missing);
    return PublicationFile(
      id: id,
      name: id,
      mimeType: b.folder
          ? 'application/vnd.google-apps.folder'
          : 'application/yaml',
      version: '${b.version}',
      etag: '"${b.version}"',
      editable: true,
      properties: Map.from(b.properties),
      downloadUrl: 'https://drive.google.com/uc?id=$id',
      checksum: checksums && !b.folder
          ? Sha256()
                .toSync()
                .hashSync(b.content)
                .bytes
                .map((v) => v.toRadixString(16).padLeft(2, '0'))
                .join()
          : null,
    );
  }

  @override
  Future<List<PublicationFile>> listFolders() async => [_read('folder')];
  @override
  Future<void> createFolder(String id, String name) async {
    if (blobs.containsKey(id)) {
      throw const PublicationFailure(PublicationIssue.conflict);
    }
    blobs[id] = Blob(bytes(''), {}, folder: true);
  }

  @override
  Future<void> renameFolder(String id, String name) async =>
      throw UnimplementedError();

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
    calls.add('createYaml');
    await _rtt();
    final digest = await hash(bytes);
    if (blobs.containsKey(fileId)) {
      throw const PublicationFailure(PublicationIssue.conflict);
    }
    blobs[fileId] = Blob(Uint8List.fromList(bytes), {
      'tunhubWorkspace': workspaceId,
      'tunhubUser': userId,
      'tunhubHead': headId,
      'tunhubExecutor': executorId,
      'tunhubHash': digest,
      'tunhubBase': ?base,
    });
    if (userId != 'registry') {
      createdProfiles++;
      if (loseCreate) {
        loseCreate = false;
        throw const PublicationFailure(PublicationIssue.network);
      }
    }
    return _read(fileId);
  }

  @override
  Future<void> createRegistry(
    String id,
    String folderId,
    String workspaceId,
    Uint8List data,
  ) async {
    await createYaml(
      fileId: id,
      folderId: folderId,
      name: 'registry',
      workspaceId: workspaceId,
      userId: 'registry',
      headId: 'registry',
      executorId: 'registry',
      bytes: data,
    );
  }

  Blob _check(PublicationFile expected) {
    final b = blobs[expected.id];
    if (b == null) throw const PublicationFailure(PublicationIssue.missing);
    if (expected.etag != '"${b.version}"') {
      throw const PublicationFailure(PublicationIssue.conflict);
    }
    return b;
  }

  @override
  Future<PublicationFile> updateProperties(
    PublicationFile expected,
    Map<String, String> properties,
  ) async {
    _call('updateProperties', expected.id);
    await _rtt();
    final b = _check(expected);
    b.properties = {...b.properties, ...properties};
    b.version++;
    if (!b.folder && b.properties['tunhubUser'] != 'registry') {
      profilePropertyWrites++;
    }
    return _read(expected.id);
  }

  @override
  Future<PublicationFile> updateFile(
    PublicationFile expected,
    Uint8List data, {
    required Map<String, String> properties,
  }) async {
    _call('updateFile', expected.id);
    await _rtt();
    final digest = await hash(data);
    if (pauseContent == utf8.decode(data)) {
      pauseContent = null;
      paused.complete();
      await release.future;
    }
    final b = _check(expected);
    b.content = Uint8List.fromList(data);
    b.properties = {...b.properties, ...properties, 'tunhubHash': digest};
    b.version++;
    if (b.properties['tunhubUser'] != 'registry') {
      updatedProfiles++;
      if (loseUpdate) {
        loseUpdate = false;
        throw const PublicationFailure(PublicationIssue.network);
      }
    }
    return _read(expected.id);
  }

  @override
  Future<Uint8List> download(String id) async {
    _call('download', id);
    await _rtt();
    downloadCalls++;
    if (blobs[id]?.properties['tunhubUser'] == 'registry') {
      registryDownloadCalls++;
    } else {
      profileDownloadCalls++;
    }
    return Uint8List.fromList(blobs[id]!.content);
  }

  @override
  Future<void> checkPrivate(String id) async {
    calls.add('checkPrivate');
    await _rtt();
    if (shared.contains(id)) {
      throw const PublicationFailure(PublicationIssue.conflict);
    }
  }

  @override
  Future<({String id, bool created})> enableLink(String id) async {
    calls.add('enableLink');
    enableLinkCalls++;
    final created = shared.add(id);
    // Like Drive, a new permission changes the file's metadata.
    if (created) blobs[id]?.version++;
    return (id: 'anyoneWithLink', created: created);
  }

  @override
  Future<void> removeLink(String id, String permissionId) async {
    calls.add('removeLink');
    shared.remove(id);
  }

  @override
  Future<void> verifyPublicLink(String url, Uint8List expected) async {
    calls.add('verifyPublicLink');
    verifyPublicLinkCalls++;
    final id = Uri.parse(url).queryParameters['id'];
    if (linkBroken ||
        !shared.contains(id) ||
        base64Encode(blobs[id]!.content) != base64Encode(expected)) {
      throw const PublicationFailure(PublicationIssue.linkUnavailable);
    }
  }

  String get profileId => blobs.entries
      .singleWhere((e) => e.value.properties['tunhubUser'] == user)
      .key;
}

PublicationCoordinator coordinator(Repository repo, Remote remote) =>
    PublicationCoordinator(repository: repo, remote: remote, jitter: (_) => 0);
Future<Map<String, dynamic>> publish(
  Repository repo,
  Remote remote, {
  bool retryNow = true,
}) async =>
    (await coordinator(repo, remote).publish(user, retryNow: retryNow))!;

void main() {
  test(
    'a device without a local result finds the published file read-only',
    () async {
      final first = Repository(await draft('head-1')), remote = Remote();
      expect((await publish(first, remote))['status'], 'published');
      final versions = {
        for (final entry in remote.blobs.entries)
          entry.key: entry.value.version,
      };
      final fresh = Repository(null);
      final file = await coordinator(
        fresh,
        remote,
      ).findPublished(user, workspace);
      expect(file?.id, remote.profileId);
      expect(file?.downloadUrl, contains(remote.profileId));
      expect({
        for (final entry in remote.blobs.entries)
          entry.key: entry.value.version,
      }, versions);
      expect(fresh.documents.keys, ['settings']);
      expect(fresh.queues, isEmpty);
      expect(
        await coordinator(
          fresh,
          remote,
        ).findPublished('cccccccccccccccccccccccccccccccc', workspace),
        isNull,
      );
    },
  );
  test(
    'a device that pulled the snapshot publishes an unchanged profile without writing to Drive',
    () async {
      const content = 'proxies: []\n# unchanged\n';
      final first = Repository(await draft('head-1', content: content)),
          remote = Remote();
      expect((await publish(first, remote))['status'], 'published');
      final versions = {
        for (final entry in remote.blobs.entries)
          entry.key: entry.value.version,
      };
      final created = remote.createdProfiles;
      // After a pull: the same profile under a new journal head, with no
      // local result or queue, on another device.
      final pulled = Repository(
        await draft(
          'head-after-pull',
          content: content,
          device: 'dddddddddddddddddddddddddddddddd',
        ),
      );
      expect((await publish(pulled, remote))['status'], 'published');
      expect(remote.createdProfiles, created);
      expect(remote.updatedProfiles, 0);
      expect(remote.profilePropertyWrites, 0);
      expect({
        for (final entry in remote.blobs.entries)
          entry.key: entry.value.version,
      }, versions);
      expect(
        jsonDecode(pulled.documents['result/$user']!)['fileId'],
        jsonDecode(first.documents['result/$user']!)['fileId'],
      );
    },
  );
  test(
    'first publication with two devices reserves one ID; receiver verifies without duplicate upload',
    () async {
      final first = Repository(await draft('head-1')),
          second = Repository(
            await draft('head-1', device: 'dddddddddddddddddddddddddddddddd'),
          );
      final remote = Remote();
      await Future.wait([publish(first, remote), publish(second, remote)]);
      expect((await publish(first, remote))['status'], 'published');
      expect((await publish(second, remote))['status'], 'published');
      expect(remote.createdProfiles, 1);
      expect(remote.updatedProfiles, 0);
      expect(
        jsonDecode(first.documents['result/$user']!)['fileId'],
        jsonDecode(second.documents['result/$user']!)['fileId'],
      );
      // The same result, except the time of the write: only the device
      // that wrote the profile knows it; the receiver only verified.
      Map<String, dynamic> without(PublicationRepository repo) =>
          jsonDecode((repo as dynamic).documents['result/$user'] as String)
              as Map<String, dynamic>;
      final a = without(first), b = without(second);
      expect([a, b].where((r) => r['publishedAt'] is String), hasLength(1));
      expect({...a}..remove('publishedAt'), {...b}..remove('publishedAt'));
    },
  );
  test(
    'lost create response recovers after coordinator restart using reserved ID',
    () async {
      final repo = Repository(await draft('head-1')),
          remote = Remote()..loseCreate = true;
      expect((await publish(repo, remote))['issue'], 'network');
      expect(repo.documents['result/$user'], isNull);
      expect((await publish(repo, remote))['status'], 'published');
      expect(remote.createdProfiles, 1);
    },
  );
  test(
    'lost update response reads back actual new revision without uploading again',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      await publish(repo, remote);
      final prior = repo.documents['result/$user'];
      repo.current = await draft('head-2');
      remote.loseUpdate = true;
      expect((await publish(repo, remote))['issue'], 'network');
      expect(repo.documents['result/$user'], prior);
      expect((await publish(repo, remote))['status'], 'published');
      expect(remote.updatedProfiles, 1);
      expect(remote.createdProfiles, 1);
      expect(
        jsonDecode(repo.documents['result/$user']!)['url'],
        jsonDecode(prior!)['url'],
      );
    },
  );
  test('another device\'s journal head on Drive is not a conflict: heads are '
      'per device and restart after a pull', () async {
    final repo = Repository(await draft('head-1')), remote = Remote();
    await publish(repo, remote);
    repo.current = await draft('head-2', device: 'd' * 32);
    expect(
      (await publish(repo, remote, retryNow: false))['status'],
      'published',
    );
    expect(remote.blobs[remote.profileId]!.properties['tunhubHead'], 'head-2');
  });
  test(
    'forceUpload overrides up-to-date hash and re-uploads profile bytes',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      await publish(repo, remote);
      expect(remote.updatedProfiles, 0);
      await coordinator(
        repo,
        remote,
      ).publish(user, retryNow: true, forceUpload: false);
      expect(remote.updatedProfiles, 0);
      await coordinator(
        repo,
        remote,
      ).publish(user, retryNow: true, forceUpload: true);
      expect(remote.updatedProfiles, 1);
    },
  );
  test(
    'external edit blocks update with readback error; an externally deleted '
    'file asks for a relink and only an explicit new link recreates it',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      await publish(repo, remote);
      final prior = repo.documents['result/$user'];
      final oldProfileId = remote.profileId;
      final file = remote.blobs[oldProfileId]!;
      file.content = bytes('external edit');
      file.version++;
      repo.current = await draft('head-2');
      expect((await publish(repo, remote))['issue'], 'readback');
      expect(repo.documents['result/$user'], prior);
      expect(remote.updatedProfiles, 0);
      // Deleted in Drive, or invisible to another Google project: Drive
      // answers both with 404, and a new file would change the link.
      remote.blobs.remove(oldProfileId);
      final blocked = await publish(repo, remote);
      expect(blocked['issue'], 'relink');
      expect(remote.createdProfiles, 1);
      expect(repo.documents['result/$user'], prior);
      final result = (await coordinator(
        repo,
        remote,
      ).publish(user, retryNow: true, allowNewFile: true))!;
      expect(result['status'], 'published');
      expect(remote.createdProfiles, 2);
      final newDoc = jsonDecode(repo.documents['result/$user']!) as Map;
      expect(newDoc['fileId'], isNot(oldProfileId));
      expect(remote.blobs.containsKey(newDoc['fileId']), isTrue);
    },
  );
  group('another Google project', () {
    // The state after a backup import under a new Cloud project: the old
    // folder, registry and files are not visible, the settings were moved to
    // the new account and a new folder.
    Future<(Repository, Remote, String)> moved() async {
      final repo = Repository(await draft('head-1')), old = Remote();
      await publish(repo, old);
      final oldFile = old.profileId;
      repo.documents['binding/$user'] = canonicalJson({
        'version': 1,
        'id': 'e' * 32,
        'workspaceId': workspace,
        'userId': user,
        'accountKey': 'account',
        'fileId': oldFile,
        'etag': '"1"',
        'hash': 'h',
        'access': 'link',
      });
      repo.documents['settings'] = canonicalJson(
        const PublicationSettings(
          accountKey: 'new-account',
          folderId: 'folder',
          folderName: 'TunHub profiles',
          access: PublicationAccess.link,
        ).toJson(),
      );
      return (
        repo,
        Remote()
          ..accountKey = 'new-account'
          ..ids = 100,
        oldFile,
      );
    }

    test('a client with a published link is not given a new file', () async {
      final (repo, remote, oldFile) = await moved();
      final prior = repo.documents['result/$user'];
      // The consent of the old account is not carried out (it would only
      // conflict forever); the missing registry entry asks for a relink.
      final queue = await publish(repo, remote);
      expect(queue['issue'], 'relink');
      expect(remote.createdProfiles, 0);
      expect(repo.documents['result/$user'], prior);
      expect(
        await coordinator(repo, remote).findPublished(user, workspace),
        isNull,
      );
      // An explicit new link: a new file and a new ID.
      final created = (await coordinator(
        repo,
        remote,
      ).publish(user, retryNow: true, allowNewFile: true))!;
      expect(created['status'], 'published');
      expect(remote.createdProfiles, 1);
      expect(
        jsonDecode(repo.documents['result/$user']!)['fileId'],
        isNot(oldFile),
      );
    });

    test('a client without a published link gets its first file', () async {
      final (repo, remote, _) = await moved();
      repo.documents.remove('result/$user');
      expect((await publish(repo, remote))['status'], 'published');
      expect(remote.createdProfiles, 1);
    });

    test('rebinding the previous file keeps its ID and link', () async {
      final (repo, remote, oldFile) = await moved();
      final priorUrl = jsonDecode(repo.documents['result/$user']!)['url'];
      // The person granted access to the old file through the picker: it
      // has none of this project's properties.
      remote.blobs[oldFile] = Blob(bytes('proxies: []\n# old'), {});
      final coord = coordinator(repo, remote);
      await coord.acceptBinding(
        await coord.inspectBinding(user, PublicationTarget(oldFile)),
      );
      final queue = (await coordinator(
        repo,
        remote,
      ).publish(user, retryNow: true))!;
      expect(queue['status'], 'published');
      expect(remote.createdProfiles, 0);
      final result = jsonDecode(repo.documents['result/$user']!) as Map;
      expect(result['fileId'], oldFile);
      expect(result['url'], priorUrl);
      expect(remote.blobs[oldFile]!.content, repo.current!.bytes);
    });
  });
  test(
    'forceUpload overrides external edit and forcibly overwrites remote file',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      await publish(repo, remote);
      final oldProfileId = remote.profileId;
      final file = remote.blobs[oldProfileId]!;
      file.content = bytes('external edit on disk');
      file.version++;
      final draft2 = await draft('head-2');
      repo.current = draft2;
      // Normal publish is aborted due to readback mismatch
      expect((await publish(repo, remote))['issue'], 'readback');
      expect(remote.updatedProfiles, 0);

      // Force overwrite overcomes readback and updates the remote file
      final forced = await coordinator(
        repo,
        remote,
      ).publish(user, retryNow: true, forceUpload: true);
      expect(forced?['status'], 'published');
      expect(forced?['issue'], isNull);
      expect(remote.updatedProfiles, 1);
      expect(remote.blobs[oldProfileId]!.content, draft2.bytes);
      expect(remote.blobs[oldProfileId]!.properties['tunhubHead'], 'head-2');
    },
  );
  test(
    'broken public link stays retryable without re-uploading an already verified YAML',
    () async {
      final repo = Repository(await draft('head-1')),
          remote = Remote()..linkBroken = true;
      expect((await publish(repo, remote))['issue'], 'linkUnavailable');
      expect(repo.documents['result/$user'], isNull);
      remote.linkBroken = false;
      expect((await publish(repo, remote))['status'], 'published');
      expect(remote.createdProfiles, 1);
      expect(remote.updatedProfiles, 0);
    },
  );
  test(
    'local revision or conflict blocks effects; deleted users do not publish',
    () async {
      final repo = Repository(await draft('head-1'))..reject = true;
      final remote = Remote();
      expect((await publish(repo, remote))['issue'], 'changed');
      expect(remote.blobs.length, 1);
      repo.current = null;
      expect(await coordinator(repo, remote).publish(user), isNull);
      expect(remote.blobs.length, 1);
    },
  );
  test(
    'publish returns nextQueue with issue changed and status waiting even if queue persistence fails',
    () async {
      final repo = Repository(await draft('head-1'))
        ..reject = true
        ..failErrorQueueWrite = true;
      final remote = Remote();
      final res = await publish(repo, remote);
      expect(res['issue'], 'changed');
      expect(res['status'], 'waiting');
    },
  );
  test(
    'publish returns nextQueue with publication issue and status error even if queue persistence fails',
    () async {
      final repo = Repository(await draft('head-1'))
        ..failErrorQueueWrite = true;
      final remote = Remote()..linkBroken = true;
      final res = await publish(repo, remote);
      expect(res['issue'], 'linkUnavailable');
      expect(res['status'], 'error');
      expect(res['attempt'], 1);
    },
  );
  test(
    'fast update path skips redundant enableLink and verifyPublicLink when updating already published profile',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      final initialResult = await publish(repo, remote);
      expect(initialResult['status'], 'published');
      expect(remote.createdProfiles, 1);
      expect(remote.updatedProfiles, 0);
      expect(remote.enableLinkCalls, 1);
      expect(remote.verifyPublicLinkCalls, 1);

      final initialDoc = jsonDecode(repo.documents['result/$user']!);
      expect(initialDoc['head'], 'head-1');
      expect(initialDoc['url'], startsWith('https://drive.google.com/uc?id='));
      expect(initialDoc['permissionId'], 'anyoneWithLink');

      // Update to head-2
      repo.current = await draft('head-2');
      final updateResult = await publish(repo, remote);
      expect(updateResult['status'], 'published');
      expect(remote.createdProfiles, 1);
      expect(remote.updatedProfiles, 1);
      // Calls to enableLink and verifyPublicLink MUST NOT increase on update:
      expect(remote.enableLinkCalls, 1);
      expect(remote.verifyPublicLinkCalls, 1);

      final updatedDoc = jsonDecode(repo.documents['result/$user']!);
      expect(updatedDoc['head'], 'head-2');
      expect(updatedDoc['fileId'], initialDoc['fileId']);
      expect(updatedDoc['url'], initialDoc['url']);
      expect(updatedDoc['permissionId'], initialDoc['permissionId']);
    },
  );
  test(
    'fast update path still enables and verifies link if previous publication was private or unlinked',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      // First publish with private access
      repo.documents['settings'] = canonicalJson(
        const PublicationSettings(
          accountKey: 'account',
          folderId: 'folder',
          folderName: 'Test',
          access: PublicationAccess.private,
        ).toJson(),
      );
      final privateResult = await publish(repo, remote);
      expect(privateResult['status'], 'published');
      expect(remote.enableLinkCalls, 0);
      expect(remote.verifyPublicLinkCalls, 0);

      // Now switch access to link
      repo.documents['settings'] = canonicalJson(
        const PublicationSettings(
          accountKey: 'account',
          folderId: 'folder',
          folderName: 'Test',
          access: PublicationAccess.link,
        ).toJson(),
      );
      repo.current = await draft('head-2');
      final linkResult = await publish(repo, remote);
      expect(linkResult['status'], 'published');
      expect(remote.enableLinkCalls, 1);
      expect(remote.verifyPublicLinkCalls, 1);
      final doc = jsonDecode(repo.documents['result/$user']!);
      expect(doc['permissionId'], 'anyoneWithLink');
      expect(doc['access'], 'link');
    },
  );
  test(
    'session registry cache reuses snapshot across multiple publications in same coordinator',
    () async {
      final user1 = '11111111111111111111111111111111';
      final user2 = '22222222222222222222222222222222';
      final draft1 = await draft('head-1', user: user1);
      final draft2 = await draft('head-1', user: user2);
      final repo = Repository(draft1);
      repo.drafts[user1] = draft1;
      repo.drafts[user2] = draft2;
      final remote = Remote();
      final coord = coordinator(repo, remote);

      // Initial publish sets up registry entries for both users:
      await coord.publish(user1);
      await coord.publish(user2);

      // Now create a coordinator to simulate batch update session:
      final batchCoord = coordinator(repo, remote);
      final registryDownloadsBefore = remote.registryDownloadCalls;

      repo.drafts[user1] = await draft('head-2', user: user1);
      repo.drafts[user2] = await draft('head-2', user: user2);

      final res1 = await batchCoord.publish(user1);
      expect(res1?['status'], 'published');
      final registryDownloadsAfterFirst = remote.registryDownloadCalls;
      // First user in batch downloads registry once:
      expect(registryDownloadsAfterFirst, registryDownloadsBefore + 1);

      // Second user in batch MUST reuse cached registry without downloading:
      final res2 = await batchCoord.publish(user2);
      expect(res2?['status'], 'published');
      expect(remote.registryDownloadCalls, registryDownloadsAfterFirst);
    },
  );
  test(
    '1-RTT fast update path skips redundant download after updateFile',
    () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      final coord = coordinator(repo, remote);
      final initialResult = await coord.publish(user);
      expect(initialResult?['status'], 'published');

      final profileDownloadsBeforeUpdate = remote.profileDownloadCalls;

      // Update to head-2 using the same coordinator
      repo.current = await draft('head-2');
      final updateResult = await coord.publish(user);
      expect(updateResult?['status'], 'published');
      expect(remote.updatedProfiles, 1);

      // Profile is NOT downloaded at all during fast update path (0 pre-download, 0 post-download):
      final profileDownloadsDuringUpdate =
          remote.profileDownloadCalls - profileDownloadsBeforeUpdate;
      expect(profileDownloadsDuringUpdate, 0);
    },
  );
  test(
    'stale registry cache is invalidated when remote registry ETag changes (Audit #36)',
    () async {
      final user1 = '11111111111111111111111111111111';
      final user2 = '22222222222222222222222222222222';
      final user3 = '33333333333333333333333333333333';
      final draft1 = await draft('head-1', user: user1);
      final draft2 = await draft('head-1', user: user2);
      final draft3 = await draft('head-1', user: user3);
      final repo = Repository(draft1);
      repo.drafts[user1] = draft1;
      repo.drafts[user2] = draft2;
      repo.drafts[user3] = draft3;
      final remote = Remote();
      final coord = coordinator(repo, remote);

      // Publish user1 with coordinator:
      final res1 = await coord.publish(user1);
      expect(res1?['status'], 'published');
      final downloadsAfter1 = remote.registryDownloadCalls;

      // Simulate a concurrent update on Drive from another coordinator/admin:
      final otherCoord = coordinator(repo, remote);
      final res2 = await otherCoord.publish(user2);
      expect(res2?['status'], 'published');
      final downloadsAfter2 = remote.registryDownloadCalls;
      expect(downloadsAfter2, greaterThan(downloadsAfter1));

      // Now original coord publishes user3:
      // Since otherCoord modified registry.json on Drive (new ETag),
      // coord must detect that cached ETag is stale, re-download the registry,
      // and NOT overwrite user2:
      final res3 = await coord.publish(user3);
      expect(res3?['status'], 'published');
      expect(remote.registryDownloadCalls, greaterThan(downloadsAfter2));

      // Verify that all 3 users exist in the final registry:
      final registryFile = remote.blobs.values.firstWhere(
        (b) => b.properties['tunhubUser'] == 'registry',
      );
      final registryJson = jsonDecode(utf8.decode(registryFile.content)) as Map;
      final usersMap = registryJson['users'] as Map;
      expect(usersMap.containsKey(user1), isTrue);
      expect(usersMap.containsKey(user2), isTrue);
      expect(usersMap.containsKey(user3), isTrue);
    },
  );

  group('sync baseline', () {
    const deviceA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        deviceB = 'dddddddddddddddddddddddddddddddd';
    Future<SyncedRepository> device(
      String head,
      String device, {
      String snapshot = 'snap:5',
      bool clean = true,
    }) async => SyncedRepository(
      await draft(head, device: device),
      snapshot: snapshot,
      clean: clean,
    );
    String? tag(Remote remote) =>
        remote.blobs[remote.profileId]!.properties['tunhubBase'];

    test('a device behind the sync does not replace a profile compiled from '
        'a later version; an explicit overwrite does', () async {
      final remote = Remote();
      final newer = await device('new', deviceB, snapshot: 'snap:6');
      expect((await publish(newer, remote))['status'], 'published');
      expect(tag(remote), 'snap:6');
      final stale = await device('old', deviceA);
      remote
        ..checksums = true
        ..calls.clear();
      final queue = await publish(stale, remote);
      expect(queue['status'], 'error');
      expect(queue['issue'], 'conflict');
      // Retrying cannot help: one read of the profile, no write.
      expect(remote.calls.where((c) => c.endsWith(':profile')), [
        'getFile:profile',
      ]);
      expect(remote.blobs[remote.profileId]!.content, newer.current!.bytes);
      expect(stale.documents['result/$user'], isNull);
      final forced = await coordinator(
        stale,
        remote,
      ).publish(user, retryNow: true, forceUpload: true);
      expect(forced?['status'], 'published');
      expect(remote.blobs[remote.profileId]!.content, stale.current!.bytes);
      expect(tag(remote), 'snap:5');
    });
    test('the same content is not a conflict at any version', () async {
      final remote = Remote();
      const content = 'proxies: []\n# same\n';
      final newer = SyncedRepository(
        await draft('new', device: deviceB, content: content),
        snapshot: 'snap:6',
      );
      expect((await publish(newer, remote))['status'], 'published');
      final stale = SyncedRepository(
        await draft('old', device: deviceA, content: content),
      );
      expect((await publish(stale, remote))['status'], 'published');
      expect(remote.updatedProfiles, 0);
    });
    test('a later version replaces an earlier one, and the same version is '
        'last writer wins', () async {
      final remote = Remote();
      expect(
        (await publish(await device('one', deviceA), remote))['status'],
        'published',
      );
      final same = await device('two', deviceB);
      expect((await publish(same, remote))['status'], 'published');
      expect(remote.blobs[remote.profileId]!.content, same.current!.bytes);
      final later = await device('three', deviceA, snapshot: 'snap:7');
      expect((await publish(later, remote))['status'], 'published');
      expect(remote.blobs[remote.profileId]!.content, later.current!.bytes);
      expect(tag(remote), 'snap:7');
    });
    test('edits not uploaded yet are newer than an unchanged copy of the same '
        'version, until that device uploads them', () async {
      final remote = Remote();
      final edited = await device('edit', deviceB, clean: false);
      expect((await publish(edited, remote))['status'], 'published');
      expect(tag(remote), 'snap:5+');
      // A device with the same version and no edits keeps its hands off.
      final unchanged = await device('base', deviceA);
      expect((await publish(unchanged, remote))['issue'], 'conflict');
      // Another device with its own unsent edits: concurrent, the sync
      // divergence decides; the publication does not block it.
      final concurrent = await device('other', deviceA, clean: false);
      expect((await publish(concurrent, remote))['status'], 'published');
      // After the edits are uploaded the next version replaces the tag.
      final uploaded = await device('edit-2', deviceB, snapshot: 'snap:6');
      expect((await publish(uploaded, remote))['status'], 'published');
      expect(tag(remote), 'snap:6');
    });
    test('a device that dropped its own unsent edits replaces them', () async {
      final remote = Remote();
      final edited = await device('edit', deviceB, clean: false);
      expect((await publish(edited, remote))['status'], 'published');
      // The user kept the cloud version: same version, nothing unsent.
      final dropped = await device('cloud', deviceB);
      expect((await publish(dropped, remote))['status'], 'published');
      expect(tag(remote), 'snap:5');
    });
    test('files without a readable tag, from another snapshot file or from a '
        'device without sync are replaced as before', () async {
      final remote = Remote();
      final plain = Repository(await draft('one', device: deviceB));
      expect((await publish(plain, remote))['status'], 'published');
      expect(tag(remote), isNull);
      final synced = await device('two', deviceA);
      expect((await publish(synced, remote))['status'], 'published');
      for (final foreign in ['other:9', 'garbage', 'none', 'snap:x']) {
        remote.blobs[remote.profileId]!.properties['tunhubBase'] = foreign;
        final next = await device('$foreign-next', deviceA);
        expect((await publish(next, remote))['status'], 'published');
      }
      // An unbound device overwrites and clears the tag it cannot vouch for.
      final unbound = Repository(await draft('unbound', device: deviceB));
      remote.blobs[remote.profileId]!.properties['tunhubBase'] = 'snap:9';
      expect(
        (await coordinator(
          unbound,
          remote,
        ).publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(tag(remote), 'none');
    });
    test('a stalled writer from an earlier version cannot overwrite a newer '
        'profile even with force', () async {
      final remote = Remote();
      final old = await device('one', deviceA);
      expect((await publish(old, remote))['status'], 'published');
      old.current = await draft('two', device: deviceA);
      final newer = await device('three', deviceB, snapshot: 'snap:6');
      remote.pauseContent = utf8.decode(old.current!.bytes);
      final stale = publish(old, remote);
      await remote.paused.future;
      expect((await publish(newer, remote))['status'], 'published');
      remote.release.complete();
      expect((await stale)['issue'], 'conflict');
      expect(remote.blobs[remote.profileId]!.content, newer.current!.bytes);
    });
    test('a profile changed after the baseline was read is read again with '
        'it', () async {
      final remote = Remote();
      final repo = await device('one', deviceA);
      final coord = coordinator(repo, remote);
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(repo.baselineReads, 1);
      repo
        ..current = await draft('two', device: deviceA)
        ..snapshot = 'snap:6';
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(repo.baselineReads, 2);
      expect(tag(remote), 'snap:6');
      // An unchanged profile reuses it.
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(repo.baselineReads, 2);
    });
    test('a new profile is created with its tag', () async {
      final remote = Remote();
      final repo = await device('one', deviceA, clean: false);
      expect((await publish(repo, remote))['status'], 'published');
      expect(tag(remote), 'snap:5+');
      expect(remote.updatedProfiles, 0);
    });
    test('baseline order', () {
      PublicationBaseline at(String snapshot, {bool clean = true}) =>
          PublicationBaseline(snapshot: snapshot, clean: clean, profiles: {});
      bool behind(PublicationBaseline b, String? remote, {bool own = false}) =>
          b.behind(remote, ownWrite: own);
      expect(behind(at('s:5'), 's:6'), isTrue);
      expect(behind(at('s:5', clean: false), 's:6'), isTrue);
      expect(behind(at('s:5'), 's:6+'), isTrue);
      expect(behind(at('s:10'), 's:9'), isFalse);
      expect(behind(at('s:5'), 's:5'), isFalse);
      expect(behind(at('s:5'), 's:5+'), isTrue);
      expect(behind(at('s:5'), 's:5+', own: true), isFalse);
      expect(behind(at('s:5', clean: false), 's:5+'), isFalse);
      expect(behind(at('s:5', clean: false), 's:5'), isFalse);
      expect(
        behind(at('s:99999999999999999999'), 's:100000000000000000000'),
        isTrue,
      );
      for (final other in [null, '', 'none', 't:6', 's:', 's:6a', 's:-1']) {
        expect(behind(at('s:5'), other), isFalse, reason: other);
      }
    });
  });

  group('round trips', () {
    const user2 = '22222222222222222222222222222222';
    Future<(Repository, Remote, PublicationCoordinator)> warm({
      PublicationAccess access = PublicationAccess.link,
    }) async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      repo.documents['settings'] = canonicalJson(
        PublicationSettings(
          accountKey: 'account',
          folderId: 'folder',
          folderName: 'Test',
          access: access,
        ).toJson(),
      );
      final coord = coordinator(repo, remote);
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      remote.calls.clear();
      return (repo, remote, coord);
    }

    test('unchanged profile with force reads the profile only: the registry '
        'entry is already known to this coordinator', () async {
      final (_, remote, coord) = await warm();
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, ['getFile:profile']);
    });
    test('a new coordinator checks the registry once', () async {
      final (repo, remote, _) = await warm();
      final coord = coordinator(repo, remote);
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, [
        'getFile:folder',
        'getFile:registry',
        'download:registry',
        'getFile:registry',
        'getFile:profile',
      ]);
      remote.calls.clear();
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, ['getFile:profile']);
    });
    test('a later run checks the kept registry by its ETag alongside the '
        'folder read', () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      final cache = PublicationRegistryCache();
      PublicationCoordinator run() => PublicationCoordinator(
        repository: repo,
        remote: remote,
        registryCache: cache,
        jitter: (_) => 0,
      );
      expect(
        (await run().publish(user, retryNow: true))?['status'],
        'published',
      );
      remote
        ..calls.clear()
        ..latency = const Duration(milliseconds: 2);
      expect(
        (await run().publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, [
        'getFile:folder',
        'getFile:registry',
        'getFile:profile',
      ]);
      expect(remote.maxInFlight, 2);
      // A registry changed elsewhere is downloaded and hash-checked again.
      remote.blobs.values
          .singleWhere((b) => b.properties['tunhubUser'] == 'registry')
          .version++;
      remote.calls.clear();
      expect(
        (await run().publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, [
        'getFile:folder',
        'getFile:registry',
        'download:registry',
        'getFile:registry',
        'getFile:profile',
      ]);
    });
    test('a kept registry of another folder is not used', () async {
      final repo = Repository(await draft('head-1')), remote = Remote();
      final cache = PublicationRegistryCache();
      expect(
        (await PublicationCoordinator(
          repository: repo,
          remote: remote,
          registryCache: cache,
        ).publish(user, retryNow: true))?['status'],
        'published',
      );
      final other = Repository(await draft('head-1'));
      other.documents['settings'] = canonicalJson(
        const PublicationSettings(
          accountKey: 'account',
          folderId: 'folder-2',
          folderName: 'Other',
          access: PublicationAccess.link,
        ).toJson(),
      );
      remote.blobs['folder-2'] = Blob(bytes(''), {}, folder: true);
      remote.calls.clear();
      expect(
        (await PublicationCoordinator(
          repository: other,
          remote: remote,
          registryCache: cache,
        ).publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls.take(2), ['getFile:folder', 'generateFileId']);
    });
    test('changed existing profile adds only the conditional write', () async {
      final (repo, remote, coord) = await warm();
      repo.current = await draft('head-2');
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, ['getFile:profile', 'updateFile:profile']);
    });
    test('a changed profile whose etag this device did not record is written '
        'without a download when Drive reports the content hash', () async {
      final (repo, remote, coord) = await warm(
        access: PublicationAccess.private,
      );
      remote
        ..checksums = true
        ..latency = const Duration(milliseconds: 2);
      // Another device wrote the current version.
      final result = jsonDecode(repo.documents['result/$user']!) as Map;
      repo.documents['result/$user'] = canonicalJson({
        ...result,
        'etag': '"stale"',
      });
      repo.current = await draft('head-2');
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, [
        'checkPrivate',
        'getFile:profile',
        'updateFile:profile',
      ]);
      // The permission check and the metadata read are one round trip.
      expect(remote.maxInFlight, 2);
      expect(remote.blobs[remote.profileId]!.content, repo.current!.bytes);
    });
    test(
      'Drive\'s content hash finds an external edit without a download',
      () async {
        final (repo, remote, coord) = await warm();
        remote.checksums = true;
        final file = remote.blobs[remote.profileId]!;
        file.content = bytes('external edit');
        file.version++;
        repo.current = await draft('head-2');
        expect(
          (await coord.publish(user, retryNow: true))?['issue'],
          'readback',
        );
        expect(remote.calls, ['getFile:profile']);
        expect(remote.updatedProfiles, 0);
      },
    );
    test('an unchanged profile confirmed by Drive\'s content hash is not '
        'downloaded or written', () async {
      final (repo, remote, coord) = await warm();
      remote.checksums = true;
      final result = jsonDecode(repo.documents['result/$user']!) as Map;
      repo.documents['result/$user'] = canonicalJson({
        ...result,
        'etag': '"stale"',
      });
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, ['getFile:profile']);
    });
    test('first publication with a link reads the created file back once and '
        'verifies the public bytes', () async {
      final (repo, remote, coord) = await warm();
      repo.drafts[user2] = await draft('head-1', user: user2);
      expect(
        (await coord.publish(user2, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, [
        'getFile:registry',
        'generateFileId',
        'updateFile:registry',
        'getFile:missing',
        'createYaml',
        'getFile:registry',
        'updateFile:registry',
        'enableLink',
        'getFile:profile',
        'verifyPublicLink',
      ]);
      expect(remote.profileDownloadCalls, 0);
    });
    test('first private publication downloads the created file while the '
        'permissions are checked', () async {
      final (repo, remote, coord) = await warm(
        access: PublicationAccess.private,
      );
      remote.latency = const Duration(milliseconds: 2);
      repo.drafts[user2] = await draft('head-1', user: user2);
      expect(
        (await coord.publish(user2, retryNow: true))?['status'],
        'published',
      );
      expect(remote.calls, [
        'getFile:registry',
        'generateFileId',
        'updateFile:registry',
        'getFile:missing',
        'createYaml',
        'checkPrivate',
        'download:profile',
        'getFile:profile',
        'getFile:registry',
        'updateFile:registry',
      ]);
      expect(remote.maxInFlight, 2);
    });
    test('a publicly shared file still fails the private policy', () async {
      final (_, remote, coord) = await warm(access: PublicationAccess.private);
      remote.shared.add(remote.profileId);
      expect((await coord.publish(user, retryNow: true))?['issue'], 'conflict');
      expect(remote.calls.where((c) => c.startsWith('update')), isEmpty);
    });
    test('parallel workers share one registry read', () async {
      final users = [for (var i = 1; i <= 4; i++) '$i' * 32];
      final repo = Repository(null), remote = Remote();
      for (final id in users) {
        repo.drafts[id] = await draft('head-1', user: id);
      }
      final coord = coordinator(repo, remote);
      for (final id in users) {
        expect(
          (await coord.publish(id, retryNow: true))?['status'],
          'published',
        );
      }
      remote
        ..calls.clear()
        ..latency = const Duration(milliseconds: 5);
      final results = await Future.wait([
        for (final id in users) coord.publish(id, retryNow: true),
      ]);
      expect(results.map((r) => r?['status']), everyElement('published'));
      expect(remote.calls.where((c) => c == 'getFile:registry'), isEmpty);
      expect(remote.calls.where((c) => c == 'getFile:profile'), hasLength(4));
      expect(remote.calls, hasLength(4));
      // A new batch reads the registry once for all of its workers.
      remote.calls.clear();
      final next = coordinator(repo, remote);
      await Future.wait([
        for (final id in users) next.publish(id, retryNow: true),
      ]);
      expect(remote.calls.where((c) => c == 'download:registry'), hasLength(1));
      expect(remote.calls.where((c) => c == 'getFile:profile'), hasLength(4));
    });
    test('parallel first publications keep every reservation', () async {
      final users = [for (var i = 1; i <= 4; i++) '$i' * 32];
      final repo = Repository(null), remote = Remote();
      for (final id in users) {
        repo.drafts[id] = await draft('head-1', user: id);
      }
      final coord = coordinator(repo, remote);
      remote.latency = const Duration(milliseconds: 2);
      final results = await Future.wait([
        for (final id in users) coord.publish(id, retryNow: true),
      ]);
      expect(results.map((r) => r?['status']), everyElement('published'));
      final registry = remote.blobs.values.singleWhere(
        (b) => b.properties['tunhubUser'] == 'registry',
      );
      final entries =
          (jsonDecode(utf8.decode(registry.content)) as Map)['users'] as Map;
      expect(entries.keys, unorderedEquals(users));
      expect(entries.values.map((e) => e['created']), everyElement(true));
      expect(remote.createdProfiles, 4);
    });
    test('a registry write response that does not match the bytes sent is '
        'read back in full', () async {
      final repo = Repository(await draft('head-1')),
          remote = UntrustedWriteRemote();
      final coord = coordinator(repo, remote);
      expect(
        (await coord.publish(user, retryNow: true))?['status'],
        'published',
      );
      remote.calls.clear();
      repo.drafts[user2] = await draft('head-1', user: user2);
      expect(
        (await coord.publish(user2, retryNow: true))?['status'],
        'published',
      );
      final afterWrite = remote.calls.indexOf('updateFile:registry');
      expect(remote.calls.sublist(afterWrite + 1, afterWrite + 4), [
        'getFile:registry',
        'download:registry',
        'getFile:registry',
      ]);
    });
  });
}

/// Returns the written registry with a hash that is not of the bytes sent.
class UntrustedWriteRemote extends Remote {
  @override
  Future<PublicationFile> updateFile(
    PublicationFile expected,
    Uint8List data, {
    required Map<String, String> properties,
  }) async {
    final written = await super.updateFile(
      expected,
      data,
      properties: properties,
    );
    if (written.properties['tunhubUser'] != 'registry') return written;
    return PublicationFile(
      id: written.id,
      name: written.name,
      mimeType: written.mimeType,
      version: written.version,
      etag: written.etag,
      editable: written.editable,
      properties: {...written.properties, 'tunhubHash': 'unrelated'},
      downloadUrl: written.downloadUrl,
    );
  }
}
