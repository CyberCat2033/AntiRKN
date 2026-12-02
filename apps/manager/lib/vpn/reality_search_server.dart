import 'package:antirkn_domain/antirkn_domain.dart';

import '../runner/runner_controller.dart';

/// The runner of the panel's server as [RealitySearchServer]; [runner] is
/// read on every call, so a reconnected runner is used at once.
final class RunnerRealitySearchServer implements RealitySearchServer {
  RunnerRealitySearchServer(this.runner);
  final RunnerController? Function() runner;

  @override
  Future<Map<String, dynamic>?> start(
    Map<String, Object?> request,
    CancellationToken token,
  ) async =>
      await runner()?.tlsSearch('tls_search_start', token, payload: request);

  @override
  Future<Map<String, dynamic>?> read(
    String id,
    CancellationToken token,
  ) async => await runner()?.tlsSearch('tls_search_read', token, id: id);

  @override
  Future<void> cancel(String id) async => await runner()?.tlsSearch(
    'tls_search_cancel',
    CancellationToken(),
    id: id,
  );
}
