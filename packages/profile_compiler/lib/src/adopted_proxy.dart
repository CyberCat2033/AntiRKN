import 'package:antirkn_domain/antirkn_domain.dart';
import 'prepared_proxy.dart';
import 'proxy_name.dart';

PreparedProxy adoptedProxy(
  VpnWorkspace workspace,
  String userId,
  Map spec,
  Map observation,
  Map client,
  Map<String, String> serverNames,
) {
  final base = Map<String, Object?>.from(observation['proxy'] as Map);
  final reality = base['reality-opts'];
  if (reality is Map) {
    base['reality-opts'] = <String, Object?>{
      ...Map<String, Object?>.from(reality),
      // Xray 26.7+ accepts the hybrid key share and some REALITY targets now
      // require it. Mihomo otherwise removes it from the ClientHello.
      'support-x25519mlkem768': true,
    };
  }
  final xhttp = base['xhttp-opts'];
  if (xhttp is Map) {
    final cleaned = Map<String, Object?>.from(xhttp);
    final reuse = cleaned['reuse-settings'];
    if (reuse is Map) {
      final cleanedReuse = Map<String, Object?>.from(reuse);
      if (cleanedReuse['max-concurrency'] is String &&
          (cleanedReuse['max-concurrency'] as String).trim().isEmpty) {
        cleanedReuse['max-concurrency'] = '0';
      }
      if (cleanedReuse['max-connections'] is String &&
          (cleanedReuse['max-connections'] as String).trim().isEmpty) {
        cleanedReuse['max-connections'] = '3';
      }
      cleanedReuse.removeWhere((k, v) => v is String && v.trim().isEmpty);
      cleaned['reuse-settings'] = cleanedReuse;
    }
    cleaned.removeWhere(
      (k, v) =>
          !const {'host', 'path', 'mode'}.contains(k) &&
          v is String &&
          v.trim().isEmpty,
    );
    base['xhttp-opts'] = cleaned;
  }
  final proxy = PreparedProxy(
    imported: true,
    identity: AccessIdentity(
      id: spec['id'] as String,
      userId: userId,
      active: true,
      confirmed: true,
    ),
    fields: {
      ...base,
      'name': clientProxyName(
        workspace,
        userId,
        spec['id'] as String,
        serverNames,
      ),
      'server': spec['endpoint'],
      'port': spec['externalPort'],
      if (base['type'] == 'vless') 'uuid': client['uuid'],
      if (base['type'] == 'trusttunnel') ...{
        'username': client['username'],
        'password': client['password'],
      },
      // TLS of an adopted inbound (TrustTunnel, VLESS over TLS) without a
      // fingerprint of its own speaks as a browser too; REALITY has one.
      if (base['type'] == 'trusttunnel' ||
          (base['type'] == 'vless' && base['tls'] == true))
        'client-fingerprint':
            base['client-fingerprint'] ?? defaultClientFingerprint,
      if (base['type'] == 'wireguard') ...{
        'ip': client['address'],
        if (client['address6'] != null && client['address6'] != '')
          'ipv6': client['address6'],
        'private-key': client['privateKey'],
        'pre-shared-key': client['presharedKey'],
        'persistent-keepalive': 0,
      },
    },
  );
  proxy.validate();
  return proxy;
}
