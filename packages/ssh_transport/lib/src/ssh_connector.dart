import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_network_inventory/antirkn_network_inventory.dart';
import 'package:dartssh2/dartssh2.dart';
import 'connect_budget.dart';
import 'linux_agent.dart';
import 'ubuntu_release.dart';
import 'server_inventory_reader.dart';
import 'parallel_reads.dart';
import 'command_executor.dart';
import 'privilege_runner.dart';
import 'runner_transport.dart';
import 'inventory_probes.dart';

/// Public API exposes inventory and typed runner operations, never a shell.
final class DirectSshConnector implements SshConnector {
  const DirectSshConnector({
    this.connectTimeout = const Duration(seconds: 60),
    this.commandTimeout = const Duration(seconds: 60),
    this.keyDecoder = _decodeKeys,
  });
  final Duration connectTimeout;
  final Duration commandTimeout;

  /// Decodes one private key; replaced only by tests.
  final KeyDecoder keyDecoder;

  @override
  Future<SshConnection> connect(
    SshProfile profile, {
    required Future<bool> Function(TrustedHostKey) verifyHostKey,
    required CancellationToken cancellation,
    List<SshProfile> jumpHosts = const [],
    Future<bool> Function(SshProfile, TrustedHostKey)? verifyJumpHostKey,
    void Function(SshConnectDiagEvent event)? onDiag,
  }) async {
    final budget = ConnectBudget(connectTimeout);
    final keys = RouteKeys(budget, keyDecoder);
    var currentStep = SshConnectStep.route;
    var currentServerId = profile.id;
    final hopCount = jumpHosts.isEmpty ? null : jumpHosts.length;
    int? currentHopIndex = jumpHosts.isEmpty ? null : 0;
    var connectingJump = false;

    void emit(
      SshConnectStep step, {
      SshConnectStep? failedStep,
      SshIssue? issue,
      String? cause,
      int? osErrorCode,
      int? reasonCode,
      int? count,
    }) {
      onDiag?.call(
        SshConnectDiagEvent(
          serverId: currentServerId,
          step: step,
          elapsedMs: budget.totalElapsedMs,
          hopIndex: currentHopIndex,
          hopCount: hopCount,
          failedStep: failedStep,
          issue: issue,
          cause: cause,
          osErrorCode: osErrorCode,
          reasonCode: reasonCode,
          count: count,
        ),
      );
    }

    final hops = <_Connection>[];
    SSHSocket? forwarded;
    try {
      cancellation.check();
      final route = resolveSshRoute(profile, jumpHosts);
      if (route.length != jumpHosts.length + 1 ||
          List.generate(
            jumpHosts.length,
            (i) => route[i].id != jumpHosts[i].id,
          ).any((different) => different)) {
        throw const SshFailure(SshIssue.invalidJumpRoute);
      }
      if (jumpHosts.isNotEmpty &&
          (verifyJumpHostKey == null ||
              {profile.id, ...jumpHosts.map((p) => p.id)}.length !=
                  jumpHosts.length + 1)) {
        throw const SshFailure(SshIssue.invalidJumpRoute);
      }
      for (var index = 0; index < jumpHosts.length; index++) {
        final jump = jumpHosts[index];
        currentServerId = jump.id;
        currentHopIndex = index;
        connectingJump = true;
        final hop = await _connectOne(
          jump,
          verifyHostKey: (key) => verifyJumpHostKey!(jump, key),
          cancellation: cancellation,
          forwarded: forwarded,
          budget: budget,
          keys: keys,
          onPhase: (step) => currentStep = step,
          emit: emit,
        );
        connectingJump = false;
        hops.add(hop);
        final next = index + 1 < jumpHosts.length
            ? jumpHosts[index + 1]
            : profile;
        currentStep = SshConnectStep.jumpForward;
        emit(SshConnectStep.jumpForwardStart);
        budget.check();
        var accepting = true;
        try {
          forwarded = await cancellation.bind(
            hop.client
                .forwardLocal(next.host, next.port)
                .then((channel) {
                  if (!accepting) channel.destroy();
                  return channel;
                })
                .timeout(budget.remaining),
          );
        } finally {
          accepting = false;
        }
        emit(SshConnectStep.jumpForwardOk);
      }
      currentServerId = profile.id;
      currentHopIndex = jumpHosts.isEmpty ? null : jumpHosts.length;
      connectingJump = false;
      final target = await _connectOne(
        profile,
        verifyHostKey: verifyHostKey,
        cancellation: cancellation,
        forwarded: forwarded,
        budget: budget,
        keys: keys,
        onPhase: (step) => currentStep = step,
        emit: emit,
      );
      target.hops.addAll(hops);
      for (final hop in hops) {
        unawaited(
          hop.done.then(
            (_) => target.close(),
            onError: (Object _) => target.close(),
          ),
        );
      }
      return target;
    } catch (error) {
      forwarded?.destroy();
      for (final hop in hops.reversed) {
        hop.close();
      }
      var failure = cancellation.isCancelled
          ? const SshFailure(SshIssue.cancelled)
          : _safeFailure(error);
      if (connectingJump && failure.issue == SshIssue.hostKeyChanged) {
        failure = const SshFailure(SshIssue.jumpHostKeyChanged);
      }
      final causeInfo = _safeCause(cancellation.isCancelled ? failure : error);
      emit(
        SshConnectStep.fail,
        failedStep: currentStep,
        issue: failure.issue,
        cause: causeInfo.cause,
        osErrorCode: causeInfo.osErrorCode,
        reasonCode: causeInfo.reasonCode,
      );
      throw failure;
    } finally {
      keys.clear();
    }
  }

