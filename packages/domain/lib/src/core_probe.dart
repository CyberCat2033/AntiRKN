import 'dart:async';
import 'ssh.dart';
import 'network/ip_address.dart';
import 'network/ip_diagnostics.dart';

enum CoreTrafficStatus { success, failed, notTested, cancelled }

final class CoreTrafficCheck {
  const CoreTrafficCheck({
    required this.status,
    required this.code,
    this.tcp = false,
    this.udp = false,
    this.udpTested = false,
    this.milliseconds = 0,
    this.endpoint = '',
    this.downloaded = 0,
    this.failure = '',
  });
  final CoreTrafficStatus status;
  final String code;
  final bool tcp, udp, udpTested;
  final int milliseconds;

  /// After a failure: plain TCP check of the server address from this device
  /// (reachable, refused, timeout, unreachable, unresolved; '' = not checked).
  final String endpoint;

  /// Bytes of the transfer check (FR-SNI); 0 when it did not run.
  final int downloaded;

  /// What went wrong in the last failed step, as the core names it
  /// ([coreFailureKinds]; '' = none or unknown). A failed connection keeps
  /// it instead of collapsing into `connection_failed` alone.
  final String failure;
}

/// The failure kinds the core worker reports (native/mihomo/probe).
const coreFailureKinds = {
  'reality_auth',
  'xhttp',
  'certificate',
  'tls_record',
  'tls_remote',
  'eof',
  'tls',
  'timeout',
  'dial',
  'vless',
  'transport',
  'transfer',
  'udp',
};

abstract interface class CoreProbeTransport {
  /// null runs the same fixed targets directly as controls, never a fallback.
  /// [directInterface] makes the core bypass an active device VPN.
  Future<CoreTrafficCheck> probe(
    Map<String, Object?>? proxy,
    CancellationToken cancellation, {
    required bool udp,
    String directInterface = '',
    bool download = false,
  });
}

enum ConnectionCheckStatus {
  working,
  failed,
  networkProblem,
  notTested,
  cancelled,
}

/// Where an unsuccessful check stopped, in the order a check runs: the
/// control destinations straight from this network, the server address,
/// the handshake with the server (REALITY, TLS, VLESS), the 100 KB
/// transfer, UDP.
enum ConnectionCheckStep { controls, endpoint, handshake, transfer, udp }

/// Core failure kinds of a server that was not reached at all.
const _endpointFailures = {'timeout', 'unreachable', 'refused', 'unresolved'};

final class ConnectionCheck {
  const ConnectionCheck({
    required this.status,
    required this.code,
    required this.at,
    this.traffic,
    this.networkIdentity = '',
  });
  final ConnectionCheckStatus status;
  final String code, networkIdentity;
  final DateTime at;
  final CoreTrafficCheck? traffic;

  /// The step this check stopped at; null when it worked, was stopped or
  /// never reached the network (no server access, busy, no core).
  ConnectionCheckStep? get failedStep {
    if (status == ConnectionCheckStatus.working ||
        status == ConnectionCheckStatus.cancelled) {
      return null;
    }
    if (code == 'control_failed' || code == 'target_unavailable') {
      return ConnectionCheckStep.controls;
    }
    final t = traffic;
    if (t == null || t.status == CoreTrafficStatus.success) return null;
    if (code == 'endpoint_unreachable' ||
        _endpointFailures.contains(t.endpoint) ||
        t.failure == 'dial') {
      return ConnectionCheckStep.endpoint;
    }
    if (code == 'transfer_cut' || t.failure == 'transfer') {
      return ConnectionCheckStep.transfer;
    }
    if (t.failure == 'udp') return ConnectionCheckStep.udp;
    if (!t.tcp &&
        (t.failure.isNotEmpty || t.status == CoreTrafficStatus.failed)) {
      return ConnectionCheckStep.handshake;
    }
    return null;
  }

  /// TCP went through the server and only the UDP DNS check through it did
  /// not answer: a warning, not a failure of the settings or a provider's
  /// limit (owner's decision 2026-12-03). The server's network may not let
  /// UDP to public DNS out, or a new connection on a mobile network was
  /// slow; no setting of the connection changes that.
  bool get onlyUdpFailed =>
      status == ConnectionCheckStatus.failed &&
      failedStep == ConnectionCheckStep.udp;

  /// The server answered as REALITY or TLS does to wrong keys, SNI or
  /// target: the settings explain this failure, a provider's limit does
  /// not, however many checks went to the server before it.
  bool get settingsRejected => _settingsFailures.contains(traffic?.failure);
  static const _settingsFailures = {'reality_auth', 'certificate'};

  /// A failure a provider's temporary limit explains better than the
  /// settings (owner's reports, 2026-12-03: it passed by itself minutes
  /// later): the server address answers from this network but the VPN
  /// handshake times out. Wrong keys, SNI or target end otherwise (REALITY
  /// hands such a client to the target: an authentication or TLS error).
  /// UDP alone failing is no such sign ([onlyUdpFailed]).
  bool get looksLimited {
    if (status != ConnectionCheckStatus.failed) return false;
    final t = traffic;
    if (t == null) return false;
    return failedStep == ConnectionCheckStep.handshake &&
        t.endpoint == 'reachable' &&
        t.failure == 'timeout';
  }
}

