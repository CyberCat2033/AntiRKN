part of 'workspace_database.dart';

/// The startup pull stops waiting for the network at its deadline. Once the
/// local restore has begun it always finishes: data is never half replaced.
final class _PullDeadline {
  bool _committing = false, _expired = false;
  final _expiry = Completer<bool>();
  Future<bool> get expired => _expiry.future;

  void expire() {
    if (_committing || _expired) return;
    _expired = true;
    _expiry.complete(false);
  }

  /// Called synchronously right before the restore replaces local data.
  void commit() {
    if (_expired) {
      throw const SyncTransportFailure(SyncTransportIssue.cancelled);
    }
    _committing = true;
  }
}

/// A validated cloud snapshot newer than this device's data.
typedef _ReceivedSnapshot = ({SyncRemoteFile file, _BackupSnapshot snapshot});

/// Settings of the cloud version this device last uploaded, received or
/// restored. Written together by each of them; a version is told by file ID
/// and version number, since a mere read may change the etag.
const _boundFileKey = 'syncSnapshotRemoteFileId',
    _boundVersionKey = 'syncSnapshotRemoteVersion',
    _boundEtagKey = 'syncSnapshotRemoteEtag';

Map<String, String> _boundVersionSettings(SyncRemoteFile file) => {
  _boundFileKey: file.id,
  _boundVersionKey: file.version,
  _boundEtagKey: file.etag,
};

/// Whether [a] and [b] are the same cloud version; null is none.
bool _sameVersion(SyncRemoteFile? a, SyncRemoteFile? b) =>
    a != null && b != null && a.id == b.id && a.version == b.version;

/// The cloud holds another workspace and this device holds data of its own:
/// nothing replaces it implicitly, the user chooses.
final class _OtherCloudWorkspace implements Exception {
  const _OtherCloudWorkspace(this.received);
  final _ReceivedSnapshot received;
}

/// [remote] comes from the composition root; both entries refuse one that
/// belongs to another account than [tokens].
extension WorkspaceAutomaticSync on WorkspaceDatabase {
  SyncSnapshotStore _ownedCloud(
    SyncAccessTokenProvider tokens,
    SyncSnapshotStore remote,
  ) {
    if (remote.accountKey != tokens.accountKey) {
      throw const SyncTransportFailure(SyncTransportIssue.changed);
    }
    return remote;
  }

  Future<AutoSyncSession> openAutoSync(
    SyncAccessTokenProvider tokens, {
    required SyncSnapshotStore remote,
  }) async => _SnapshotAutoSync(this, _ownedCloud(tokens, remote));

  /// Called before controllers open. An unbound or locally edited workspace is
  /// never replaced implicitly, including on the first launch of this format.
  ///
  /// With a [deadline] the result is false once it passes while the network is
  /// still in progress; the abandoned pull then never touches local data, and
  /// the next launch tries again.
  Future<bool> pullCurrentSnapshot(
    SyncAccessTokenProvider tokens, {
    required SyncSnapshotStore remote,
    Duration? deadline,
  }) async {
    final cloud = _ownedCloud(tokens, remote);
    if (deadline == null) return _pullSnapshot(cloud, null);
    final gate = _PullDeadline();
    final pull = _pullSnapshot(cloud, gate);
    final timer = Timer(deadline, gate.expire);
    try {
      return await Future.any([pull, gate.expired]);
    } finally {
      timer.cancel();
      pull.ignore();
    }
  }

  Future<bool> _pullSnapshot(
    SyncSnapshotStore cloud,
    _PullDeadline? deadline,
  ) async {
    var localState = await _snapshotLocalState();
    if (await _absorbCacheChanges(localState)) {
      localState = await _snapshotLocalState();
    }
    if (!await _snapshotReplaceable(localState) ||
        await _unsentSnapshotPending(localState)) {
      return false;
    }
    final _ReceivedSnapshot? received;
    try {
      received = await _newerCloudSnapshot(
        cloud,
        localState,
        commit: deadline?.commit,
      );
    } on _OtherCloudWorkspace {
      // Asked in the app: the launch opens local data.
      return false;
    }
    if (received == null) return false;
    await _applyCloudSnapshot(received, commit: deadline?.commit);
    return true;
  }

