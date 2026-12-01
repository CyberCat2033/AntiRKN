import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/network/network_controller.dart';
import 'package:antirkn_manager/ssh/ssh_controller.dart';

import 'network_support.dart';

class FakeVault implements SecretVault {
  VaultMode? mode;
  bool unlocked = false;
  SshProfile? saved;
  bool failWrite = false;
  int writes = 0;
  Completer<void>? writeGate;
  @override
  bool get isUnlocked => unlocked;
  @override
  Future<VaultMode?> inspect() async => mode;
  @override
  Future<void> create(VaultMode mode, {String? password}) async {
    this.mode = mode;
    unlocked = true;
  }

  @override
  Future<void> unlock({String? password}) async {
    unlocked = true;
  }

  @override
  SshProfile? get profile {
    if (!unlocked) throw const VaultFailure(VaultIssue.locked);
    return saved;
  }

  @override
  Future<void> saveProfile(SshProfile? profile) async {
    await writeGate?.future;
    if (!unlocked) throw const VaultFailure(VaultIssue.locked);
    if (failWrite) throw const VaultFailure(VaultIssue.writeFailed);
    saved = profile;
    writes++;
  }

  @override
  void lock() {
    unlocked = false;
  }
}

class FakeKeyPicker implements PrivateKeyFilePicker {
  Future<ImportedPrivateKey?> Function() callback = () async => null;
  @override
  Future<ImportedPrivateKey?> pick() => callback();
  @override
  Future<void> cancel() async {}
}

class FakeConnection implements SshConnection {
  @override
  RunnerTransport? runner;
  int reads = 0;
  bool lastUseSudo = false;
  bool lastFresh = false;
  String? lastSudoPassword;
  Future<PrivilegeCheck> Function(String?, CancellationToken)? privilegeChecker;
  @override
  Future<PrivilegeCheck> checkPrivileges(
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    lastSudoPassword = sudoPassword;
    return privilegeChecker == null
        ? const PrivilegeCheck(PrivilegeStatus.sudoWithoutPassword)
        : privilegeChecker!(sudoPassword, cancellation);
  }

  bool closed = false;
  final ended = Completer<void>();
  Future<ServerObservation> Function()? reader;
  @override
  Future<void> get done => ended.future;
  @override
  Future<ServerObservation> observe(
    CancellationToken cancellation, {
    bool useSudo = false,
    String? sudoPassword,
    bool fresh = false,
  }) async {
    lastUseSudo = useSudo;
    lastFresh = fresh;
    lastSudoPassword = sudoPassword;
    reads++;
    cancellation.check();
    return reader == null
        ? ServerObservation(
            os: 'Ubuntu 24.04',
            architecture: 'x86_64',
            network: testInventory(),
          )
        : reader!();
  }

  @override
  void close() {
    closed = true;
    if (!ended.isCompleted) ended.complete();
  }
}

class FakeConnector implements SshConnector {
  TrustedHostKey key = const TrustedHostKey('ssh-ed25519', 'SHA256:fixture');
  FakeConnection connection = FakeConnection();
  int authentications = 0;
  int calls = 0;

  /// When set, a connection waits for it before it is established.
  Completer<void>? hold;
  final jumpKeys = <String, TrustedHostKey>{};
  List<SshProfile> lastJumps = [];
  List<SshConnectDiagEvent> Function(SshProfile profile)? diagOnConnect;
  Object? Function(SshProfile profile)? failWith;

  @override
  Future<SshConnection> connect(
    SshProfile profile, {
    required Future<bool> Function(TrustedHostKey) verifyHostKey,
    required CancellationToken cancellation,
    List<SshProfile> jumpHosts = const [],
    Future<bool> Function(SshProfile, TrustedHostKey)? verifyJumpHostKey,
    void Function(SshConnectDiagEvent event)? onDiag,
  }) async {
    calls++;
    lastJumps = jumpHosts;
    if (diagOnConnect != null) {
      for (final event in diagOnConnect!(profile)) {
        onDiag?.call(event);
      }
    }
    if (failWith != null) {
      throw failWith!(profile)!;
    }
    for (final jump in jumpHosts) {
      if (!await verifyJumpHostKey!(jump, jumpKeys[jump.id] ?? key)) {
        throw const SshFailure(SshIssue.hostKeyRejected);
      }
    }
    if (profile.hostKey != null && !profile.hostKey!.matches(key)) {
      throw const SshFailure(SshIssue.hostKeyChanged);
    }
    if (!await cancellation.bind(verifyHostKey(key))) {
      throw const SshFailure(SshIssue.hostKeyRejected);
    }
    cancellation.check();
    if (hold case final gate?) await cancellation.bind(gate.future);
    authentications++;
    return connection;
  }
}

SshController controller(
  FakeVault vault,
  FakeConnector connector, {
  FakeKeyPicker? picker,
  ServerRepository? repository,
  String serverId = SshProfile.serverId,
  Duration Function(int attempt)? reconnectDelay,
}) => SshController(
  serverId: serverId,
  reconnectDelay: reconnectDelay,
  repository: repository,
  openVault: () async =>
      repository == null ? vault : repository.openServer(serverId),
  connector: connector,
  picker: picker ?? FakeKeyPicker(),
  network: NetworkController(
    reader: TestInventoryReader(() async => testInventory()),
  ),
);

Future<void> prepare(SshController c) async {
  await c.initialise();
  c.host.text = 'fixture.example';
  c.port.text = '22';
  c.username.text = 'root';
  c.password.text = 'fixture-password-only';
}

/// Servers by id: [listed] is what the route is planned from, the vaults
/// hold what a hop's profile is when it is read again.
class RouteRepository implements ServerRepository {
  final listed = <String, SshProfile>{};
  final vaults = <String, FakeVault>{};
  final opened = <String>[];

  FakeVault add(SshProfile profile) {
    listed[profile.id] = profile;
    return vaults[profile.id] = FakeVault()..saved = profile;
  }

  @override
  Future<List<SavedServer>> listServers() async => [
    for (final e in listed.entries) SavedServer(e.key, e.value, 1),
  ];
  @override
  Future<SecretVault> openServer(String id) async {
    opened.add(id);
    return vaults.putIfAbsent(id, FakeVault.new);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
