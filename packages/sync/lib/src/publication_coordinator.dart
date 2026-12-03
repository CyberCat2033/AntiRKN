import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:cryptography/cryptography.dart';

part 'publication_binding.dart';

/// The last registry read of a publication folder, kept by the caller across
/// coordinators (publication runs). It is never trusted as is: the next run
/// compares its ETag with one metadata read, and a changed ETag still gets a
/// full hash-checked snapshot. It only saves downloading an unchanged
/// registry again.
final class PublicationRegistryCache {
  ({
    String accountKey,
    String folderId,
    String workspaceId,
    PublicationFile file,
    Map<String, dynamic> value,
  })?
  _entry;

  (PublicationFile, Map<String, dynamic>)? _read(
    String accountKey,
    String folderId,
    String workspaceId,
  ) => switch (_entry) {
    final e?
        when e.accountKey == accountKey &&
            e.folderId == folderId &&
            e.workspaceId == workspaceId =>
      (e.file, e.value),
    _ => null,
  };

  void _store(
    (String, String, String) scope,
    (PublicationFile, Map<String, dynamic>) registry,
  ) => _entry = (
    accountKey: scope.$1,
    folderId: scope.$2,
    workspaceId: scope.$3,
    file: registry.$1,
    value: registry.$2,
  );

  void clear() => _entry = null;
}

/// Coordinates one agreed Drive folder. Conditional writes serialize registry
/// allocation and profile updates; local clocks never grant ownership.
final class PublicationCoordinator {
  PublicationCoordinator({
    required this.repository,
    required this.remote,
    this.eligible,
    this.workspaceId,
    this.registryCache,
    DateTime Function()? now,
    int Function(int)? jitter,
  }) : now = now ?? DateTime.now,
       jitter = jitter ?? Random.secure().nextInt;
  final PublicationRepository repository;
  final PublicationRemoteStore remote;
  final Future<bool> Function(PublicationDraft)? eligible;
  final String? workspaceId;

  /// Optional registry read of an earlier run ([PublicationRegistryCache]).
  final PublicationRegistryCache? registryCache;
  final DateTime Function() now;
  final int Function(int) jitter;
  String? _cachedRegistryId;
  Future<String>? _registryFuture;
  (PublicationFile, Map<String, dynamic>)? _cachedRegistry;
  (int, Future<(PublicationFile, Map<String, dynamic>)>)? _registrySnapshot;

  /// Account, folder and publication workspace of the resolved registry:
  /// the key of [registryCache].
  (String, String, String)? _registryScope;

  /// Counts registry states confirmed by Drive (an ETag check, a snapshot or
  /// a write response); [_checkedGeneration] is the generation of the last.
  int _registryChecks = 0;
  int _checkedGeneration = -1;

  /// Bumped by every registry write of this coordinator. A read started
  /// before a write is neither shared with later readers nor cached.
  int _registryGeneration = 0;
  Future<void> _registryLock = Future.value();

  Future<T> _lockRegistry<T>(Future<T> Function() action) {
    final next = _registryLock.then((_) => action());
    _registryLock = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return next;
  }

  /// Concurrent readers share one request. A matching ETag validates the
  /// cached registry; a changed one gets a full hash-checked snapshot.
  Future<(PublicationFile, Map<String, dynamic>)> _fetchRegistry(
    String registryId,
    String workspaceId,
  ) {
    final generation = _registryGeneration;
    if (_registrySnapshot case (final g, final pending) when g == generation) {
      return pending;
    }
    late final Future<(PublicationFile, Map<String, dynamic>)> future;
    future =
        () async {
          final cached = _cachedRegistry;
          PublicationFile? current;
          if (cached != null && cached.$1.id == registryId) {
            current = await remote.getFile(registryId);
            if (current.etag == cached.$1.etag) {
              if (generation == _registryGeneration) _confirmed(cached);
              return cached;
            }
          }
          final snapshot = await _snapshot(registryId, file: current);
          final result = (
            snapshot.$1,
            _decodeRegistry(snapshot.$2, workspaceId),
          );
          if (generation == _registryGeneration) _confirmed(result);
          return result;
        }().whenComplete(() {
          if (identical(_registrySnapshot?.$2, future)) {
            _registrySnapshot = null;
          }
        });
    _registrySnapshot = (generation, future);
    return future;
  }

