part of 'workspace_database.dart';

/// Replies awaited from a worker isolate; its exit fails those still
/// waiting. A `Future.any` against the long-lived exit future instead added
/// a listener to it per call, and kept every reply (decrypted profiles,
/// whole snapshots) reachable until the isolate exited.
final class _WorkerReplies {
  final _waiting = <Completer<Object?>>{};
  bool _exited = false;

  void exited() {
    _exited = true;
    // A copy: a synchronous completer resumes the waiting call, which
    // removes itself from the set.
    for (final reply in _waiting.toList()) {
      if (!reply.isCompleted) {
        reply.completeError(const VaultFailure(VaultIssue.unavailable));
      }
    }
    _waiting.clear();
  }

  /// The first message on [port], which is closed afterwards.
  Future<Object?> next(ReceivePort port) async {
    if (_exited) {
      port.close();
      throw const VaultFailure(VaultIssue.unavailable);
    }
    // Completed synchronously from the port, as Future.any did: an async
    // completer queues the reply in the caller's zone, which a test's fake
    // clock only runs when it pumps.
    final reply = Completer<Object?>.sync();
    _waiting.add(reply);
    port.listen((message) {
      if (!reply.isCompleted) reply.complete(message);
    });
    try {
      return await reply.future;
    } finally {
      _waiting.remove(reply);
      port.close();
    }
  }
}

final class _RemoteRestorePlan implements WorkspaceRestorePlan {
  _RemoteRestorePlan(this.owner, this.id, this.summary);
  final WorkspaceDatabase owner;
  final int id;
  @override
  final BackupSummary summary;
  bool disposed = false;
  @override
  void dispose() {
    if (disposed) return;
    disposed = true;
    unawaited(
      owner._remoteCall<void>('releaseRestore', [id]).catchError((Object _) {}),
    );
  }
}

/// The production database has one SQLite owner. Each request is handled in
/// order, including initialization, backup, restore, and journal operations.
final class _DbWorkerClient {
  _DbWorkerClient(
    this._isolate,
    this._commands,
    this._exit,
    this._exited,
    this._changes,
    this._replies,
  );

  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _exit, _changes;
  final Completer<void> _exited;
  final _WorkerReplies _replies;
  bool _closed = false;

  static Future<_DbWorkerClient> start(
    String path,
    SecretKeyData key,
    void Function() onChange,
  ) async {
    final bytes = Uint8List.fromList(await key.extractBytes());
    final ready = ReceivePort();
    final exit = ReceivePort();
    final changes = ReceivePort();
    final exited = Completer<void>();
    final replies = _WorkerReplies();
    exit.listen((_) {
      if (!exited.isCompleted) exited.complete();
      replies.exited();
    });
    changes.listen((_) => onChange());
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        _databaseWorkerMain,
        (path, bytes, ready.sendPort, changes.sendPort),
        onExit: exit.sendPort,
        onError: exit.sendPort,
      );
      final answer = await replies.next(ready);
      if (answer is! SendPort) {
        if (answer is VaultFailure) throw answer;
        throw const VaultFailure(VaultIssue.unavailable);
      }
      return _DbWorkerClient(isolate, answer, exit, exited, changes, replies);
    } catch (_) {
      isolate?.kill(priority: Isolate.immediate);
      exit.close();
      changes.close();
      rethrow;
    } finally {
      ready.close();
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<T> request<T>(String action, [List<Object?> args = const []]) async {
    if (_closed || _exited.isCompleted) {
      throw const VaultFailure(VaultIssue.unavailable);
    }
    final response = ReceivePort();
    try {
      _commands.send((action, args, response.sendPort));
    } catch (_) {
      response.close();
      rethrow;
    }
    final result = await _replies.next(response);
    if (result case (true, final Object? value)) return value as T;
    if (result case (false, final Object error)) throw error;
    throw const VaultFailure(VaultIssue.unavailable);
  }

  /// Repeated calls join the first.
  Future<void> close() => _closing ??= _close();
  Future<void>? _closing;

  Future<void> _close() async {
    _closed = true;
    try {
      await _stopWorker(_isolate, _exited, _replies, () async {
        if (_exited.isCompleted) return;
        final response = ReceivePort();
        try {
          _commands.send(('close', const <Object?>[], response.sendPort));
        } catch (_) {
          response.close();
          rethrow;
        }
        await _replies.next(response);
      });
    } finally {
      _exit.close();
      _changes.close();
    }
  }
}