  Future<_Connection> _connectOne(
    SshProfile profile, {
    required Future<bool> Function(TrustedHostKey) verifyHostKey,
    required CancellationToken cancellation,
    required ConnectBudget budget,
    required RouteKeys keys,
    required void Function(SshConnectStep step) onPhase,
    required void Function(SshConnectStep step, {int? count}) emit,
    SSHSocket? forwarded,
  }) async {
    if (!profile.valid) {
      onPhase(SshConnectStep.settings);
      throw const SshFailure(SshIssue.invalidSettings);
    }
    Socket? socket;
    SSHClient? client;
    ConnectionTask<Socket>? task;
    Object? verificationFailure;
    final identities = <SSHIdentity>[];
    final passwordString = profile.secrets[ServerSecret.sshPassword];
    final password = <String?>[
      passwordString != null && passwordString.isNotEmpty
          ? passwordString
          : null,
    ];
    final trustedKey = profile.hostKey;
    Future<bool> Function(TrustedHostKey)? verifier = verifyHostKey;
    var handedOff = false;
    var finished = false;

    Future<void> addDecodedKeys({required bool required}) async {
      onPhase(SshConnectStep.keyDecodeStart);
      emit(SshConnectStep.keyDecodeStart);
      try {
        budget.check();
        final decoded = await keys.decode(
          profile.secrets[ServerSecret.privateKey]!,
          profile.secrets[ServerSecret.keyPassphrase],
          cancellation,
        );
        identities.addAll(decoded);
        emit(SshConnectStep.keyDecodeOk, count: decoded.length);
      } catch (_) {
        emit(SshConnectStep.keyDecodeFail);
        if (required || cancellation.isCancelled || budget.isExpired) rethrow;
      }
    }

    Future<void> addAgentKeys({required bool required}) async {
      onPhase(SshConnectStep.agentStart);
      emit(SshConnectStep.agentStart);
      try {
        budget.check();
        final agentKeys = await cancellation.bind(
          linuxAgentIdentities(cancellation).timeout(budget.remaining),
        );
        identities.addAll(agentKeys);
        emit(SshConnectStep.agentOk, count: agentKeys.length);
      } catch (_) {
        emit(SshConnectStep.agentFail);
        if (required || cancellation.isCancelled || budget.isExpired) rethrow;
      }
    }

    try {
      cancellation.check();
      budget.check();
      if (profile.authMethod == SshAuthMethod.privateKey) {
        await addDecodedKeys(required: true);
        if (linuxSshAgentAvailable) {
          await addAgentKeys(required: false);
        }
      } else if (profile.authMethod == SshAuthMethod.agent) {
        await addAgentKeys(required: true);
        if (profile.secrets[ServerSecret.privateKey]?.isNotEmpty == true) {
          await addDecodedKeys(required: false);
        }
      } else if (profile.authMethod == SshAuthMethod.password) {
        if (profile.secrets[ServerSecret.privateKey]?.isNotEmpty == true) {
          await addDecodedKeys(required: false);
        }
        if (linuxSshAgentAvailable) {
          await addAgentKeys(required: false);
        }
      }
      if (forwarded == null) {
        cancellation.check();
        budget.check();
        onPhase(SshConnectStep.tcpResolve);
        emit(SshConnectStep.tcpStart);
        final starting = Socket.startConnect(profile.host, profile.port);
        unawaited(
          starting.then((lateTask) {
            if (finished) lateTask.cancel();
          }, onError: (Object _) {}),
        );
        final connectingTask = await cancellation.bind(
          starting.timeout(budget.remaining),
        );
        task = connectingTask;
        unawaited(
          connectingTask.socket.then((lateSocket) {
            if (finished && !handedOff) lateSocket.destroy();
          }, onError: (Object _) {}),
        );
        cancellation.check();
        budget.check();
        onPhase(SshConnectStep.tcpSocket);
        socket = await cancellation.bind(
          connectingTask.socket.timeout(budget.remaining),
        );
        try {
          socket?.setOption(SocketOption.tcpNoDelay, true);
        } catch (_) {}
        emit(SshConnectStep.tcpOk);
      }
      cancellation.check();
      budget.check();
      onPhase(SshConnectStep.handshake);
      emit(SshConnectStep.handshakeStart);
      final transportSocket = forwarded ?? _NativeSocket(socket!);
      client = SSHClient(
        transportSocket,
        username: profile.username,
        identities: identities,
        onPasswordRequest: password.first != null
            ? () => cancellation.isCancelled ? null : password.first
            : null,
        onVerifyHostKey: (algorithm, fingerprint) async {
          onPhase(SshConnectStep.hostKeyVerify);
          emit(SshConnectStep.hostKeyVerify);
          try {
            cancellation.check();
            final key = TrustedHostKey(algorithm, utf8.decode(fingerprint));
            // Defense in depth: reject replacement before calling any UI code.
            if (trustedKey != null && !trustedKey.matches(key)) {
              throw const SshFailure(SshIssue.hostKeyChanged);
            }
            final accepted = await cancellation.bind(
              budget.runPaused(() => verifier!(key)),
            );
            cancellation.check();
            if (!accepted) throw const SshFailure(SshIssue.hostKeyRejected);
            emit(SshConnectStep.hostKeyOk);
            onPhase(SshConnectStep.auth);
            return true;
          } catch (error) {
            emit(SshConnectStep.hostKeyReject);
            verificationFailure = error is SshFailure
                ? error
                : const SshFailure(SshIssue.trustSaveFailed);
            return false;
          }
        },
        // Pausable ConnectBudget enforces the unified deadline across handshake
        // and auth without firing while waiting for interactive host-key input.
        handshakeTimeout: null,
        authTimeout: null,
        keepAliveInterval: const Duration(seconds: 15),
      );
      unawaited(client.authenticated.catchError((Object _) {}));
      await budget.awaitWithBudget(client.authenticated, cancellation);
      emit(SshConnectStep.authOk);
      cancellation.check();
      // Authenticated sessions do not need to retain parsed private keys.
      identities.clear();
      password[0] = null;
      final connection = _Connection(
        client,
        transportSocket,
        commandTimeout,
        profile.id,
        socket == null
            ? IpAddress.tryParse(profile.host)
            : IpAddress.parse(socket.remoteAddress.address),
      );
      handedOff = true;
      return connection;
    } catch (error) {
      if (cancellation.isCancelled) throw const SshFailure(SshIssue.cancelled);
      if (verificationFailure != null) throw verificationFailure!;
      rethrow;
    } finally {
      finished = true;
      verifier = null;
      if (!handedOff) {
        task?.cancel();
        socket?.destroy();
        forwarded?.destroy();
        if (client != null) unawaited(client.close().catchError((Object _) {}));
      }
      identities.clear();
      password[0] = null;
    }
  }
}