  Future<PublicationBaseline?>? _baseline;

  /// The baseline [draft] was compiled at, read once per coordinator. A
  /// profile changed since is read again together with a new baseline.
  Future<PublicationBaseline?> _baselineFor(PublicationDraft draft) async {
    if (repository case final PublicationBaselineReader reader) {
      return _readBaseline(reader, draft);
    }
    return null;
  }

  Future<PublicationBaseline?> _readBaseline(
    PublicationBaselineReader reader,
    PublicationDraft draft,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final pending = _baseline ??= reader.readPublicationBaseline();
      final baseline = await pending;
      if (baseline == null) return null;
      if (baseline.profiles[draft.userId] == draft.hash) return baseline;
      if (identical(_baseline, pending)) _baseline = null;
    }
    throw const SyncMergeFailure(SyncMergeIssue.changed);
  }

  void _invalidateRegistryCache() {
    _registryGeneration++;
    _cachedRegistry = null;
  }

  /// [registry] is the state Drive holds now: cached for this coordinator
  /// and, once the registry is resolved, for later runs ([registryCache]).
  void _confirmed((PublicationFile, Map<String, dynamic>) registry) {
    _cachedRegistry = registry;
    _registryChecks++;
    _checkedGeneration = _registryGeneration;
    if (_registryScope case final scope?
        when registry.$1.id == _cachedRegistryId) {
      registryCache?._store(scope, registry);
    }
  }

  /// The registry as Drive confirmed it after [checks] was taken, when no
  /// write of this coordinator happened since: a read made moments ago in
  /// the same publication is not repeated before its first write.
  (PublicationFile, Map<String, dynamic>)? _freshRegistry(
    String registryId,
    int checks,
  ) => switch (_cachedRegistry) {
    final cached?
        when cached.$1.id == registryId &&
            _registryChecks != checks &&
            _checkedGeneration == _registryGeneration =>
      cached,
    _ => null,
  };

  /// Writes [next] over [expected] with If-Match. The write response is the
  /// server state: its ETag and the hash of the bytes sent become the cached
  /// snapshot, so the next read only compares ETags. Anything else is read
  /// back with a full hash-checked snapshot.
  Future<void> _writeRegistry(
    PublicationFile expected,
    Map<String, dynamic> next,
    String workspaceId,
  ) async {
    final data = _bytes(next);
    _invalidateRegistryCache();
    final written = await remote.updateFile(
      expected,
      data,
      properties: const {},
    );
    _invalidateRegistryCache();
    if (written.id == expected.id &&
        written.etag.isNotEmpty &&
        written.etag != expected.etag &&
        written.binary &&
        !written.trashed &&
        written.properties['tunhubHash'] == await _hash(data)) {
      _confirmed((written, next));
      return;
    }
    final snapshot = await _snapshot(expected.id);
    _confirmed((snapshot.$1, _decodeRegistry(snapshot.$2, workspaceId)));
  }

  /// Publishes [userId]'s current draft. [retryNow] runs before the stored
  /// `retryAt` and checks an already published draft again. This is the only
  /// place that decides when a failed publication is due again: an explicit
  /// retry passes [retryNow], the background queue does not.
  ///
  /// A newer remote profile is told by its sync version (`tunhubBase`), not
  /// by its journal head: heads are per device and start anew after a pull
  /// or restore, so they say nothing across devices.
  ///
  /// A client with a published link never gets a new file silently: when
  /// its file is not in the registry or is gone, the publication fails with
  /// [PublicationIssue.relink]. [allowNewFile] is the person's explicit
  /// choice of a new link.
  Future<Map<String, dynamic>?> publish(
    String userId, {
    bool retryNow = false,
    bool forceUpload = false,
    bool allowNewFile = false,
    SyncCancellation? cancellation,
  }) async {
    final cancel = cancellation ?? SyncCancellation();
    final settingsSource = await repository.readPublicationDocument('settings');
    if (settingsSource == null) return null;
    final settings = PublicationSettings.fromJson(
      jsonDecode(settingsSource) as Map<String, dynamic>,
    );
    if (!settings.enabled || !settings.folderReady) return null;
    if (settings.accountKey != remote.accountKey) {
      throw const PublicationFailure(PublicationIssue.accountChanged);
    }
    final draft = await repository.readPublicationDraft(userId);
    if (draft == null || eligible != null && !await eligible!(draft)) {
      return null;
    }
    var queueSource = await repository.readPublicationQueue(userId);
    var queue = queueSource == null
        ? <String, dynamic>{}
        : jsonDecode(queueSource) as Map<String, dynamic>;
    final same = queue['head'] == draft.headId;
    if (!retryNow &&
        same &&
        queue['status'] == 'published' &&
        queue['hash'] == draft.hash) {
      return queue;
    }
    if (!retryNow &&
        same &&
        (queue['retryAt'] as int? ?? 0) > now().millisecondsSinceEpoch) {
      return queue;
    }
    Future<void> saveQueue(Map<String, dynamic> next) async {
      final source = canonicalJson(next);
      await repository.writePublicationQueue(
        userId,
        source,
        expectedSource: queueSource,
      );
      queueSource = source;
      queue = next;
    }

    final intentSource = await repository.readPublicationDocument(
      'binding/$userId',
    );
    (String, String)? registryFence;
    Future<void> guard() async {
      cancel.check();
      if (await repository.readPublicationDocument('settings') !=
              settingsSource ||
          await repository.readPublicationDocument('binding/$userId') !=
              intentSource ||
          eligible != null && !await eligible!(draft)) {
        throw const SyncMergeFailure(SyncMergeIssue.changed);
      }
      await repository.checkPublicationDraft(draft);
      if (registryFence case final fence?) {
        // A matching ETag validates the cached registry without downloading
        // it again. A changed ETag still gets a full hash-checked snapshot.
        final (_, value) = await _fetchRegistry(fence.$1, draft.workspaceId);
        if (canonicalJson((value['users'] as Map)[userId]) != fence.$2) {
          throw const PublicationFailure(PublicationIssue.conflict);
        }
      }
      cancel.check();
    }

    try {
      await saveQueue({
        ...queue,
        'version': 1,
        'head': draft.headId,
        'hash': draft.hash,
        'status': 'waiting',
        'attempt': same ? queue['attempt'] ?? 0 : 0,
        'retryAt': 0,
        'issue': null,
      });
      await guard();
      final checks = _registryChecks;
      final registryId = await _registry(settings, draft, guard);
      if (_currentIntent(intentSource, settings) case final intent?) {
        await _startBinding(
          registryId,
          draft,
          intent,
          guard,
          fresh: _freshRegistry(registryId, checks),
        );
      }
      final beforeSource = await repository.readPublicationDocument(
        'result/$userId',
      );
      final previous = beforeSource == null
          ? <String, dynamic>{}
          : jsonDecode(beforeSource) as Map<String, dynamic>;
      // A link published before (from this registry or another one) must
      // not be replaced by a new file without the person's choice.
      final keepLink = !allowNewFile && previous['fileId'] is String;
      final entry = await _reserve(
        registryId,
        draft,
        guard,
        keepLink: keepLink,
      );
      // Uncreated automatic entries change in _markCreated; bound entries are
      // already final and can be fenced for the whole publication.
      if (entry['binding'] != null) {
        registryFence = (registryId, canonicalJson(entry));
      }
      _resourceKey(entry);
      var fileId = entry['fileId'] as String;
      await saveQueue({...queue, 'fileId': fileId, 'registryId': registryId});
      final previousEtag = previous['fileId'] == fileId
          ? previous['etag'] as String?
          : null;

      final baseline = await _baselineFor(draft);
      // A newer profile written from a later sync version: retrying cannot
      // change that, only a sync (or an explicit overwrite) can.
      var superseded = false;
      PublicationFile? file;
      // A file created in this run whose bytes are not downloaded again: the
      // public link check below compares the exact published bytes instead.
      var unverifiedCreate = false;
      // Whether this run wrote the profile (create or update).
      var written = false;
      for (var attempt = 0; attempt < 4; attempt++) {
        try {
          var createdNow = false;
          // The permission check of an existing file runs alongside its
          // metadata read and is awaited before any write; its failure is
          // reported first, as when it ran alone.
          var privacy =
              settings.access == PublicationAccess.private &&
                  entry['created'] == true
              ? remote.checkPrivate(fileId)
              : null;
          privacy?.then<void>((_) {}, onError: (Object _) {});
          try {
            file = await remote.getFile(fileId);
          } on PublicationFailure catch (e) {
            if (e.issue != PublicationIssue.missing) {
              rethrow;
            }
            // Checked again for the file created below.
            privacy = null;
            if (entry['created'] == true) {
              // The published file is gone or not visible to this Google
              // project (Drive answers both with 404). A new file would
              // change the link: only the person's explicit choice resets
              // the entry to a fresh fileId.
              if (!allowNewFile) {
                throw const PublicationFailure(PublicationIssue.relink);
              }
              await guard();
              fileId = await _resetEntry(
                registryId,
                draft.workspaceId,
                draft.userId,
                fileId,
                guard,
              );
              await saveQueue({
                ...queue,
                'fileId': fileId,
                'registryId': registryId,
              });
              entry['created'] = false;
            }
            await guard();
            try {
              file = await remote.createYaml(
                fileId: fileId,
                folderId: settings.folderId,
                name: '${draft.name}.yml',
                workspaceId: draft.workspaceId,
                userId: draft.userId,
                headId: draft.headId,
                executorId: draft.deviceId,
                bytes: draft.bytes,
                base: baseline?.tag,
              );
              createdNow = true;
              written = true;
            } on PublicationFailure catch (e) {
              if (e.issue != PublicationIssue.conflict) rethrow;
            }
          }
          file ??= await remote.getFile(fileId);
          final f = file;
          if (f.properties['tunhubWorkspace'] != draft.workspaceId ||
              f.properties['tunhubUser'] != (entry['owner'] ?? draft.userId) ||
              !f.editable ||
              f.properties['tunhubDeleted'] != null ||
              !f.binary ||
              f.trashed) {
            throw const PublicationFailure(PublicationIssue.invalid);
          }
          privacy ??= settings.access == PublicationAccess.private
              ? remote.checkPrivate(fileId)
              : null;
          privacy?.then<void>((_) {}, onError: (Object _) {});
          final remoteHash = f.properties['tunhubHash'];
          final String hash;
          try {
            final head = f.properties['tunhubHead'];
            final checksum = f.checksum;
            final skipCreatedLink =
                createdNow &&
                settings.access == PublicationAccess.link &&
                f.etag.isNotEmpty &&
                head == draft.headId &&
                remoteHash == draft.hash;
            final canSkipDownload =
                forceUpload ||
                skipCreatedLink ||
                (previousEtag != null &&
                    previousEtag == f.etag &&
                    remoteHash != null);
            if (checksum != null && !forceUpload) {
              // Drive's own hash of the stored bytes: content edited outside
              // the publisher no longer matches the hash it wrote, as a
              // downloaded copy would not.
              if (checksum != remoteHash) {
                throw const PublicationFailure(PublicationIssue.readback);
              }
              hash = checksum;
            } else if (canSkipDownload) {
              hash = remoteHash ?? '';
              unverifiedCreate = skipCreatedLink;
            } else {
              final snapshot = await _snapshot(fileId, file: f);
              file = snapshot.$1;
              hash = await _hash(snapshot.$2);
            }
          } catch (_) {
            await privacy;
            rethrow;
          }
          await privacy;
          // Drive decides what is current: the content hash the publisher
          // wrote. A file whose content already matches is not written again,
          // even under another journal head (a device that pulled the
          // snapshot has new heads and no local result).
          if (forceUpload || hash != draft.hash) {
            final current = file;
            // Journal heads cannot be compared across devices; the sync
            // version can. A profile compiled from a later version (or from
            // edits on top of this one not uploaded yet) is not replaced
            // with an older one; an explicit overwrite still replaces it.
            if (!forceUpload &&
                baseline != null &&
                baseline.behind(
                  current.properties['tunhubBase'],
                  ownWrite:
                      current.properties['tunhubExecutor'] == draft.deviceId,
                )) {
              superseded = true;
              throw const PublicationFailure(PublicationIssue.conflict);
            }
            await guard();
            file = await remote.updateFile(
              current,
              draft.bytes,
              properties: {
                'tunhubHead': draft.headId,
                'tunhubExecutor': draft.deviceId,
                'tunhubHash': draft.hash,
                'tunhubBase': baseline?.tag ?? 'none',
              },
            );
            written = true;
          }
          break;
        } on PublicationFailure catch (e) {
          if (e.issue != PublicationIssue.conflict ||
              attempt == 3 ||
              superseded) {
            rethrow;
          }
          await guard();
        }
      }
      // _markCreated guards its own registry write.
      if (entry['created'] != true) {
        await _markCreated(
          registryId,
          draft.workspaceId,
          draft.userId,
          fileId,
          guard,
        );
      }
      String? permissionId = previous['fileId'] == fileId
          ? previous['permissionId'] as String?
          : null;
      String? url = previous['fileId'] == fileId
          ? previous['url'] as String?
          : null;
      if (settings.access == PublicationAccess.link) {
        if (permissionId == null || url == null || unverifiedCreate) {
          await guard();
          final link = await remote.enableLink(fileId);
          permissionId = link.id;
          // A new permission changes the file's metadata and its ETag, so
          // the file is read again. An existing one leaves the file as this
          // run read or wrote it.
          if (link.created || file?.downloadUrl == null) {
            file = await remote.getFile(fileId);
          }
          url = file!.downloadUrl;
          if (url == null) {
            throw const PublicationFailure(PublicationIssue.linkUnavailable);
          }
          await remote.verifyPublicLink(url, draft.bytes);
        }
      } else if (permissionId != null) {
        await guard();
        await remote.removeLink(fileId, permissionId);
        permissionId = null;
      }
      await guard();
      final executor = file!.properties['tunhubExecutor'] ?? draft.deviceId;
      final result = <String, dynamic>{
        'version': entry['binding'] == null ? 1 : 2,
        'binding': ?entry['binding'],
        'owner': ?entry['owner'],
        'resourceKey': ?entry['resourceKey'],
        'fileId': fileId,
        'registryId': registryId,
        'head': draft.headId,
        'hash': draft.hash,
        'executor': executor,
        'access': settings.access.name,
        'url': url,
        'permissionId': permissionId,
        'etag': file.etag,
        // When this device last wrote the profile; a check without a write
        // keeps the earlier time, a profile written elsewhere has none here.
        'publishedAt': ?(written
            ? DateTime.now().toUtc().toIso8601String()
            : previous['fileId'] == fileId && previous['hash'] == draft.hash
            ? previous['publishedAt']
            : null),
      };
      await repository.writePublicationDocument(
        'result/$userId',
        canonicalJson(result),
        expectedSource: beforeSource,
      );
      final successQueue = {
        ...queue,
        'status': 'published',
        'issue': null,
        'attempt': 0,
        'retryAt': now().millisecondsSinceEpoch + 300000,
      };
      await saveQueue(successQueue);
      return successQueue;
    } on SyncTransportFailure catch (e) {
      if (e.issue == SyncTransportIssue.cancelled) rethrow;
      rethrow;
    } on SyncMergeFailure {
      final nextQueue = {
        ...queue,
        'status': 'waiting',
        'issue': 'changed',
        'retryAt': now().millisecondsSinceEpoch + 5000,
      };
      try {
        await saveQueue(nextQueue);
      } catch (_) {}
      return nextQueue;
    } on PublicationFailure catch (e) {
      final attempt = (queue['attempt'] as int? ?? 0) + 1;
      final seconds =
          (5 * (1 << (attempt - 1).clamp(0, 6))).clamp(5, 300) + jitter(4);
      final retry = e.retryAfter != null && e.retryAfter!.inSeconds > seconds
          ? e.retryAfter!.inSeconds
          : seconds;
      final nextQueue = {
        ...queue,
        'status': 'error',
        'issue': e.issue.name,
        'attempt': attempt,
        'retryAt': now().millisecondsSinceEpoch + retry * 1000,
      };
      try {
        await saveQueue(nextQueue);
      } catch (_) {}
      return nextQueue;
    }
  }

  /// The file already published for [userId] under the publication
  /// namespace [workspaceId], found read-only: the file bound by the user or
  /// the registry entry. Null when nothing usable was published. A device
  /// without server access shows it instead of compiling a new profile.
  Future<PublicationFile?> findPublished(
    String userId,
    String workspaceId,
  ) async {
    final settingsSource = await repository.readPublicationDocument('settings');
    if (settingsSource == null) return null;
    final settings = PublicationSettings.fromJson(
      jsonDecode(settingsSource) as Map<String, dynamic>,
    );
    if (!settings.folderReady) return null;
    if (settings.accountKey != remote.accountKey) {
      throw const PublicationFailure(PublicationIssue.accountChanged);
    }
    String? fileId, owner;
    final binding = _currentIntent(
      await repository.readPublicationDocument('binding/$userId'),
      settings,
    );
    if (binding case final value?) {
      fileId = value['fileId'] as String;
      if (remote case final PublicationResourceKeys keys) {
        keys.useResourceKey(
          PublicationTarget(
            fileId,
            resourceKey: value['resourceKey'] as String?,
          ),
        );
      }
    } else {
      final folder = await remote.getFile(settings.folderId);
      final pointer = folder.properties['tunhubRegistry.$workspaceId'];
      if (pointer == null || !pointer.startsWith('ready:')) return null;
      final (_, registry) = await _fetchRegistry(
        pointer.substring('ready:'.length),
        workspaceId,
      );
      final entry = (registry['users'] as Map)[userId];
      if (entry is! Map || entry['created'] != true) return null;
      fileId = entry['fileId'] as String;
      owner = entry['owner'] as String?;
    }
    final file = await remote.getFile(fileId);
    if (file.trashed ||
        !file.binary ||
        file.properties['tunhubDeleted'] != null ||
        binding == null &&
            (file.properties['tunhubWorkspace'] != workspaceId ||
                file.properties['tunhubUser'] != (owner ?? userId))) {
      return null;
    }
    return file;
  }

  Future<String> _registry(
    PublicationSettings settings,
    PublicationDraft draft,
    Future<void> Function() guard,
  ) {
    if (_cachedRegistryId != null) return Future.value(_cachedRegistryId!);
    return _registryFuture ??= _resolveRegistry(settings, draft, guard)
        .whenComplete(() {
          _registryFuture = null;
        });
  }

  Future<String> _resolveRegistry(
    PublicationSettings settings,
    PublicationDraft draft,
    Future<void> Function() guard,
  ) async {
    if (_cachedRegistryId != null) return _cachedRegistryId!;
    final key = 'tunhubRegistry.${draft.workspaceId}';
    final scope = (remote.accountKey, settings.folderId, draft.workspaceId);
    _registryScope = scope;
    // A registry read by an earlier run is checked by its ETag alongside the
    // folder read, which still decides whether that registry is current.
    final kept = registryCache?._read(scope.$1, scope.$2, scope.$3);
    Future<PublicationFile>? keptRead;
    for (var attempt = 0; attempt < 6; attempt++) {
      final folderRead = remote.getFile(settings.folderId);
      if (attempt == 0 && kept != null) {
        keptRead = remote.getFile(kept.$1.id)
          ..then<void>((_) {}, onError: (Object _) {});
      }
      final folder = await folderRead;
      if (!folder.folder ||
          folder.trashed ||
          !folder.editable ||
          folder.shared) {
        throw const PublicationFailure(PublicationIssue.invalid);
      }
      final pointer = folder.properties[key];
      if (pointer == null) {
        final candidate = await remote.generateFileId();
        await guard();
        try {
          await remote.updateProperties(folder, {key: 'allocated:$candidate'});
        } on PublicationFailure catch (e) {
          if (e.issue != PublicationIssue.conflict) rethrow;
        }
        continue;
      }
      final parts = pointer.split(':');
      if (parts.length != 2 || !['allocated', 'ready'].contains(parts[0])) {
        throw const PublicationFailure(PublicationIssue.invalid);
      }
      final id = parts[1];
      if (parts[0] == 'ready') {
        final current = attempt == 0 && kept?.$1.id == id
            ? await keptRead
            : null;
        final (PublicationFile, Map<String, dynamic>) registry;
        if (current != null && current.etag == kept!.$1.etag) {
          registry = kept;
        } else {
          final snapshot = await _snapshot(id, file: current);
          registry = (
            snapshot.$1,
            _decodeRegistry(snapshot.$2, draft.workspaceId),
          );
        }
        _cachedRegistryId = id;
        _confirmed(registry);
        return id;
      }
      try {
        final snapshot = await _snapshot(id);
        _decodeRegistry(snapshot.$2, draft.workspaceId);
      } on PublicationFailure catch (e) {
        if (e.issue != PublicationIssue.missing) rethrow;
        await guard();
        try {
          await remote.createRegistry(
            id,
            settings.folderId,
            draft.workspaceId,
            _bytes({
              'version': 1,
              'workspaceId': draft.workspaceId,
              'users': <String, dynamic>{},
            }),
          );
        } on PublicationFailure catch (e) {
          if (e.issue != PublicationIssue.conflict) rethrow;
        }
        continue;
      }
      await guard();
      try {
        await remote.updateProperties(folder, {key: 'ready:$id'});
        _cachedRegistryId = id;
      } on PublicationFailure catch (e) {
        if (e.issue != PublicationIssue.conflict) rethrow;
      }
    }
    throw const PublicationFailure(PublicationIssue.conflict);
  }

  /// An existing final entry is only read, without the registry lock, so
  /// parallel publications share one registry read, and once per
  /// coordinator (one publication batch). Changes run under the
  /// lock and are written with If-Match.
  ///
  /// With [keepLink] the client already has a published link that this
  /// registry does not know: a new entry would mean a new file and a new
  /// link, so it fails with [PublicationIssue.relink] instead.
  Future<Map<String, dynamic>> _reserve(
    String registryId,
    PublicationDraft draft,
    Future<void> Function() guard, {
    bool keepLink = false,
  }) async {
    // A final entry already read by this coordinator is not read again: its
    // file is checked by its own properties, and a registry change for this
    // client (a reset or a binding) is found by the next batch.
    if (_cachedRegistry case (
      final file,
      final value,
    ) when file.id == registryId) {
      if ((value['users'] as Map)[draft.userId] case final Map existing
          when existing['pending'] != true) {
        return Map<String, dynamic>.from(existing);
      }
    }
    final generation = _registryGeneration;
    final read = await _fetchRegistry(registryId, draft.workspaceId);
    if ((read.$2['users'] as Map)[draft.userId] case final Map existing
        when existing['pending'] != true) {
      return Map<String, dynamic>.from(existing);
    }
    return _lockRegistry(() async {
      // The read above stays usable while no local write happened since:
      // the conditional write still rejects any remote change.
      var reuse = generation == _registryGeneration;
      String? candidate;
      for (var attempt = 0; attempt < 8; attempt++) {
        final (file, value) = reuse
            ? read
            : await _fetchRegistry(registryId, draft.workspaceId);
        reuse = false;
        final users = value['users'] as Map<String, dynamic>;
        if (users[draft.userId] case final Map existing) {
          if (existing['pending'] == true) {
            await _finishBinding(
              registryId,
              draft,
              Map<String, dynamic>.from(existing),
              guard,
            );
            _invalidateRegistryCache();
            continue;
          }
          return Map<String, dynamic>.from(existing);
        }
        if (keepLink) throw const PublicationFailure(PublicationIssue.relink);
        candidate ??= await remote.generateFileId();
        final next = {
          ...value,
          'users': {
            ...users,
            draft.userId: {'fileId': candidate, 'created': false},
          },
        };
        await guard();
        try {
          await _writeRegistry(file, next, draft.workspaceId);
          return {'fileId': candidate, 'created': false};
        } on PublicationFailure catch (e) {
          _invalidateRegistryCache();
          if (e.issue != PublicationIssue.conflict) rethrow;
        }
      }
      throw const PublicationFailure(PublicationIssue.conflict);
    });
  }

  Future<void> _markCreated(
    String registryId,
    String workspaceId,
    String userId,
    String fileId,
    Future<void> Function() guard,
  ) => _lockRegistry(() async {
    for (var attempt = 0; attempt < 6; attempt++) {
      final (file, value) = await _fetchRegistry(registryId, workspaceId);
      final users = value['users'] as Map<String, dynamic>;
      final entry = users[userId] as Map<String, dynamic>?;
      if (entry == null || entry['fileId'] != fileId) {
        _invalidateRegistryCache();
        throw const PublicationFailure(PublicationIssue.conflict);
      }
      if (entry['created'] == true) return;
      await guard();
      final nextUsers = {
        ...users,
        userId: {...entry, 'created': true},
      };
      final next = {...value, 'users': nextUsers};
      try {
        await _writeRegistry(file, next, workspaceId);
        return;
      } on PublicationFailure catch (e) {
        _invalidateRegistryCache();
        if (e.issue != PublicationIssue.conflict) rethrow;
      }
    }
    throw const PublicationFailure(PublicationIssue.conflict);
  });

  /// Resets a registry entry after the Drive file was externally deleted.
  ///
  /// Generates a fresh [fileId] and writes `{fileId: newId, created: false}`
  /// into the registry, so the next [createYaml] call can recreate the file.
  /// Returns the new [fileId].
  Future<String> _resetEntry(
    String registryId,
    String workspaceId,
    String userId,
    String oldFileId,
    Future<void> Function() guard,
  ) => _lockRegistry(() async {
    for (var attempt = 0; attempt < 6; attempt++) {
      final (file, value) = await _fetchRegistry(registryId, workspaceId);
      final users = value['users'] as Map<String, dynamic>;
      final entry = users[userId] as Map<String, dynamic>?;
      // If the registry was already updated concurrently, accept the new fileId.
      if (entry == null || entry['fileId'] != oldFileId) {
        _invalidateRegistryCache();
        throw const PublicationFailure(PublicationIssue.conflict);
      }
      final newFileId = await remote.generateFileId();
      await guard();
      final nextUsers = {
        ...users,
        userId: {'fileId': newFileId, 'created': false},
      };
      final next = {...value, 'users': nextUsers};
      try {
        await _writeRegistry(file, next, workspaceId);
        return newFileId;
      } on PublicationFailure catch (e) {
        _invalidateRegistryCache();
        if (e.issue != PublicationIssue.conflict) rethrow;
      }
    }
    throw const PublicationFailure(PublicationIssue.conflict);
  });

  /// The stored binding consent of a client, or null when there is none or
  /// it was given under another Google account or project: the settings
  /// were moved to the current one since ([PublicationSettings.accountKey]),
  /// and that consent can no longer be carried out. A new binding replaces
  /// it.
  static Map<String, dynamic>? _currentIntent(
    String? source,
    PublicationSettings settings,
  ) {
    if (source == null) return null;
    final value = jsonDecode(source) as Map<String, dynamic>;
    validatePublicationBinding(value);
    return value['accountKey'] == settings.accountKey ? value : null;
  }

  Map<String, dynamic> _decodeRegistry(Uint8List bytes, String workspaceId) {
    try {
      final value = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (![1, 2].contains(value['version']) ||
          value['workspaceId'] != workspaceId ||
          value['users'] is! Map ||
          (value['users'] as Map).length > 1000) {
        throw const FormatException();
      }
      for (final e in (value['users'] as Map).entries) {
        if (e.key is! String ||
            !RegExp(r'^[a-f0-9]{32}$').hasMatch(e.key as String) ||
            e.value is! Map ||
            e.value['fileId'] is! String ||
            e.value['created'] is! bool) {
          throw const FormatException();
        }
      }
      final ids = <String>{};
      for (final entry in (value['users'] as Map).values) {
        if (!ids.add((entry as Map)['fileId'] as String)) {
          throw const FormatException();
        }
        if (entry['pending'] == true) {
          validatePublicationBinding(
            Map<String, dynamic>.from(entry['consent'] as Map),
          );
        }
      }
      return value;
    } catch (_) {
      throw const PublicationFailure(PublicationIssue.invalid);
    }
  }

  Future<(PublicationFile, Uint8List)> _snapshot(
    String id, {
    PublicationFile? file,
  }) async {
    final before = file ?? await remote.getFile(id);
    if (before.trashed || !before.binary) {
      throw const PublicationFailure(PublicationIssue.invalid);
    }
    final bytes = await remote.download(id);
    final after = await remote.getFile(id);
    if (before.etag != after.etag) {
      throw const PublicationFailure(PublicationIssue.conflict);
    }
    if (await _hash(bytes) != after.properties['tunhubHash']) {
      throw const PublicationFailure(PublicationIssue.readback);
    }
    return (after, bytes);
  }

  static Uint8List _bytes(Map<String, dynamic> value) =>
      Uint8List.fromList(utf8.encode(canonicalJson(value)));
  static Future<String> _hash(Uint8List bytes) async => (await Sha256().hash(
    bytes,
  )).bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
}
