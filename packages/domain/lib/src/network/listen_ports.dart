import '../server_inventory.dart';
import 'ip_address.dart';

/// A TCP port held on a server: by a listening socket, or by a resource that
/// is saved but not applied yet. `*` is a dual-stack wildcard, as `ss` shows
/// it.
typedef HeldPort = ({String address, int port});

/// The ports a new VLESS inbound or TrustTunnel endpoint is offered, in order.
const preferredListenPorts = [443, 8443];

/// Whether a TCP listener on [held] keeps a new one on [wanted] from binding.
/// A wanted `::` binds both families, as the runner checks it; an address
/// that does not parse is treated as overlapping.
bool listenAddressesOverlap(String held, String wanted) {
  if (held == '*' || wanted == '*' || wanted == '::') return true;
  final h = IpAddress.tryParse(held.split('%').first);
  final w = IpAddress.tryParse(wanted.split('%').first);
  if (h == null || w == null) return true;
  if (h.family != w.family) return false;
  final any = h.family == IpFamily.ipv4 ? '0.0.0.0' : '::';
  return h.canonical == any || w.canonical == any || h.canonical == w.canonical;
}

/// Whether [port] on [listen] is known to be taken. Unknown is not busy: the
/// runner checks the binding again before applying.
bool listenPortBusy(String listen, int port, Iterable<HeldPort> held) => held
    .any((h) => h.port == port && listenAddressesOverlap(h.address, listen));

/// The first of [preferredListenPorts] free on [listen], or null when all of
/// them are taken and the person chooses the port.
int? freeListenPort(String listen, Iterable<HeldPort> held) => [
  for (final port in preferredListenPorts)
    if (!listenPortBusy(listen, port, held)) port,
].firstOrNull;

/// TCP ports held on a server: the listening sockets [software] observed and
/// the enabled VLESS or TrustTunnel [resources] saved for it. The resource
/// being edited ([own]) is left out with whatever socket it may hold itself.
List<HeldPort> heldTcpPorts({
  ServerSoftwareInventory? software,
  Iterable<Map<String, Object?>> resources = const [],
  Map<String, Object?>? own,
}) {
  HeldPort? of(Map<String, Object?> spec) =>
      switch ((spec['listen'], spec['port'])) {
        // Xray and TrustTunnel listen on `::` in both families.
        (final String listen, final int port) => (
          address: listen == '::' ? '*' : listen,
          port: port,
        ),
        _ => null,
      };
  final self = own == null ? null : of(own);
  return [
    for (final group in software?.sockets ?? const <SocketInventory>[])
      if (group.protocol == SocketProtocol.tcp)
        for (final socket
            in group.result.value ?? const <ServerSocketObservation>[])
          if (self == null ||
              socket.port != self.port ||
              !listenAddressesOverlap(socket.address, self.address))
            (address: socket.address, port: socket.port),
    for (final spec in resources)
      if (spec['enabled'] == true &&
          spec['deleted'] != true &&
          (own == null || spec['id'] != own['id']))
        ?of(spec),
  ];
}
