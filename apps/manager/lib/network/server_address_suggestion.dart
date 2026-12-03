import 'package:flutter/widgets.dart';
import 'network_controller.dart';

/// Fills the address field of a new resource from the server's inventory:
/// the listen address of a VLESS inbound or TrustTunnel endpoint and the
/// AmneziaWG endpoint (owner 2026-12-03).
///
/// The field takes [suggest] as soon as the inventory has it and follows the
/// inventory until the person edits the field; while [suggest] has nothing,
/// the field keeps its initial value (0.0.0.0 for a listener). Create it
/// before a `ListenPortAssist` on the same field, so the first port is picked
/// for the suggested address.
final class ServerAddressSuggestion {
  ServerAddressSuggestion({
    required this.network,
    required this.field,
    required this.suggest,
  }) : _suggested = field.text.trim() {
    _apply();
    network.addListener(_apply);
  }

  final NetworkController network;
  final TextEditingController field;

  /// The address the inventory suggests now, or null.
  final String? Function() suggest;
  String _suggested;
  bool _edited = false;

  /// The person typed or picked an address: it stays as it is.
  void edited() => _edited = true;

  void _apply() {
    final text = field.text.trim();
    if (_edited || text != _suggested) return;
    final host = suggest();
    if (host == null || host == text) return;
    field.text = _suggested = host;
  }

  void dispose() => network.removeListener(_apply);
}