typedef KeyDecoder =
    Future<List<SSHKeyPair>> Function(
      String pem,
      String? passphrase,
      CancellationToken cancellation,
    );

/// Private keys of one connection route, each decoded once.
///
/// One key often opens every jump host and the target. Decoding is local work
/// with its own [keyDecodeLimit], so the connection budget stays paused.
final class RouteKeys {
  RouteKeys(this._budget, this._decode);

  final ConnectBudget _budget;
  final KeyDecoder _decode;
  final _decoded = <(String, String?), Future<List<SSHKeyPair>>>{};

  Future<List<SSHKeyPair>> decode(
    String pem,
    String? passphrase,
    CancellationToken cancellation,
  ) => cancellation.bind(
    _decoded.putIfAbsent((
      pem,
      passphrase,
    ), () => _budget.runPaused(() => _decode(pem, passphrase, cancellation))),
  );

  /// Drops parsed keys once the route is connected or has failed.
  void clear() => _decoded.clear();
}

Future<List<SSHKeyPair>> _decodeKeys(
  String pem,
  String? passphrase,
  CancellationToken cancellation,
) async {
  final receiver = ReceivePort();
  Isolate? worker;
  try {
    worker = await Isolate.spawn(_keyWorker, (
      receiver.sendPort,
      pem,
      passphrase,
    ));
    final result = await cancellation.bind(
      receiver.first.timeout(keyDecodeLimit),
    );
    if (result is! List<SSHKeyPair> || result.isEmpty) {
      throw const SshFailure(SshIssue.invalidKey);
    }
    return result;
  } finally {
    worker?.kill(priority: Isolate.immediate);
    receiver.close();
  }
}