/// Shared policy for automatic checks, manual checks and upgrade comparisons.
final class ConnectionProbeEngine {
  ConnectionProbeEngine({
    required this.core,
    required this.network,
    required this.controls,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;
  final CoreProbeTransport core;
  final IpProbeTransport network;
  final List<IpControl> controls;
  final DateTime Function() clock;

  /// How long passed control probes vouch for their network: checks in a row
  /// do not probe ten control addresses again each time.
  static const healthyFor = Duration(seconds: 60);
  ({String network, DateTime at})? _healthy;
  bool _running = false;
  final _waitQueue = <Completer<void>>[];
  Future<ConnectionCheck> check(
    Map<String, Object?> proxy,
    CancellationToken token, {
    bool udp = true,

    /// Also transfer 100 KB through [proxy]: a cut after the first kilobytes
    /// is a failure, not a working connection.
    bool download = false,
  }) async {
    var identity = '';
    ConnectionCheck result(
      ConnectionCheckStatus status,
      String code, [
      CoreTrafficCheck? traffic,
    ]) => ConnectionCheck(
      status: status,
      code: code,
      traffic: traffic,
      networkIdentity: identity,
      at: clock().toUtc(),
    );
    if (_running) {
      final wait = Completer<void>();
      _waitQueue.add(wait);
      try {
        await token.bind(wait.future);
      } catch (_) {
        _waitQueue.remove(wait);
        rethrow;
      }
    }
    _running = true;
    final deadline = Timer(const Duration(seconds: 65), token.cancel);
    try {
      final before = await token.bind(network.network());
      identity = before.identity;
      // A probe through the device VPN would describe the VPN, not this network.
      if (!before.measuresDevice) {
        return result(ConnectionCheckStatus.networkProblem, 'vpn_active');
      }
      final direct = before.vpn ? before.directInterface : '';
      Future<void> sameNetwork() async {
        token.check();
        final current = await token.bind(network.network());
        if (!current.measuresDevice || current.identity != identity) {
          throw const FormatException('network_changed');
        }
      }

      Future<bool> probeControls() async {
        final targets = controls
            .where((c) => c.target.address.family == IpFamily.ipv4)
            .take(10)
            .toList();
        if (targets.length < 10) return false;
        var reached = 0;
        for (var i = 0; i < targets.length; i += 3) {
          await sameNetwork();
          final values = await Future.wait(
            targets
                .skip(i)
                .take(3)
                .map(
                  (control) => network.probe(
                    control.target,
                    before,
                    const Duration(seconds: 2),
                    token,
                  ),
                ),
          );
          reached += values.where((v) => v.reachable).length;
        }
        return reached >= 9;
      }

      Future<bool> healthy() async {
        final last = _healthy, now = clock();
        // An unnamed network may be any network: it is never vouched for.
        if (last != null &&
            identity.isNotEmpty &&
            last.network == identity &&
            !now.isBefore(last.at) &&
            now.difference(last.at) < healthyFor) {
          return true;
        }
        _healthy = null;
        if (!await probeControls()) return false;
        _healthy = (network: identity, at: clock());
        return true;
      }

      if (!await healthy()) {
        return result(ConnectionCheckStatus.networkProblem, 'control_failed');
      }
      await sameNetwork();
      final traffic = await core.probe(
        proxy,
        token,
        udp: udp,
        directInterface: direct,
        download: download,
      );
      await sameNetwork();
      if (traffic.status == CoreTrafficStatus.success) {
        return result(ConnectionCheckStatus.working, 'connected', traffic);
      }
      if (traffic.status == CoreTrafficStatus.notTested) {
        return result(ConnectionCheckStatus.notTested, traffic.code, traffic);
      }
      if (traffic.status == CoreTrafficStatus.cancelled) {
        return result(ConnectionCheckStatus.cancelled, 'cancelled', traffic);
      }
      // A failure counts only on an independently healthy network with the
      // same destinations reachable directly. Neither touches the server: a
      // second probe through it would be one more handshake a provider limit
      // counts (owner's decision 2026-12-03), so one failure is the answer.
      if (!await healthy()) {
        return result(
          ConnectionCheckStatus.networkProblem,
          'control_failed',
          traffic,
        );
      }
      final control = await core.probe(
        null,
        token,
        udp: udp,
        directInterface: direct,
      );
      await sameNetwork();
      if (control.status != CoreTrafficStatus.success) {
        _healthy = null;
        return result(
          ConnectionCheckStatus.networkProblem,
          'target_unavailable',
          traffic,
        );
      }
      // Healthy network, reachable controls, but the server address itself
      // does not answer: the address is blocked on this network, not the settings.
      if (traffic.status == CoreTrafficStatus.failed &&
          const {'timeout', 'unreachable'}.contains(traffic.endpoint)) {
        return result(
          ConnectionCheckStatus.failed,
          'endpoint_unreachable',
          traffic,
        );
      }
      return result(
        traffic.status == CoreTrafficStatus.failed
            ? ConnectionCheckStatus.failed
            : ConnectionCheckStatus.notTested,
        traffic.code,
        traffic,
      );
    } on FormatException catch (error) {
      return result(
        ConnectionCheckStatus.networkProblem,
        error.message == 'network_changed'
            ? 'network_changed'
            : 'control_failed',
      );
    } catch (_) {
      return result(
        token.isCancelled
            ? ConnectionCheckStatus.cancelled
            : ConnectionCheckStatus.notTested,
        token.isCancelled ? 'cancelled' : 'runtime_unavailable',
      );
    } finally {
      deadline.cancel();
      _running = false;
      if (_waitQueue.isNotEmpty) {
        _waitQueue.removeAt(0).complete();
      }
    }
  }
}
