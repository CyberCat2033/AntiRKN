part of 'workspace_database.dart';

bool _isPublicationDocument(String id) => RegExp(
  r'^publication/(settings|binding/[a-f0-9]{32}|result/[a-f0-9]{32})$',
).hasMatch(id);

void _validatePublicationDocument(String id, String source) {
  if (!_isPublicationDocument(id) || utf8.encode(source).length > 65536) {
    throw const PublicationFailure(PublicationIssue.invalid);
  }
  final value = jsonDecode(source) as Map<String, dynamic>;
  if (id == 'publication/settings') {
    PublicationSettings.fromJson(value);
    return;
  }
  if (id.startsWith('publication/binding/')) {
    validatePublicationBinding(value);
    if (value['userId'] != id.split('/').last) {
      throw const PublicationFailure(PublicationIssue.invalid);
    }
    return;
  }
  if (![1, 2].contains(value['version']) ||
      value['version'] == 2 && value['binding'] is! String ||
      !['private', 'link'].contains(value['access']) ||
      ![
        'fileId',
        'registryId',
        'head',
        'hash',
        'executor',
      ].every((k) => value[k] is String) ||
      value['url'] != null && value['url'] is! String ||
      value['permissionId'] != null && value['permissionId'] is! String ||
      value['publishedAt'] != null &&
          (value['publishedAt'] is! String ||
              DateTime.tryParse(value['publishedAt'] as String) == null)) {
    throw const PublicationFailure(PublicationIssue.invalid);
  }
}

/// The cloud version this device last uploaded or received, whether its
/// intent still equals it, and the profile hashes, all read in one `_serial`
/// step. Null when the workspace is not bound to a cloud snapshot.
///
/// Clean is decided as the sync decides it: the change counter of the last
/// confirmed exchange, else the intent of a fresh capture (observations,
/// compiled profiles and publication results are cache). A local snapshot
/// not confirmed by the cloud counts as unsent.
Future<PublicationBaseline?> _publicationBaseline(
  WorkspaceDatabase store,
) async {
  final db = store._db;
  String? setting(String key) =>
      db.select('SELECT value FROM settings WHERE key = ?', [
            key,
          ]).firstOrNull?['value']
          as String?;
  store._journal.checkIdentity();
  final workspaceId = store._journal.identity.workspaceId;
  final fileId = setting('syncSnapshotRemoteFileId');
  final version = setting('syncSnapshotRemoteVersion');
  if (setting('syncSnapshotBound') != workspaceId ||
      fileId == null ||
      version == null ||
      !RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(fileId) ||
      !RegExp(r'^[0-9]{1,30}$').hasMatch(version)) {
    return null;
  }
  final sequence =
      db
              .select('SELECT sequence FROM sync_identity WHERE singleton=1')
              .single['sequence']
          as int;
  var clean = setting('syncSnapshotLocalSequence') == '$sequence';
  if (!clean) {
    final intent = setting('syncSnapshotIntent');
    final local = File('${store._path}.current-snapshot');
    final unsent =
        await local.exists() &&
        setting('syncSnapshotUploaded') !=
            await _snapshotDigest(await local.readAsBytes());
    if (intent != null && intent.isNotEmpty && !unsent) {
      final captured = await _captureNow(store, cloud: true);
      clean = captured.intent == intent && captured.workspaceId == workspaceId;
    }
  }
  final profiles = <String, String>{};
  if (db.select('SELECT 1 FROM documents WHERE id=?', [
    'vpn-workspace-v1',
  ]).isNotEmpty) {
    for (final entry in (await store._getVpnWorkspace()).profiles.entries) {
      if (entry.value['hash'] case final String hash) {
        profiles[entry.key] = hash;
      }
    }
  }
  return PublicationBaseline(
    snapshot: '$fileId:$version',
    clean: clean,
    profiles: profiles,
  );
}

extension WorkspacePublications on WorkspaceDatabase {
  String _publicationInputStamp() => jsonEncode(
    _db
        .select("SELECT id,revision FROM documents WHERE id='template-draft'")
        .map((r) => [r['id'], r['revision']])
        .toList(),
  );
  String _publicationId(String id) {
    if (!RegExp(
      r'^(settings|binding/[a-f0-9]{32}|queue/[a-f0-9]{32}|result/[a-f0-9]{32})$',
    ).hasMatch(id)) {
      throw const PublicationFailure(PublicationIssue.invalid);
    }
    return 'publication/$id';
  }
}
