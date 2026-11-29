import 'package:flutter_test/flutter_test.dart';

/// Frames with real time between them, then a settle: a workspace does real
/// I/O (isolated database opens, backup crypto) that fake time never runs.
Future<void> settleWorkspace(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

/// Pumps with real time until [done] holds, then settles.
///
/// Real work takes longer than [settleWorkspace] on a loaded CI runner; until
/// it ends a progress indicator keeps animating and `pumpAndSettle` times out.
Future<void> settleWorkspaceUntil(
  WidgetTester tester,
  bool Function() done,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  await settleWorkspace(tester);
}