/// One budget for closing a worker isolate, covering both the reply to its
/// stop command and its exit. Past it the isolate is killed and every reply
/// still awaited fails as unavailable; the owner then closes its ports. An
/// interrupted SQLite transaction is rolled back by the next open.
Future<void> _stopWorker(
  Isolate isolate,
  Completer<void> exited,
  _WorkerReplies replies,
  Future<void> Function() stop,
) async {
  Future<void> stopped() async {
    try {
      await stop();
    } catch (_) {
      // An exit fails the awaited reply; the exit itself is what counts.
    }
    await exited.future;
  }

  try {
    await stopped().timeout(WorkspaceDatabase.workerCloseBudget);
  } on TimeoutException {
    isolate.kill(priority: Isolate.immediate);
    replies.exited();
  }
}

Future<void> _databaseWorkerMain(
  (String, Uint8List, SendPort, SendPort) start,
) async {
  final commands = ReceivePort();
  WorkspaceDatabase? db;
  StreamSubscription<void>? changes;
  final plans = <int, WorkspaceRestorePlan>{};
  var nextPlan = 0;
  var announced = false;
  try {
    db = WorkspaceDatabase.open(
      start.$1,
      key: SecretKeyData(start.$2, overwriteWhenDestroyed: true),
    );
    await db.readWorkspaceIdentity();
    changes = db.localChanges.listen((_) => start.$4.send(null));
    start.$3.send(commands.sendPort);
    announced = true;
    await for (final message in commands) {
      final (action, args, reply) =
          message as (String, List<Object?>, SendPort);
      if (action == 'close') {
        reply.send((true, null));
        break;
      }
      try {
        final Object? value;
        if (action == 'prepareRestore') {
          final plan = await db.prepareRestore(
            args[0] as Uint8List,
            args[1] as String,
          );
          final id = ++nextPlan;
          plans[id] = plan;
          value = (id, plan.summary);
        } else if (action == 'restoreBackup') {
          final plan = plans.remove(args[0] as int);
          if (plan == null) throw const BackupFailure(BackupIssue.changed);
          await db.restoreBackup(plan);
          value = null;
        } else if (action == 'releaseRestore') {
          plans.remove(args[0] as int)?.dispose();
          value = null;
        } else {
          value = await _dispatchDatabase(db, action, args);
        }
        reply.send((true, value));
      } on VaultFailure catch (error) {
        reply.send((false, error));
      } on BackupFailure catch (error) {
        reply.send((false, error));
      } on SyncMergeFailure catch (error) {
        reply.send((false, error));
      } on SyncTransportFailure catch (error) {
        reply.send((false, error));
      } on PublicationFailure catch (error) {
        reply.send((false, error));
      } on FormatException catch (error) {
        reply.send((false, error));
      } catch (_) {
        reply.send((false, const VaultFailure(VaultIssue.writeFailed)));
      }
    }
  } catch (error) {
    if (!announced) {
      start.$3.send(
        error is VaultFailure
            ? error
            : const VaultFailure(VaultIssue.unavailable),
      );
    }
  } finally {
    for (final plan in plans.values) {
      plan.dispose();
    }
    await changes?.cancel();
    commands.close();
    await db?.close();
  }
}

Future<Null> _unit(Future<void> task) async {
  await task;
  return null;
}

