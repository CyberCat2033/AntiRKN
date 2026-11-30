import 'package:antirkn_manager/runner/idempotent_retry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<String?> run(
    List<Object?> script, {
    Set<String> busy = const {'busy'},
    Duration budget = const Duration(seconds: 5),
    bool Function()? stopped,
    List<int>? attempts,
    Future<void> Function()? beforeRetry,
  }) {
    var n = 0;
    return retryIdempotent<String>(
      attempt: (cleanup) async {
        attempts?.add(n);
        final step = script[n < script.length ? n : script.length - 1];
        n++;
        if (step is Exception) throw step;
        return step as String?;
      },
      transient: busy.contains,
      attemptLimit: const Duration(seconds: 1),
      pause: Duration.zero,
      until: DateTime.now().add(budget),
      stopped: stopped,
      beforeRetry: beforeRetry,
    );
  }

  test(
    'a lost reply is asked again and the retry answer is returned',
    () async {
      var reconnects = 0;
      final answer = await run([
        Exception('lost'),
        null,
        'ok',
      ], beforeRetry: () async => reconnects++);
      expect(answer, 'ok');
      expect(reconnects, 2);
    },
  );

  test('permanent busy ends with no answer once the budget is spent', () async {
    final attempts = <int>[];
    final answer = await run(
      ['busy'],
      budget: const Duration(milliseconds: 30),
      attempts: attempts,
    );
    expect(answer, isNull);
    expect(attempts.length, greaterThan(1));
  });

  test('an exhausted budget asks exactly once', () async {
    final attempts = <int>[];
    final answer = await run(
      ['busy'],
      budget: Duration.zero,
      attempts: attempts,
    );
    expect(answer, isNull);
    expect(attempts, [0]);
  });

  test('a stopped diagnostics session does not ask again', () async {
    final attempts = <int>[];
    final answer = await run(
      ['busy', 'ok'],
      stopped: () => true,
      attempts: attempts,
    );
    expect(answer, isNull);
    expect(attempts, [0]);
  });

  test('a failing reconnect does not end the retries', () async {
    final answer = await run([
      'busy',
      'ok',
    ], beforeRetry: () async => throw Exception('offline'));
    expect(answer, 'ok');
  });

  test('each attempt gets its own token, cancelled at the limit', () async {
    final fresh = <bool>[];
    final cancelledAtEnd = <bool>[];
    final answer = await retryIdempotent<String>(
      attempt: (cleanup) async {
        fresh.add(!cleanup.isCancelled);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        cancelledAtEnd.add(cleanup.isCancelled);
        return fresh.length == 1 ? null : 'ok';
      },
      transient: (_) => false,
      attemptLimit: const Duration(milliseconds: 10),
      pause: Duration.zero,
      until: DateTime.now().add(const Duration(seconds: 5)),
    );
    expect(answer, 'ok');
    expect(fresh, [true, true]);
    expect(cancelledAtEnd, [true, true]);
  });
}