  /// The cloud snapshot when it differs from the version this device last
  /// uploaded or received, validated. [held] is reused instead of another
  /// download while it is still the cloud version. One metadata request when
  /// nothing changed.
  ///
  /// A new cloud version with the intent this unchanged device already holds
  /// (Drive moved the version on, or a device sent the same data again) is
  /// only remembered: replacing data with itself would reopen the whole app.
  /// [commit] runs synchronously right before that local write.
  ///
  /// Another workspace in the cloud replaces only an empty device; otherwise
  /// [_OtherCloudWorkspace] carries it for the user's choice.
  Future<_ReceivedSnapshot?> _newerCloudSnapshot(
    SyncSnapshotStore cloud,
    ({bool empty, int sequence, String workspaceId}) state, {
    _ReceivedSnapshot? held,
    void Function()? commit,
  }) async {
    ({SyncRemoteFile file, String source})? read;
    // Each round costs one more metadata request only after a download; an
    // upload racing every round leaves the version for the next exchange.
    for (var round = 0; read == null; round++) {
      if (round == 3) return null;
      final listed = await cloud.findSnapshot();
      if (listed == null || !await _cloudVersionNew(listed, state)) return null;
      if (_sameVersion(held?.file, listed)) return held;
      read = await _downloadVersion(cloud, listed);
    }
    final file = read.file;
    final snapshot = await _validateCloudSnapshot(read.source);
    if (!state.empty && snapshot.summary.workspaceId != state.workspaceId) {
      throw _OtherCloudWorkspace((file: file, snapshot: snapshot));
    }
    if (!state.empty &&
        await readSetting('syncSnapshotIntent') == snapshot.intent &&
        await _snapshotReplaceable(state)) {
      commit?.call();
      // As a restore of this version would: it is readable and answers any
      // waiting divergence. The version last, so an interrupted write is
      // simply repeated.
      await writeSettings({
        'syncSnapshotUnsupported': '',
        'syncSnapshotDivergence': '',
        ..._boundVersionSettings(file),
      });
      return null;
    }
    return (file: file, snapshot: snapshot);
  }

  /// Replaces local data of a replaceable workspace with [received]. [commit]
  /// runs synchronously right before the replacement begins.
  ///
  /// With [boundIntent] (the cloud's intent) the restored data still holds
  /// something the cloud lacks: the device stays dirty until it uploads.
  Future<void> _applyCloudSnapshot(
    _ReceivedSnapshot received, {
    void Function()? commit,
    String? boundIntent,
  }) async {
    final stamp = await _snapshotStamp();
    commit?.call();
    // Any local file left here holds no unsent edits (checked by the caller).
    // It would describe the replaced state, so it must not outlive the restore.
    final local = File('$_path.current-snapshot');
    if (await local.exists()) await local.delete();
    await _restoreCloudSnapshot(
      received.snapshot,
      stamp,
      received.file,
      boundIntent: boundIntent,
    );
  }

  /// Empty, or bound to the cloud and unchanged since the last confirmed
  /// upload or pull: the cloud snapshot may replace it without losing edits.
  Future<bool> _snapshotReplaceable(
    ({bool empty, int sequence, String workspaceId}) state,
  ) async =>
      state.empty ||
      (await readSetting('syncSnapshotBound') == state.workspaceId &&
          await readSetting('syncSnapshotLocalSequence') ==
              '${state.sequence}');

  /// A cloud snapshot this version can read. A newer format is refused
  /// without touching local data, and remembered so that this device keeps
  /// saying why until the app is updated.
  Future<_BackupSnapshot> _validateCloudSnapshot(String source) async {
    try {
      return await _validateBackupInBackground(source, cloud: true);
    } on BackupFailure catch (error) {
      if (error.issue != BackupIssue.version) rethrow;
      await writeSetting('syncSnapshotUnsupported', '1');
      throw const SyncTransportFailure(SyncTransportIssue.unsupportedVersion);
    }
  }

  /// Observations, compiled profiles and runner answers are local cache: when
  /// only they changed since the last confirmed upload or pull, the intent
  /// still equals the cloud and this device stays clean. True if absorbed.
  Future<bool> _absorbCacheChanges(
    ({bool empty, int sequence, String workspaceId}) state, {
    void Function(_CapturedSnapshot)? captured,
  }) async {
    if (state.empty ||
        await _snapshotReplaceable(state) ||
        await _unsentSnapshotPending(state) ||
        await readSetting('syncSnapshotBound') != state.workspaceId) {
      return false;
    }
    final intent = await readSetting('syncSnapshotIntent');
    if (intent == null || intent.isEmpty) return false;
    final capture = await _captureSnapshot();
    captured?.call(capture);
    if (capture.intent != intent || capture.workspaceId != state.workspaceId) {
      return false;
    }
    await writeSetting('syncSnapshotLocalSequence', '${capture.sequence}');
    return true;
  }

