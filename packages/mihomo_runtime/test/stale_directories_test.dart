import 'dart:io';

import 'package:antirkn_mihomo_runtime/antirkn_mihomo_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('old worker directories go, recent and foreign ones stay', () async {
    final root = await Directory.systemTemp.createTemp('sweep-test-');
    addTearDown(() => root.delete(recursive: true));
    final old = await Directory('${root.path}/antirkn-mihomo-1').create();
    await File('${old.path}/request.json').writeAsString('{}');
    final recent = await Directory('${root.path}/antirkn-mihomo-2').create();
    final foreign = await Directory('${root.path}/other-1').create();
    final target = await Directory('${root.path}/target').create();
    final link = await Link(
      '${root.path}/antirkn-mihomo-link',
    ).create(target.path);
    final removed = await sweepStaleWorkerDirectories(
      temporary: root,
      age: const Duration(minutes: 10),
      // Both worker directories were just created: an hour later they are
      // old. The recent one is checked against the real time below.
      now: DateTime.now().add(const Duration(hours: 1)),
    );
    expect(removed, 2);
    expect(old.existsSync(), isFalse);
    expect(foreign.existsSync(), isTrue);
    // A link is never followed or removed.
    expect(link.existsSync(), isTrue);
    expect(target.existsSync(), isTrue);
    await Directory(recent.path).create();
    expect(
      await sweepStaleWorkerDirectories(temporary: root),
      0,
      reason: 'a directory younger than the age is a running check',
    );
    expect(recent.existsSync(), isTrue);
  });
}