void _keyWorker((SendPort, String, String?) input) {
  try {
    input.$1.send(
      SSHKeyPair.fromPem(
        input.$2,
        SSHKeyPair.isEncryptedPem(input.$2) ? input.$3 : null,
      ),
    );
  } catch (_) {
    input.$1.send(null);
  }
}

SshFailure _safeFailure(Object error) {
  if (error is SshFailure) return error;
  if (error is TimeoutException) return const SshFailure(SshIssue.timeout);
  if (error is SSHAuthAbortError) {
    final reason = error.reason;
    if (reason is SSHHostkeyError) {
      return const SshFailure(SshIssue.hostKeyChanged);
    }
    if (reason is SSHDisconnectError && reason.reasonCode == 14) {
      return const SshFailure(SshIssue.authentication);
    }
    return const SshFailure(SshIssue.network);
  }
  if (error is SSHAuthError) return const SshFailure(SshIssue.authentication);
  if (error is SSHKeyDecodeError) return const SshFailure(SshIssue.invalidKey);
  if (error is SSHHostkeyError) {
    return const SshFailure(SshIssue.hostKeyChanged);
  }
  if (error is InventoryDecodeException || error is FormatException) {
    return const SshFailure(SshIssue.invalidInventory);
  }
  return const SshFailure(SshIssue.network);
}