  /// Whether [file] is a version this device has not received or sent. An
  /// empty device holds none, unless it received exactly this version (a
  /// cloud workspace without data leaves it empty).
  Future<bool> _cloudVersionNew(
    SyncRemoteFile file,
    ({bool empty, int sequence, String workspaceId}) state,
  ) async =>
      (state.empty &&
          await readSetting('syncSnapshotBound') != state.workspaceId) ||
      await _snapshotRemoteChanged(file);

  Future<bool> _snapshotRemoteChanged(SyncRemoteFile file) async =>
      !_sameVersion(await _storedRemoteFile(), file);

  /// The cloud version recorded by the last upload, pull or restore, of
  /// whichever workspace.
  Future<SyncRemoteFile?> _storedRemoteFile() async {
    final id = await readSetting(_boundFileKey);
    final version = await readSetting(_boundVersionKey);
    if (id == null || version == null) return null;
    return SyncRemoteFile(
      id: id,
      name: syncSnapshotName,
      size: 0,
      version: version,
      etag: await readSetting(_boundEtagKey) ?? '',
    );
  }

  /// The cloud version this device last uploaded or received, if any.
  Future<SyncRemoteFile?> _snapshotBoundFile(String workspaceId) async =>
      await readSetting('syncSnapshotBound') == workspaceId
      ? _storedRemoteFile()
      : null;

  /// Downloads [file] and lists the cloud once more: a download carries no
  /// version, so its content is paired with [file] only while the cloud
  /// still holds that version. Null when a newer one was written meanwhile.
  /// The pair carries the etag listed after the download, which a read may
  /// change without changing the content.
  Future<({SyncRemoteFile file, String source})?> _downloadVersion(
    SyncSnapshotStore cloud,
    SyncRemoteFile file,
  ) async {
    final source = await _openCloudSnapshot(
      cloud,
      await cloud.readSnapshot(file.id),
    );
    final current = await cloud.findSnapshot();
    return _sameVersion(current, file)
        ? (file: current!, source: source)
        : null;
  }

  /// True while an unconfirmed local snapshot may hold edits absent from the
  /// cloud. An unconfirmed snapshot captured at the current sequence of a
  /// replaceable workspace holds none; it is discarded so it cannot block.
  Future<bool> _unsentSnapshotPending(
    ({bool empty, int sequence, String workspaceId}) state,
  ) async {
    final local = File('$_path.current-snapshot');
    if (!await local.exists()) return false;
    if (await readSetting('syncSnapshotUploaded') ==
        await _snapshotDigest(await local.readAsBytes())) {
      return false;
    }
    if (await readSetting('syncSnapshotPendingSequence') !=
            '${state.sequence}' ||
        !await _snapshotReplaceable(state)) {
      return true;
    }
    await local.delete();
    return false;
  }

  String _snapshotKeyScope(String accountKey) =>
      'sync-snapshot-key:$accountKey';

  /// The account's snapshot key, sealed with the device key and bound to the
  /// account. Null when absent, from another account or unreadable.
  Future<SecretKeyData?> _cachedSnapshotKey(String accountKey) async {
    final value = await readSetting('syncSnapshotKey');
    if (value == null || value.isEmpty) return null;
    try {
      final bytes = base64Decode(
        await _decrypt(_snapshotKeyScope(accountKey), 1, base64Decode(value)),
      );
      if (bytes.length != 32) return null;
      return SecretKeyData(bytes, overwriteWhenDestroyed: true);
    } catch (_) {
      return null;
    }
  }

  Future<void> _cacheSnapshotKey(String accountKey, List<int> key) async =>
      writeSetting(
        'syncSnapshotKey',
        base64Encode(
          await _encrypt(_snapshotKeyScope(accountKey), 1, base64Encode(key)),
        ),
      );

  /// The cached key, or the key on Drive (then cached). Null if Drive has none.
  Future<SecretKeyData?> _snapshotKey(SyncSnapshotStore remote) async {
    final cached = await _cachedSnapshotKey(remote.accountKey);
    if (cached != null) return cached;
    return _driveSnapshotKey(remote);
  }

  Future<SecretKeyData?> _driveSnapshotKey(SyncSnapshotStore remote) async {
    final key = await _SnapshotAutoSync.readKey(remote);
    if (key != null) await _cacheSnapshotKey(remote.accountKey, key.bytes);
    return key;
  }