Future<Object?> _dispatchDatabase(
  WorkspaceDatabase db,
  String action,
  List<Object?> args,
) async => switch (action) {
  'listServers' => await db.listServers(),
  'openServer' => await db._readServer(args[0] as String),
  'saveServer' => await db._save(
    args[0] as String,
    args[1] as SshProfile?,
    args[2] as int,
  ),
  'deleteServers' => await _unit(
    db.deleteServers(
      args[0] as List<SavedServer>,
      detachJumpReferences: args[1] as bool,
    ),
  ),
  'readSetting' => await db.readSetting(args[0] as String),
  'writeSetting' => await _unit(
    db.writeSetting(args[0] as String, args[1] as String),
  ),
  'writeSettings' => await _unit(
    db.writeSettings(Map<String, String>.from(args[0] as Map)),
  ),
  'readLanguage' => await db.readLanguage(),
  'writeLanguage' => await _unit(db.writeLanguage(args[0] as AppLanguage)),
  'readPublicationDocument' => await db.readPublicationDocument(
    args[0] as String,
  ),
  'writePublicationDocument' => await _unit(
    db.writePublicationDocument(
      args[0] as String,
      args[1] as String,
      expectedSource: args[2] as String?,
    ),
  ),
  'readPublicationQueue' => await db.readPublicationQueue(args[0] as String),
  'readPublicationStateBatch' => await db.readPublicationStateBatch(
    args[0] as List<String>,
  ),
  'writePublicationQueue' => await _unit(
    db.writePublicationQueue(
      args[0] as String,
      args[1] as String,
      expectedSource: args[2] as String?,
    ),
  ),
  'readPublicationDraft' => await db.readPublicationDraft(args[0] as String),
  'readPublicationBaseline' => await db.readPublicationBaseline(),
  'checkPublicationDraft' => await _unit(
    db.checkPublicationDraft(args[0] as PublicationDraft),
  ),
  'readDraft' => await db.readDraft(),
  'writeDraft' => await _unit(db.writeDraft(args[0] as String)),
  'readVpn' => await db.readVpn(),
  'writeVpn' => await db.writeVpn(
    args[0] as String,
    expectedRevision: args[1] as int,
  ),
  'writeVpnWorkspace' => await db.writeVpnWorkspace(
    args[0] as VpnWorkspace,
    expectedRevision: args[1] as int,
  ),
  'upsertVpnUser' => await db.upsertVpnUser(
    args[0] as VpnUser,
    expectedRevision: args[1] as int,
  ),
  'upsertVpnProfile' => await db.upsertVpnProfile(
    args[0] as String,
    args[1] as Map<String, dynamic>,
    expectedRevision: args[2] as int,
  ),
  'readRunnerJournal' => await db.readRunnerJournal(args[0] as String),
  'writeRunnerJournal' => await _unit(
    db.writeRunnerJournal(args[0] as String, args[1] as String),
  ),
  'writeRunnerJournalIfUnchanged' => await _unit(
    db.writeRunnerJournalIfUnchanged(
      args[0] as String,
      args[1] as String,
      expectedSource: args[2] as String?,
    ),
  ),
  'readWorkspaceIdentity' => await db.readWorkspaceIdentity(),
  'createBackup' => await db.createBackup(args[0] as String),
  'readRestoredTargets' => await db.readRestoredTargets(),
  'approveRestoredTargets' => await _unit(
    db.approveRestoredTargets(args[0] as List<String>),
  ),
  'legacyMigrated' => await db._serial(db._legacyMigrationDone),
  'importLegacyProfile' => await _unit(
    db._serial(() => db._importLegacyProfile(args[0] as SshProfile?)),
  ),
  'captureSnapshot' => await _currentSnapshot(db, cloud: true),
  'compactHistory' => await _unit(_compactCurrentHistory(db)),
  'snapshotState' => await db._serial(() => _localSnapshotState(db)),
  'snapshotStamp' => await db._serial(() => _backupStamp(db)),
  'restoreCloudSnapshot' => await _unit(
    _restoreCloudSnapshotInWorker(
      db,
      args[0] as _BackupSnapshot,
      args[1] as String,
      args[2] as String,
      args[3] as String,
      args[4] as String,
      args[5] as String?,
    ),
  ),
  _ => throw const VaultFailure(VaultIssue.unavailable),
};

Future<void> _restoreCloudSnapshotInWorker(
  WorkspaceDatabase db,
  _BackupSnapshot snapshot,
  String stamp,
  String fileId,
  String version,
  String etag,
  String? boundIntent,
) async {
  final plan = _RestorePlan(db, stamp, snapshot)
    ..cloudBound = true
    ..remoteFileId = fileId
    ..remoteVersion = version
    ..remoteEtag = etag
    ..boundIntent = boundIntent;
  await db.restoreBackup(plan);
}
