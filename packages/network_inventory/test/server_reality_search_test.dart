import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter_test/flutter_test.dart';

/// A runner that answers from a script; null is "cannot be reached".
final class _Server implements RealitySearchServer {
  _Server(this.answers);
  final List<Map<String, dynamic>? Function(Map<String, Object?>?)> answers;
  final calls = <String>[];
  final cancelled = <String>[];

  Map<String, dynamic>? _next(String call, [Map<String, Object?>? request]) {
    calls.add(call);
    return answers.isEmpty ? null : answers.removeAt(0)(request);
  }

  @override
  Future<Map<String, dynamic>?> start(
    Map<String, Object?> request,
    CancellationToken token,
  ) async => _next('start', request);

  @override
  Future<Map<String, dynamic>?> read(
    String id,
    CancellationToken token,
  ) async => _next('read');

  @override
  Future<void> cancel(String id) async => cancelled.add(id);
}

Map<String, Object?> _probe(String ip, {String sni = ''}) => {
  'ip': ip,
  'port': 443,
  'sni': sni,
  'reach': 'ok',
  'tls': 'ok',
  'tcpMs': 10,
  'tlsMs': 20,
  'version': '1.3',
  'alpn': 'h2',
  'group': 'X25519',
  'certificate': {
    'names': ['a.example'],
    'namesTotal': 1,
    'commonName': 'a.example',
    'issuer': 'CA',
    'notBefore': 1767225600,
    'notAfter': 1830297600,
    'verify': sni.isEmpty ? 'chain_only' : 'valid',
  },
  'dns': sni.isEmpty ? '' : 'match',
};

void main() {
  final plan = RealitySearchPlan.explicit([
    '203.0.114.10',
    '203.0.114.11',
  ], server: '203.0.114.1');

  Map<String, dynamic> answer(
    String phase, {
    String code = '',
    int processed = 0,
    List<Object?> discoveries = const [],
    List<Object?> pairs = const [],
    List<Object?> repeats = const [],
  }) => {
    'version': 1,
    'id': 'a' * 32,
    'plan': plan.toJson(),
    'network': 'server',
    'startedAt': '2026-12-02T10:00:00Z',
    'phase': phase,
    'code': code,
    'processed': processed,
    'total': 2,
    'discoveries': discoveries,
    'pairs': pairs,
    'repeats': repeats,
  };

  test('a server search starts once, reads to the end and keeps '
      'reading while the runner cannot be reached', () async {
    Map<String, Object?>? sent;
    final server = _Server([
      (r) {
        sent = r;
        return answer('discovery');
      },
      (_) => null,
      (_) => answer(
        'done',
        code: 'done',
        processed: 1,
        discoveries: [_probe('203.0.114.10')],
        pairs: [_probe('203.0.114.10', sni: 'a.example')],
        repeats: [_probe('203.0.114.10', sni: 'a.example')],
      ),
    ]);
    final search = ServerRealitySearch(server: server, poll: Duration.zero);
    final codes = <String>[];
    final state = await search.run(
      'a' * 32,
      plan,
      CancellationToken(),
      (s) => codes.add(s.code),
      pace: RealitySearchPace.fast,
    );
    expect(server.calls, ['start', 'read', 'read']);
    expect(sent?['concurrency'], RealitySearchPacing.fast.limits.concurrency);
    expect(sent?['plan'], plan.toJson());
    expect(codes, ['', 'server_waiting', 'done']);
    expect(state.phase, RealitySearchPhase.done);
    expect(state.networkIdentity, realityServerNetwork);
    expect(state.candidates(DateTime.utc(2026, 12, 2)).single.suitable, isTrue);
  });

  test('an attached search is read, not started again', () async {
    final server = _Server([(_) => answer('cancelled', code: 'cancelled')]);
    final state = await ServerRealitySearch(
      server: server,
      poll: Duration.zero,
    ).run('a' * 32, plan, CancellationToken(), (_) {}, attach: true);
    expect(server.calls, ['read']);
    expect(state.phase, RealitySearchPhase.cancelled);
  });

  test('a refusal or a lost search fails with its code', () async {
    for (final code in ['server_refused', 'search_missing']) {
      final server = _Server([
        (_) => {'phase': 'failed', 'code': code},
      ]);
      final state = await ServerRealitySearch(
        server: server,
        poll: Duration.zero,
      ).run('a' * 32, plan, CancellationToken(), (_) {});
      expect((state.phase, state.code), (RealitySearchPhase.failed, code));
    }
  });

  test(
    'a cancelled token only stops following: the last state stays',
    () async {
      final token = CancellationToken();
      final server = _Server([
        (_) => answer('confirmation', processed: 1),
        // An answer that comes after the cancel is not taken.
        (_) {
          token.cancel();
          return answer('done', code: 'done');
        },
      ]);
      final state = await ServerRealitySearch(
        server: server,
        poll: Duration.zero,
      ).run('a' * 32, plan, token, (_) {});
      expect(state.phase, RealitySearchPhase.confirmation);
      expect(server.cancelled, isEmpty);
    },
  );

  test('an unmeasured key exchange does not reject a pair', () {
    final target = TlsScanTarget('203.0.114.10', 443, sni: 'a.example');
    final probe = parseTlsProbe({
      ..._probe('203.0.114.10', sni: 'a.example'),
      'group': '',
    }, target);
    final c = RealityCandidate.rate(probe, now: DateTime.utc(2026, 12, 2));
    expect(c.reasons, isNot(contains(RealityReason.unsupportedGroup)));
  });
}