  /// A cached key that does not open the cloud snapshot is dropped, and the
  /// key is read from Drive once more.
  Future<String> _openCloudSnapshot(
    SyncSnapshotStore remote,
    Uint8List bytes,
  ) async {
    final scope = 'cloud:${remote.accountKey}';
    final cached = await _cachedSnapshotKey(remote.accountKey);
    if (cached != null) {
      try {
        return await _SnapshotAutoSync.open(bytes, cached, scope);
      } on SyncTransportFailure catch (error) {
        if (error.issue != SyncTransportIssue.invalid) rethrow;
        await writeSetting('syncSnapshotKey', '');
      } finally {
        cached.destroy();
      }
    }
    final key = await _driveSnapshotKey(remote);
    if (key == null) {
      throw const SyncTransportFailure(SyncTransportIssue.invalid);
    }
    try {
      return await _SnapshotAutoSync.open(bytes, key, scope);
    } finally {
      key.destroy();
    }
  }
}

String _hexBytes(List<int> bytes) =>
    bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();

Future<String> _snapshotDigest(Uint8List bytes) async =>
    _hexBytes((await Sha256().hash(bytes)).bytes);

/// A local snapshot is written atomically before any network request. A failed
/// upload leaves its encrypted bytes and an unmatched receipt for a retry.
final class _SnapshotAutoSync implements AutoSyncSession {
  _SnapshotAutoSync(this.store, this.remote);
  final WorkspaceDatabase store;
  final SyncSnapshotStore remote;
  bool _closed = false, _running = false;

  /// Downloaded while an editor was open; applied without another download.
  _ReceivedSnapshot? _held;
  static const _magic = [65, 110, 116, 105, 82, 75, 78, 83, 1];
  File get _local => File('${store._path}.current-snapshot');
  String get _scope => 'cloud:${remote.accountKey}';

