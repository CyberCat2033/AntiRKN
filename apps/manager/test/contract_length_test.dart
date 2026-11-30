import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_domain/src/runner_contract.g.dart' show runnerSchema;
import 'package:antirkn_domain/src/vless_contract.g.dart';
import 'package:flutter_test/flutter_test.dart';

/// Schema lengths count code points on both sides: Python's len() on the
/// runner, String.runes here.
void main() {
  const astral = '\u{1F600}'; // One code point, two UTF-16 units.
  final limit =
      (runnerSchema['request'] as Map)['properties']['payload']['maxLength']
          as int;

  Map<String, Object?> plan(String payload) => {
    'version': 1,
    'action': 'tt_certificate_plan',
    'payload': payload,
  };

  for (final (name, unit) in [
    ('ASCII', 'a'),
    ('Cyrillic', 'ж'),
    ('beyond the BMP', astral),
  ]) {
    test('a $name payload is accepted up to the limit in code points', () {
      expect(() => validateRunnerRequest(plan(unit * limit)), returnsNormally);
      expect(
        () => validateRunnerRequest(plan(unit * (limit + 1))),
        throwsFormatException,
      );
    });
  }

  test('an empty payload is within the limit', () {
    expect(() => validateRunnerRequest(plan('')), returnsNormally);
  });

  test('resource names count code points too', () {
    final rule = {'type': 'string', 'minLength': 1, 'maxLength': 128};
    expect(() => validateVlessSchema(astral * 128, rule), returnsNormally);
    expect(
      () => validateVlessSchema(astral * 129, rule),
      throwsFormatException,
    );
    expect(() => validateVlessSchema('', rule), throwsFormatException);
  });
}
