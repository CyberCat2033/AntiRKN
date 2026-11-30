import 'dart:convert';
import 'dart:io';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final corpus =
      jsonDecode(
            File(
              '../../schemas/fixtures/tls-scan-targets.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  final accept = (corpus['accept']! as List).cast<String>();
  final reject = (corpus['reject']! as List).cast<String>();

  test('shared corpus: TlsScanTarget decides like the Go scanner', () {
    for (final ip in accept) {
      expect(
        IpAddress.parse(ip).isGloballyReachableUnicast,
        isTrue,
        reason: ip,
      );
      expect(() => TlsScanTarget(ip, 443), returnsNormally, reason: ip);
    }
    for (final ip in reject) {
      expect(
        IpAddress.parse(ip).isGloballyReachableUnicast,
        isFalse,
        reason: ip,
      );
      expect(
        () => TlsScanTarget(ip, 443),
        throwsA(isA<FormatException>()),
        reason: ip,
      );
    }
  });

  test('a mapped address is sent in the form the native scanner takes', () {
    // Go's check() refuses an IPv4-mapped IPv6 string for the whole batch.
    expect(TlsScanTarget('::ffff:8.8.8.8', 443).toJson()['ip'], '8.8.8.8');
    for (final ip in accept) {
      final sent = TlsScanTarget(ip, 443).toJson()['ip']! as String;
      expect(IpAddress.parse(sent).unmapped.canonical, sent, reason: ip);
    }
  });

  test('suggestion category stays conservative', () {
    expect(IpAddress.parse('192.31.196.1').category, IpCategory.special);
    expect(IpAddress.parse('2002::1').category, IpCategory.special);
  });
}