  static Future<Uint8List> seal(
    String source,
    SecretKey key,
    String scope,
  ) async {
    final plain = utf8.encode(source);
    try {
      if (plain.length > maxWorkspaceBackupBytes - 37) {
        throw const SyncTransportFailure(SyncTransportIssue.limit);
      }
      final box = await AesGcm.with256bits().encrypt(
        plain,
        secretKey: key,
        aad: utf8.encode('antirkn:single-snapshot:1:$scope'),
      );
      final parts = [_magic, box.nonce, box.cipherText, box.mac.bytes];
      final sealed = Uint8List(
        parts.fold(0, (length, part) => length + part.length),
      );
      var offset = 0;
      for (final part in parts) {
        sealed.setRange(offset, offset += part.length, part);
      }
      return sealed;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  static Future<String> open(
    Uint8List bytes,
    SecretKey key,
    String scope,
  ) async {
    if (bytes.length < 37 || bytes.length > maxWorkspaceBackupBytes) {
      throw const SyncTransportFailure(SyncTransportIssue.invalid);
    }
    for (var index = 0; index < _magic.length; index++) {
      if (bytes[index] != _magic[index]) {
        throw const SyncTransportFailure(SyncTransportIssue.invalid);
      }
    }
    try {
      final plain = await AesGcm.with256bits().decrypt(
        SecretBox.fromConcatenation(
          Uint8List.sublistView(bytes, _magic.length),
          nonceLength: 12,
          macLength: 16,
          copy: false,
        ),
        secretKey: key,
        aad: utf8.encode('antirkn:single-snapshot:1:$scope'),
      );
      try {
        return utf8.decode(plain);
      } finally {
        plain.fillRange(0, plain.length, 0);
      }
    } catch (_) {
      throw const SyncTransportFailure(SyncTransportIssue.invalid);
    }
  }

  static Future<SecretKeyData?> readKey(SyncSnapshotStore remote) async {
    final bytes = await remote.readSnapshotKey();
    if (bytes == null) return null;
    if (bytes.length != 32) {
      throw const SyncTransportFailure(SyncTransportIssue.invalid);
    }
    return SecretKeyData(
      Uint8List.fromList(bytes),
      overwriteWhenDestroyed: true,
    );
  }

  /// The key for writing over [file]. Creating the snapshot asks Drive, not
  /// the cache: a key is created only together with the first snapshot.
  Future<SecretKeyData> _keyFor(SyncRemoteFile? file) async {
    if (file != null) {
      return await store._snapshotKey(remote) ??
          (throw const SyncTransportFailure(SyncTransportIssue.invalid));
    }
    final existing = await store._driveSnapshotKey(remote);
    if (existing != null) return existing;
    final raw = Uint8List.fromList(
      await (await AesGcm.with256bits().newSecretKey()).extractBytes(),
    );
    try {
      // Another device creating a key at the same time may win; all use it.
      final effective = await remote.createSnapshotKey(raw);
      if (effective.length != 32) {
        throw const SyncTransportFailure(SyncTransportIssue.invalid);
      }
      await store._cacheSnapshotKey(remote.accountKey, effective);
      return SecretKeyData(
        Uint8List.fromList(effective),
        overwriteWhenDestroyed: true,
      );
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
  }

  /// [ownWrite]: [written] is the response of this device's write (its etag
  /// is current); otherwise it was listed before a download that may have
  /// changed the etag.
  Future<AutoSyncResult> _recordUpload(
    _Outgoing out,
    SyncRemoteFile written, {
    bool ownWrite = false,
  }) async {
    // One transaction: the confirmed upload is recorded whole or not at all.
    await store.writeSettings({
      'syncSnapshotIntent': out.intent,
      'syncSnapshotUnsupported': '',
      'syncSnapshotDivergence': '',
      'syncSnapshotBound': out.workspaceId,
      ..._boundVersionSettings(written),
      // The etag of this device's own write: current until something reads
      // or writes the file again (see _upload).
      'syncSnapshotEtagWritten': ownWrite ? written.etag : '',
      'syncSnapshotLocalSequence': '${out.capturedSequence}',
      'syncSnapshotUploaded': out.digest,
    });
    return const AutoSyncResult();
  }

  /// One conditional write of [out] over [expected] (null creates).
  Future<AutoSyncResult> _writeOver(
    SyncRemoteFile? expected,
    _Outgoing out,
    SyncCancellation cancel, {
    SecretKeyData? key,
  }) async {
    key ??= await _keyFor(expected);
    try {
      final encrypted = await seal(out.source, key, _scope);
      cancel.check();
      return _recordUpload(
        out,
        await remote.writeSnapshot(expected, encrypted),
        ownWrite: true,
      );
    } finally {
      key.destroy();
    }
  }

  Future<AutoSyncResult> _upload(_Outgoing out, SyncCancellation cancel) async {
    cancel.check();
    if (out.workspaceId != (await store.readWorkspaceIdentity()).workspaceId) {
      throw const SyncTransportFailure(SyncTransportIssue.changed);
    }
    final expected = await store._snapshotBoundFile(out.workspaceId);
    // Only an etag this device's own write returned is current: one read
    // with a download changes the etag without changing the content. Over
    // such an older etag the whole body was sent, refused (412) and sent
    // again (2026-11-28: exchanges of 40-85 s); the precondition is read
    // first instead (one metadata list).
    if (expected != null &&
        expected.etag.isNotEmpty &&
        await store.readSetting('syncSnapshotEtagWritten') == expected.etag) {
      // Ordinary path: one conditional write over the version this device
      // last wrote. Anything newer in the cloud rejects it unchanged.
      final key = await store._snapshotKey(remote);
      if (key != null) {
        try {
          return await _writeOver(expected, out, cancel, key: key);
        } on SyncTransportFailure catch (error) {
          if (error.issue != SyncTransportIssue.conflict &&
              error.issue != SyncTransportIssue.notFound) {
            rethrow;
          }
        }
      }
    }
    return _reconcile(out, cancel);
  }

  /// The cloud differs from what this device last saw, or nothing is known.
  Future<AutoSyncResult> _reconcile(
    _Outgoing out,
    SyncCancellation cancel,
  ) async {
    for (var attempt = 0; ; attempt++) {
      cancel.check();
      final file = await remote.findSnapshot();
      final expected = await store._snapshotBoundFile(out.workspaceId);
      if (file != null && !_sameVersion(expected, file)) {
        // A previous upload may have succeeded while its response was lost.
        // A different remote snapshot is never overwritten implicitly.
        final read = await store._downloadVersion(remote, file);
        if (read == null) {
          // Another device wrote during the download: look once more.
          if (attempt > 0) {
            throw const SyncTransportFailure(SyncTransportIssue.conflict);
          }
          continue;
        }
        if (read.source == out.source) return _recordUpload(out, read.file);
        // A newer format says so instead of a plain conflict.
        final cloud = await store._validateCloudSnapshot(read.source);
        return _diverged(
          read.file,
          cloud,
          localSavedAt: out.createdAt,
          otherWorkspace: cloud.summary.workspaceId != out.workspaceId,
        );
      }
      try {
        return await _writeOver(file, out, cancel);
      } on SyncTransportFailure catch (error) {
        // Another device wrote in between: look at its version once more.
        if (error.issue != SyncTransportIssue.conflict || attempt > 0) {
          rethrow;
        }
      }
    }
  }

  /// Unsent edits here and a newer cloud version of the same workspace, or
  /// data of its own here and [otherWorkspace] in the cloud. Remembered so
  /// that nothing is sent until the user chooses.
  Future<AutoSyncResult> _diverged(
    SyncRemoteFile file,
    _BackupSnapshot cloud, {
    required DateTime? localSavedAt,
    bool otherWorkspace = false,
  }) async {
    final author = cloud.data['author'];
    final divergence = SyncDivergence(
      local: SyncVersionInfo(
        savedAt: localSavedAt,
        deviceName: _localDeviceName(),
      ),
      cloud: SyncVersionInfo(
        savedAt: cloud.summary.createdAt,
        deviceName: author is Map ? author['deviceName'] as String? : null,
      ),
      otherWorkspace: otherWorkspace,
    );
    await store.writeSetting(
      'syncSnapshotDivergence',
      jsonEncode({
        'fileId': file.id,
        'version': file.version,
        'local': _versionJson(divergence.local),
        'cloud': _versionJson(divergence.cloud),
        if (otherWorkspace) 'otherWorkspace': true,
      }),
    );
    return AutoSyncResult(divergence: divergence);
  }

  static Map<String, Object?> _versionJson(SyncVersionInfo value) => {
    'savedAt': value.savedAt?.toUtc().toIso8601String(),
    'deviceName': value.deviceName,
  };

  static SyncVersionInfo _versionOf(Object? value) {
    final map = value is Map ? value : const <String, Object?>{};
    final at = map['savedAt'], name = map['deviceName'];
    return SyncVersionInfo(
      savedAt: at is String ? DateTime.tryParse(at) : null,
      deviceName: name is String ? name : null,
    );
  }

  /// The divergence awaiting the user's choice, with the cloud version it
  /// was found against.
  Future<({String fileId, String version, SyncDivergence divergence})?>
  _storedDivergence() async {
    final value = await store.readSetting('syncSnapshotDivergence');
    if (value == null || value.isEmpty) return null;
    try {
      final json = jsonDecode(value) as Map;
      return (
        fileId: json['fileId'] as String,
        version: json['version'] as String,
        divergence: SyncDivergence(
          local: _versionOf(json['local']),
          cloud: _versionOf(json['cloud']),
          otherWorkspace: json['otherWorkspace'] == true,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<AutoSyncResult> exchange({
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
    bool forceRecovery = false,
    bool enter = false,
  }) => _exclusive(() => _exchange(apply, cancellation, forceRecovery, enter));

  Future<AutoSyncResult> _exchange(
    SyncApplyGate apply,
    SyncCancellation cancellation,
    bool forceRecovery,
    bool enter,
  ) async {
    // Divergent data waits for the user. Only entering the app looks whether
    // the cloud moved on meanwhile (then the versions are compared anew).
    final stored = await _storedDivergence();
    if (stored != null) {
      if (!enter) return AutoSyncResult(divergence: stored.divergence);
      cancellation.check();
      final file = await remote.findSnapshot();
      if (file != null &&
          file.id == stored.fileId &&
          file.version == stored.version) {
        return AutoSyncResult(divergence: stored.divergence);
      }
      await store.writeSetting('syncSnapshotDivergence', '');
    }
    AutoSyncResult? sent;
    if (enter && forceRecovery) {
      // A snapshot an earlier launch could not send goes first, as the same
      // bytes, so that a write whose response was lost is recognized.
      sent = await _send(cancellation, recovery: true);
      if (sent?.divergence != null) return sent!;
    }
    // Then edits made since, including ones a killed process never saved
    // to a local snapshot.
    sent = await _send(cancellation, recovery: forceRecovery && !enter) ?? sent;
    if (sent != null) return sent;
    // Nothing here is missing from the cloud. A newer format in the cloud
    // is refused until the app is updated.
    if ((await store.readSetting('syncSnapshotUnsupported') ?? '').isNotEmpty) {
      throw const SyncTransportFailure(SyncTransportIssue.unsupportedVersion);
    }
    final held = _held;
    if (!enter) {
      // A received snapshot waiting for an editor costs no request again.
      if (held != null) return _applyReceived(held, apply);
      final state = await store._snapshotLocalState();
      if (forceRecovery || !state.empty) return const AutoSyncResult();
      // An empty device signed in after launch learns the cloud has data.
      cancellation.check();
      final file = await remote.findSnapshot();
      return AutoSyncResult(
        remoteNewer: file != null && await store._cloudVersionNew(file, state),
      );
    }
    // Entering the app: a newer cloud snapshot replaces unchanged data.
    cancellation.check();
    final _ReceivedSnapshot? received;
    try {
      received = await store._newerCloudSnapshot(
        remote,
        await store._snapshotLocalState(),
        held: held,
      );
    } on _OtherCloudWorkspace catch (other) {
      // This device's data was never sent over it: when it was last saved
      // is not known here.
      _held = null;
      return _diverged(
        other.received.file,
        other.received.snapshot,
        localSavedAt: null,
        otherWorkspace: true,
      );
    }
    _held = received;
    if (received == null) {
      return const AutoSyncResult();
    }
    cancellation.check();
    return _applyReceived(received, apply);
  }

  Future<AutoSyncResult> _exclusive(
    Future<AutoSyncResult> Function() body,
  ) async {
    if (_closed || _running) {
      throw const SyncTransportFailure(SyncTransportIssue.changed);
    }
    _running = true;
    try {
      return await body();
    } finally {
      _running = false;
    }
  }

  /// Applies [received] through the owner's gate. A refused gate keeps it
  /// for the next exchange; edits made meanwhile are never replaced.
  Future<AutoSyncResult> _applyReceived(
    _ReceivedSnapshot received,
    SyncApplyGate apply,
  ) async {
    final applied = await apply(() async {
      final state = await store._snapshotLocalState();
      if (!await store._snapshotReplaceable(state) ||
          await store._unsentSnapshotPending(state)) {
        throw const SyncTransportFailure(SyncTransportIssue.changed);
      }
      await store._applyCloudSnapshot(received);
    });
    if (!applied) return const AutoSyncResult(waitingForEditor: true);
    _held = null;
    return const AutoSyncResult(received: true);
  }

  /// Uploads what the cloud is missing; null when there is nothing to send.
  /// With [recovery] only an unsent local snapshot is retried.
  Future<AutoSyncResult?> _send(
    SyncCancellation cancellation, {
    required bool recovery,
  }) async {
    var state = await store._snapshotLocalState();
    _CapturedSnapshot? fresh;
    if (!recovery &&
        await store._absorbCacheChanges(state, captured: (c) => fresh = c)) {
      state = await store._snapshotLocalState();
    }
    if (await store._snapshotReplaceable(state) &&
        !await store._unsentSnapshotPending(state)) {
      // A newer cloud snapshot is received by a pull, never overwritten.
      return null;
    }
    final pendingSequence = await store.readSetting(
      'syncSnapshotPendingSequence',
    );
    Uint8List? unsent;
    var digest = '';
    if ((recovery || pendingSequence == '${state.sequence}') &&
        await _local.exists()) {
      final bytes = await _local.readAsBytes();
      digest = await _snapshotDigest(bytes);
      if (await store.readSetting('syncSnapshotUploaded') != digest) {
        unsent = bytes;
      }
    }
    final _Outgoing out;
    if (unsent != null) {
      // Retry of an unconfirmed snapshot without newer edits: the same bytes,
      // so a write whose response was lost is recognized in the cloud.
      final source = await open(unsent, store._key, 'local');
      final validated = await _validateBackupInBackground(source, cloud: true);
      out = (
        source: source,
        workspaceId: validated.summary.workspaceId,
        digest: digest,
        capturedSequence: int.tryParse(pendingSequence ?? '') ?? -1,
        intent: validated.intent,
        createdAt: validated.summary.createdAt,
      );
    } else {
      if (recovery) return null;
      cancellation.check();
      out = await _keepLocally(fresh ?? await store._captureSnapshot());
    }
    final result = await _upload(out, cancellation);
    // Bounding the legacy journal is housekeeping after a confirmed upload;
    // it never decides whether the snapshot reaches the cloud.
    if (result.divergence == null) {
      try {
        await store._compactHistory();
      } catch (_) {}
    }
    return result;
  }

  /// Writes the local copy that a failed upload is retried from.
  Future<_Outgoing> _keepLocally(_CapturedSnapshot captured) async {
    final local = await seal(captured.source, store._key, 'local');
    final digest = await _snapshotDigest(local);
    await writeBackupFile(_local.path, local);
    await store.writeSetting(
      'syncSnapshotPendingSequence',
      '${captured.sequence}',
    );
    return (
      source: captured.source,
      workspaceId: captured.workspaceId,
      digest: digest,
      capturedSequence: captured.sequence,
      intent: captured.intent,
      createdAt: captured.createdAt,
    );
  }

  @override
  Future<AutoSyncResult> resolve(
    SyncDivergenceChoice choice, {
    required SyncApplyGate apply,
    required SyncCancellation cancellation,
  }) => _exclusive(() async {
    final stored = await _storedDivergence();
    if (stored == null) return const AutoSyncResult();
    cancellation.check();
    final file = await remote.findSnapshot();
    // The download carries no version: a newer one written meanwhile must not
    // be applied or overwritten in place of the version shown. The download
    // may change the etag without changing the content (Drive view
    // metadata), so the etag read with it is the precondition of a write.
    final read =
        file != null &&
            file.id == stored.fileId &&
            file.version == stored.version
        ? await store._downloadVersion(remote, file)
        : null;
    if (read == null) {
      // The cloud changed after the versions were shown: compare anew.
      await store.writeSetting('syncSnapshotDivergence', '');
      return _exchange(apply, cancellation, true, true);
    }
    cancellation.check();
    final current = read.file;
    final cloud = await store._validateCloudSnapshot(read.source);
    final captured = await store._captureSnapshot();
    final otherWorkspace = cloud.summary.workspaceId != captured.workspaceId;
    if (otherWorkspace && !stored.divergence.otherWorkspace) {
      throw const SyncTransportFailure(SyncTransportIssue.conflict);
    }
    final device = (await store.readWorkspaceIdentity()).deviceId;
    final local = jsonDecode(captured.source) as Map<String, dynamic>;
    final Map<String, dynamic>? merged = otherWorkspace
        // Operations target the servers of their own workspace: one
        // workspace replaces the other whole.
        ? null
        : choice == SyncDivergenceChoice.keepLocal
        // Work another device started is never dropped by overwriting it.
        ? _carryOperations(local, cloud.data, (e) => e != device)
        // This device's own unfinished work survives taking the cloud.
        : _carryOperations(cloud.data, local, (e) => e == device);
    if (choice == SyncDivergenceChoice.keepLocal && merged == null) {
      // Over exactly the version shown (checked above); a newer one diverges
      // again.
      final out = await _keepLocally(captured);
      final AutoSyncResult result;
      try {
        result = await _writeOver(current, out, cancellation);
      } on SyncTransportFailure catch (error) {
        if (error.issue != SyncTransportIssue.conflict) rethrow;
        return _reconcile(out, cancellation);
      }
      if (!_sameVersion(
        await remote.findSnapshot(),
        await store._storedRemoteFile(),
      )) {
        throw const SyncTransportFailure(SyncTransportIssue.conflict);
      }
      return result;
    }
    final snapshot = merged == null
        ? cloud
        : await _validateBackupInBackground(jsonEncode(merged), cloud: true);
    cancellation.check();
    // Bound to the cloud version shown. Anything merged in here is still to
    // be uploaded, so the device stays dirty until it is.
    final applied = await apply(() async {
      // Edits after the capture would be lost: choose again with them.
      if ((await store._snapshotLocalState()).sequence != captured.sequence) {
        throw const SyncTransportFailure(SyncTransportIssue.changed);
      }
      await store._applyCloudSnapshot((
        file: current,
        snapshot: snapshot,
      ), boundIntent: merged == null ? null : cloud.intent);
    });
    if (!applied) return const AutoSyncResult(waitingForEditor: true);
    _held = null;
    return const AutoSyncResult(received: true);
  });

  @override
  Future<void> close() async {
    _closed = true;
  }
}

/// A snapshot on its way to the cloud and the local copy it is retried from.
typedef _Outgoing = ({
  String source,
  String workspaceId,
  String digest,
  int capturedSequence,
  String intent,
  DateTime createdAt,
});

/// A readable name of this device for the other device's choice. Android
/// names no device without a platform call; desktops add the host name.
String? _localDeviceName() {
  try {
    final system = switch (Platform.operatingSystem) {
      'android' => 'Android',
      'linux' => 'Linux',
      'windows' => 'Windows',
      'macos' => 'macOS',
      'ios' => 'iOS',
      final other => other,
    };
    if (Platform.isAndroid || Platform.isIOS) return system;
    final host = Platform.localHostname
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
        .trim();
    final name = host.isEmpty ? system : '$system · $host';
    return name.length > cloudSnapshotAuthorNameMax
        ? name.substring(0, cloudSnapshotAuthorNameMax).trim()
        : name;
  } catch (_) {
    return null;
  }
}
