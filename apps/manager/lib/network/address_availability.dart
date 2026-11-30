import 'package:antirkn_domain/antirkn_domain.dart';

import 'ip_diagnostics_controller.dart';

/// What the address sheet says about one external address.
enum IpAvailability {
  /// The run in progress probes this address now.
  checking,
  reachable,

  /// The connection was lost after this address and the controls confirm it.
  blocked,

  /// Refused, TLS or protocol error, or a connection loss the controls do not
  /// confirm: something answered, but not cleanly.
  problem,
  unreachable,

  /// A measurement exists but is older than [AddressAvailability.staleAfter].
  stale,
  untested,

  /// Diagnostics check only public IPv4 addresses.
  unsupported,
}

final class AddressAvailability {
  const AddressAvailability(this.state, {this.measurement, this.checkingSince});

  /// Blocking changes within days; an older verdict is shown as such.
  static const staleAfter = Duration(days: 7);

  final IpAvailability state;
  final IpMeasurement? measurement;
  final DateTime? checkingSince;
}

/// IP diagnostics of one server, for the shared address sheet. Results are
/// those of this device: diagnostics run here, never on the server.
class AddressDiagnostics {
  AddressDiagnostics({
    required this.controller,
    required this.profile,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final IpDiagnosticsController controller;

  /// The saved connection while the server's vault is open.
  final SshProfile? Function() profile;
  final DateTime Function() clock;

  /// The diagnosable external addresses among [choices], if any.
  ServerIpDiagnostics? server(Iterable<AddressChoice> choices) {
    final saved = profile();
    if (saved == null) return null;
    final server = ServerIpDiagnostics(saved, [
      for (final choice in choices)
        if (choice.address.addressClass == AddressClass.external)
          choice.address,
    ]);
    return server.addresses.isEmpty ||
            server.addresses.length > IpDiagnosticEngine.maxTargets
        ? null
        : server;
  }

  /// Null for internal addresses: reaching them from outside means nothing.
  AddressAvailability? of(ServerIpDiagnostics? server, AddressChoice choice) {
    if (choice.address.addressClass != AddressClass.external) return null;
    if (server == null || !server.addresses.contains(choice.host)) {
      return const AddressAvailability(IpAvailability.unsupported);
    }
    final measurement = controller.latestFor(server, choice.host);
    final checkingSince = controller.checkingSince(server, choice.host);
    if (checkingSince != null) {
      return AddressAvailability(
        IpAvailability.checking,
        measurement: measurement,
        checkingSince: checkingSince,
      );
    }
    if (measurement == null) {
      return const AddressAvailability(IpAvailability.untested);
    }
    final result = measurement.result;
    final IpAvailability state;
    if (clock().difference(measurement.at) > AddressAvailability.staleAfter) {
      state = IpAvailability.stale;
    } else if (result.connectionLost) {
      state = result.strong ? IpAvailability.blocked : IpAvailability.problem;
    } else {
      state = switch (result.status) {
        IpProbeStatus.reachable => IpAvailability.reachable,
        IpProbeStatus.refused ||
        IpProbeStatus.tlsError ||
        IpProbeStatus.protocolError => IpAvailability.problem,
        IpProbeStatus.timeout ||
        IpProbeStatus.unavailable => IpAvailability.unreachable,
        null => IpAvailability.untested,
      };
    }
    return AddressAvailability(state, measurement: measurement);
  }

  /// When this device last measured any of the server's addresses.
  DateTime? lastChecked(ServerIpDiagnostics? server) {
    if (server == null) return null;
    DateTime? newest;
    for (final ip in server.addresses) {
      final at = controller.latestFor(server, ip)?.at;
      if (at != null && (newest == null || at.isAfter(newest))) newest = at;
    }
    return newest;
  }

  /// This server's run is in progress.
  bool running(ServerIpDiagnostics? server) =>
      server != null && controller.busy && controller.serverKey == server.key;
}
