import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/widgets.dart';
import '../l10n/app_localizations.dart';

/// The listen port of a VLESS inbound or TrustTunnel endpoint form.
///
/// A new resource gets the first of [preferredListenPorts] free on the chosen
/// address, picked again whenever the address changes, until the person types
/// a port of their own; with every preferred port taken the field stays empty.
/// A port known to be taken on the address is shown as the field's error. The
/// runner still checks the binding before applying.
final class ListenPortAssist {
  ListenPortAssist({
    required this.listen,
    required this.port,
    required this.held,
    required this.automatic,
    required this.onChanged,
  }) {
    _text = listen.text;
    listen.addListener(_listenChanged);
    if (automatic) _fill();
  }

  final TextEditingController listen, port;

  /// What holds TCP ports on the server, without the edited resource itself.
  final List<HeldPort> held;

  /// Called when the address changed, so the port and its error redraw.
  final VoidCallback onChanged;

  /// The port follows the address; false once the person typed a port.
  bool automatic;
  String _address = '';
  String _text = '';

  /// The trimmed listen address, or null while it is not an IP address yet.
  String? get _listen {
    final value = listen.text.trim();
    return IpAddress.tryParse(value.split('%').first) == null ? null : value;
  }

  void _fill() {
    final address = _listen;
    if (address == null || address == _address) return;
    _address = address;
    port.text = '${freeListenPort(address, held) ?? ''}';
  }

  void _listenChanged() {
    if (listen.text == _text) return; // Selection or focus only.
    _text = listen.text;
    if (automatic) _fill();
    onChanged();
  }

  /// The person edited the port field: it no longer follows the address.
  void typed() => automatic = false;

  String? error(AppLocalizations l) {
    final address = _listen;
    if (address == null) return null;
    final text = port.text.trim();
    if (text.isEmpty) return automatic ? l.vpnPreferredPortsBusy : null;
    final value = int.tryParse(text);
    return value != null && listenPortBusy(address, value, held)
        ? l.vpnPortTaken
        : null;
  }

  void dispose() => listen.removeListener(_listenChanged);
}
