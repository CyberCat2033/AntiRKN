import 'dart:io';

import 'package:antirkn_profile_compiler/antirkn_profile_compiler.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'support/fixtures.dart';

/// The base config the app ships and the README offers for download.
void main() {
  final template = File(
    '../../apps/manager/assets/templates/default.yml',
  ).readAsStringSync();
  const compiler = ProfileCompiler();

  // Names as the app generates them; the user name contains "awg".
  PreparedProxy named(String id, String type, String name) {
    final node = fixtureNode(id, type);
    return PreparedProxy(
      identity: node.identity,
      fields: {...node.fields, 'name': name},
    );
  }

  final vless = named('a', 'vless', 'VLESS-Awgust_NL');
  final tt = named('b', 'trusttunnel', 'TrustTunnel-Awgust_FI');
  final awg = named('c', 'wireguard', 'AmneziaWG-Awgust_DE');

  final cases = {
    'all three': ([vless, tt, awg], [tt.name, vless.name], [awg.name]),
    'VLESS only': ([vless], [vless.name], <String>[]),
    'TrustTunnel only': ([tt], [tt.name], <String>[]),
    'AmneziaWG only': ([awg], <String>[], [awg.name]),
  };
  for (final MapEntry(key: label, value: (nodes, fast, reserve))
      in cases.entries) {
    test('$label: a profile without diagnostics', () {
      final result = compiler.compile(
        template: template,
        userId: 'user-a',
        accesses: nodes,
      );
      expect(result.diagnostics, isEmpty);
      expect(result.yaml, isNotNull);
      final groups = {for (final g in result.groups) g.name: g};
      expect(groups['Fast_Nodes']!.members, fast);
      expect(groups['AmneziaWG']!.members, reserve);
      expect(groups['Fallback']!.members, ['Fast_Nodes', 'AmneziaWG']);
      // An empty subgroup rejects instead of sending traffic direct.
      if (fast.isEmpty) expect(groups['Fast_Nodes']!.fallback, 'REJECT');
      if (reserve.isEmpty) expect(groups['AmneziaWG']!.fallback, 'REJECT');
    });
  }

  test('carries no proxies and ends with the main group', () {
    final root = loadYaml(template) as YamlMap;
    expect(root['proxies'], isEmpty);
    expect((root['rules'] as YamlList).last, 'MATCH,Fallback');
  });
}