({String cause, int? osErrorCode, int? reasonCode}) _safeCause(Object error) {
  if (error is SshFailure) {
    return (
      cause: 'SshFailure(${error.issue.name})',
      osErrorCode: null,
      reasonCode: null,
    );
  }
  if (error is TimeoutException) {
    return (cause: 'TimeoutException', osErrorCode: null, reasonCode: null);
  }
  if (error is SocketException) {
    return (
      cause: 'SocketException',
      osErrorCode: error.osError?.errorCode,
      reasonCode: null,
    );
  }
  if (error is SSHAuthFailError) {
    return (cause: 'SSHAuthFailError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHAuthAbortError) {
    final reason = error.reason;
    if (reason == null) {
      return (cause: 'SSHAuthAbortError', osErrorCode: null, reasonCode: null);
    }
    final inner = _safeCause(reason);
    return (
      cause: 'SSHAuthAbortError/${inner.cause}',
      osErrorCode: inner.osErrorCode,
      reasonCode: inner.reasonCode,
    );
  }
  if (error is SSHSocketError) {
    final inner = _safeCause(error.error);
    return (
      cause: 'SSHSocketError/${inner.cause}',
      osErrorCode: inner.osErrorCode,
      reasonCode: inner.reasonCode,
    );
  }
  if (error is SSHHandshakeError) {
    return (cause: 'SSHHandshakeError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHHostkeyError) {
    return (cause: 'SSHHostkeyError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHKeyDecryptError) {
    return (cause: 'SSHKeyDecryptError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHKeyDecodeError) {
    return (cause: 'SSHKeyDecodeError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHDisconnectError) {
    return (
      cause: 'SSHDisconnectError',
      osErrorCode: null,
      reasonCode: error.reasonCode,
    );
  }
  if (error is SSHPacketError) {
    return (cause: 'SSHPacketError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHStateError) {
    return (cause: 'SSHStateError', osErrorCode: null, reasonCode: null);
  }
  if (error is SSHChannelOpenError) {
    return (
      cause: 'SSHChannelOpenError',
      osErrorCode: null,
      reasonCode: error.code,
    );
  }
  if (error is SSHChannelRequestError) {
    return (
      cause: 'SSHChannelRequestError',
      osErrorCode: null,
      reasonCode: null,
    );
  }
  if (error is SSHInternalError) {
    final inner = _safeCause(error.error);
    return (
      cause: 'SSHInternalError/${inner.cause}',
      osErrorCode: inner.osErrorCode,
      reasonCode: inner.reasonCode,
    );
  }
  if (error is InventoryDecodeException) {
    return (
      cause: 'InventoryDecodeException',
      osErrorCode: null,
      reasonCode: null,
    );
  }
  if (error is FormatException) {
    return (cause: 'FormatException', osErrorCode: null, reasonCode: null);
  }
  if (error is IsolateSpawnException) {
    return (
      cause: 'IsolateSpawnException',
      osErrorCode: null,
      reasonCode: null,
    );
  }
  if (error is StateError) {
    return (cause: 'StateError', osErrorCode: null, reasonCode: null);
  }
  if (error is ArgumentError) {
    return (cause: 'ArgumentError', osErrorCode: null, reasonCode: null);
  }
  if (error is UnsupportedError) {
    return (cause: 'UnsupportedError', osErrorCode: null, reasonCode: null);
  }
  return (cause: 'UnexpectedError', osErrorCode: null, reasonCode: null);
}

final class _NativeSocket implements SSHSocket {
  _NativeSocket(this.socket);
  final Socket socket;
  @override
  Stream<Uint8List> get stream => socket;
  @override
  StreamSink<List<int>> get sink => socket;
  @override
  Future<void> close() async {
    await socket.close();
  }

  @override
  Future<void> get done => socket.done;
  @override
  void destroy() => socket.destroy();
  @override
  Future<void> flush() => socket.flush();
}

final class _Connection implements SshConnection {
  _Connection(
    this.client,
    this.socket,
    this.commandTimeout,
    this.serverId,
    this.peer,
  );
  final IpAddress? peer;
  final hops = <_Connection>[];
  final String serverId;
  final SSHClient client;
  final SSHSocket socket;
  final Duration commandTimeout;
  late final _executor = SshCommandExecutor(client, commandTimeout);
  @override
  late final RunnerTransport runner = SshRunnerTransport(_executor);
  bool _closed = false;
  bool _observing = false;
  String? _cachedOs;
  String? _cachedArchitecture;
  Map<ServerFact, InventoryValue<String>> _cachedStaticFacts = const {};
  Map<VpnComponent, List<ComponentInstallation>> _cachedBinaries = const {};
  @override
  Future<void> get done => client.done;

  @override
  Future<ServerObservation> observe(
    CancellationToken cancellation, {
    bool useSudo = false,
    String? sudoPassword,
    bool fresh = false,
  }) async {
    if (_closed) throw const SshFailure(SshIssue.disconnected);
    if (_observing) throw const SshFailure(SshIssue.commandFailed);
    _observing = true;
    if (fresh) _cachedBinaries = const {};
    try {
      final privileges = PrivilegeRunner(
        _executor,
        cancellation,
        password: sudoPassword,
      );
      if (useSudo && !validSudoPassword(sudoPassword)) {
        throw const SshFailure(SshIssue.invalidSudoPassword);
      }
      final String os;
      final String architecture;
      if (_cachedOs != null && _cachedArchitecture != null) {
        os = _cachedOs!;
        architecture = _cachedArchitecture!;
      } else {
        final osRelease = await _read(
          'cat /etc/os-release',
          cancellation,
          limit: 16384,
        );
        os = ubuntuNameFromOsRelease(osRelease);
        architecture = (await _read(
          'uname -m',
          cancellation,
          limit: 1024,
        )).trim();
        if (architecture != 'x86_64') {
          throw const SshFailure(SshIssue.unsupportedOs);
        }
        _cachedOs = os;
        _cachedArchitecture = architecture;
      }
      final observedAt = DateTime.now().toUtc();
      final outputs = Map.fromEntries(
        await parallelReads(
          IpCommandOutputs.commands.entries,
          (entry) async => MapEntry(
            entry.key,
            await _read(entry.value.join(' '), cancellation),
          ),
        ),
      );
      final network = const IpInventoryParser().parse(
        outputs: IpCommandOutputs(
          addresses: outputs[InventoryDocument.addresses]!,
          routesV4: outputs[InventoryDocument.routesV4]!,
          routesV6: outputs[InventoryDocument.routesV6]!,
          rulesV4: outputs[InventoryDocument.rulesV4]!,
          rulesV6: outputs[InventoryDocument.rulesV6]!,
        ),
        serverId: serverId,
        observedAt: observedAt,
        source: NetworkSource.iproute2,
        sshPeer: peer,
      );
      final software = await ServerInventoryReader(
        (command) async {
          final raw = await _read(command, cancellation, limit: 65536);
          if (useSudo &&
              raw.trim() == '@denied' &&
              InventoryProbes.canElevate(command)) {
            return privileges.read(command);
          }
          return raw;
        },
        cachedFacts: _cachedStaticFacts.isNotEmpty ? _cachedStaticFacts : null,
        cachedBinaries: _cachedBinaries.isNotEmpty ? _cachedBinaries : null,
      ).read(cancellation);
      _cachedStaticFacts = {
        for (final entry in software.facts.entries)
          if (entry.key != ServerFact.availableMemoryKiB &&
              entry.key != ServerFact.freeDiskKiB &&
              entry.key != ServerFact.networkTraffic &&
              entry.value.status == InventoryStatus.ok)
            entry.key: entry.value,
      };
      _cachedBinaries = {
        for (final comp in software.components)
          comp.component: comp.installations
              .where((inst) => inst.source == InstallationSource.binary)
              .toList(),
      };
      return ServerObservation(
        os: os,
        architecture: architecture,
        network: network,
        software: software,
        privilegeIssue: privileges.failure,
      );
    } catch (error) {
      // Failed/cancelled command ends the transport, so retries use a new session.
      close();
      throw cancellation.isCancelled
          ? const SshFailure(SshIssue.cancelled)
          : _safeFailure(error);
    } finally {
      _observing = false;
    }
  }

  @override
  Future<PrivilegeCheck> checkPrivileges(
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    if (_closed) throw const SshFailure(SshIssue.disconnected);
    try {
      return await PrivilegeRunner(
        _executor,
        cancellation,
        password: sudoPassword,
      ).check();
    } catch (error) {
      throw cancellation.isCancelled
          ? const SshFailure(SshIssue.cancelled)
          : _safeFailure(error);
    }
  }

  Future<String> _read(
    String command,
    CancellationToken cancellation, {
    int limit = 1024 * 1024,
    Duration? timeout,
  }) async {
    final result = await _executor.execute(
      command,
      cancellation,
      limit: limit,
      timeout: timeout,
    );
    if (!result.succeeded) throw const SshFailure(SshIssue.commandFailed);
    return result.output;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    socket.destroy();
    for (final hop in hops.reversed) {
      hop.close();
    }
    hops.clear();
    unawaited(client.close().catchError((Object _) {}));
  }
}
