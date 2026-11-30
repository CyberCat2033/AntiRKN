import 'dart:convert';
import 'package:antirkn_domain/antirkn_domain.dart';

Map<String, Object?> adoptionSpec(String protocol, Map snapshot, String host) {
  final row = protocol == 'vless' ? snapshot['row'] as Map : snapshot;
  final values = row['values'] as Map? ?? {};
  final port = protocol == 'vless'
      ? row['port'] as int
      : protocol == 'awg'
      ? int.parse('${values['ListenPort']}')
      : values['port'] as int;
  final name = '${row[protocol == 'vless' ? 'remark' : 'name'] ?? ''}'.trim();
  final spec = <String, Object?>{
    'id': newVpnId(),
    'name': name.isEmpty ? '${protocol.toUpperCase()} · $port' : name,
    'enabled': row[protocol == 'vless' ? 'enable' : 'active'] == true,
    'deleted': false,
    'port': port,
    'externalPort': row['externalPort'] as int? ?? port,
    'endpoint': host,
    'adoption': {
      'sourceId': '${row['id']}',
      'observedHash': snapshot['fingerprint'],
    },
  };
  if (protocol == 'vless') {
    final raw = row['streamSettings'];
    final stream = (raw is String ? jsonDecode(raw) : raw) as Map? ?? {};
    spec.addAll({
      'transport': stream['network'] ?? 'tcp',
      'security': stream['security'] ?? 'none',
    });
  } else if (protocol == 'awg') {
    spec.addAll({
      'pool': row['pool'] ?? '',
      'pool6': row['pool6'] ?? '',
      'mtu': int.tryParse('${values['MTU']}') ?? 1280,
      'keepalive': 0,
    });
  } else {
    final hosts = (row['hosts'] as List).whereType<Map>();
    if (hosts.isEmpty) throw const FormatException('vpn_adoption_unsupported');
    spec.addAll({
      'domain': hosts.first['domain'],
      'endpoint': hosts.first['domain'],
      for (final key in ['listen', 'quic', 'outbound', 'socksAddress'])
        key: values[key],
    });
  }
  return spec;
}
