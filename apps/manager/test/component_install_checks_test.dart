import 'dart:convert';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/runner/device_upgrade_checks.dart';
import 'package:antirkn_manager/runner/runner_controller.dart';
import 'package:antirkn_manager/vpn/connection_checks.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'runner_support.dart';

/// The device side of the checks without a VPN: what it asked for, in order.
class FakeChecks implements DeviceUpgradeChecks {
  FakeChecks(this.log, {this.failBefore = false, this.failAfter = false});
  final List<String> log;
  final bool failBefore, failAfter;
  @override
  final leases = <String>[];
  @override
  final rows = <UpgradeComparison>[];
  @override
  bool get available => true;
  @override
  Future<void> open() async {}
  @override
  ConnectionTarget resource(ConnectionTarget key) => key;
  @override
  String nameOf(String component, String id) => id;
  @override
  Future<void> before(ConnectionTarget key, UpgradeComparison row) async {
    log.add('probe_begin');
    leases.add('${leases.length + 1}' * 32);
    rows.add(row);
    if (failBefore) throw const FormatException('traffic_failed');
  }

  @override
  Future<void> sameNetwork() async {}
  @override
  String get tag => 'f' * 64;
  @override
  List<Map<String, Object?>> results(String phase) => [
    for (final lease in leases) {'lease': lease, 'tcp': true, 'udp': true},
  ];
  @override
  Future<List<Map<String, Object?>>> after() async {
    log.add('after');
    if (failAfter) throw const FormatException('traffic_failed');
    return results('after');
  }

  @override
  Future<void> restore([CancellationToken? cancel]) async => log.add('restore');
  @override
  Future<void> close() async => log.add('probe_end');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The runner side of a checked `component_install` (upgrade_checks.py):
/// the job succeeds into a window that waits for the commit; an abort rolls
/// it back.
class InstallRemote extends FakeRunnerTransport {
  InstallRemote(super.store, this.log);
  final List<String> log;
  Map? committed;
  bool aborted = false;

  /// What the job is when its submission is answered.
  String outcome = 'awaiting';

  /// The `component_prepare` jobs submitted before the checks, and what
  /// such a job is when its submission is answered.
  final prepared = <RunnerRequest>[];
  String prepareOutcome = 'succeeded';

  RunnerJob prepareJob(String id, String status) => runnerJob(
    id,
    kind: 'component_prepare',
    count: 3,
    interval: 1,
    status: status,
    progress: status == 'succeeded' ? 3 : 1,
  );

  /// Non-`ok` code or missing plan returned by `component_upgrade_check`.
  String? upgradeCheckCode;
  bool omitUpgradePlan = false;

  RunnerJob _job(String id, String status, List<String> events) => runnerJob(
    id,
    kind: 'component_install',
    count: 6,
    interval: 1,
    status: status,
    progress: 6,
    sequence: events.length,
    events: [
      for (var i = 0; i < events.length; i++)
        {
          'sequence': i + 1,
          'timestamp': 1789340000,
          'code': events[i],
          'progress': 6,
          'total': 6,
        },
    ],
  );

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'] as String;
    if (action == 'submit' && request.json['kind'] == 'component_prepare') {
      log.add('component_prepare');
      prepared.add(request);
      job = prepareJob(request.id!, prepareOutcome);
      return RunnerResponse.fromJson({
        'version': 1,
        'code': 'ok',
        'alive': true,
        'jobs': [job!.toJson()],
      });
    }
    if (action != 'status' && action != 'list') log.add(action);
    if (action == 'submit') {
      job = outcome == 'awaiting'
          ? _job(request.id!, 'succeeded', [
              'component_checked',
              'upgrade_awaiting_checks',
            ])
          : _job(request.id!, 'failed', ['component_check_failed', 'failed']);
    }
    if (action == 'component_upgrade_commit') {
      committed = jsonDecode(request.json['payload'] as String) as Map;
      job = _job(job!.id, 'succeeded', [
        'component_checked',
        'upgrade_awaiting_checks',
        'upgrade_confirmed',
      ]);
    }
    if (action == 'component_upgrade_abort') {
      aborted = true;
      job = _job(job!.id, 'failed', [
        'component_checked',
        'upgrade_awaiting_checks',
        'upgrade_rolled_back',
      ]);
    }
    if (action == 'component_upgrade_check' &&
        (upgradeCheckCode != null || omitUpgradePlan)) {
      return RunnerResponse.fromJson({
        'version': 1,
        'code': upgradeCheckCode ?? 'ok',
        'alive': true,
        'jobs': <Object?>[],
      });
    }
    if (action.startsWith('component_upgrade_') &&
        action != 'component_upgrade_check') {
      return RunnerResponse.fromJson({
        'version': 1,
        'code': 'ok',
        'alive': true,
        'jobs': <Object?>[],
      });
    }
    return super.request(request, cancellation, sudoPassword: sudoPassword);
  }
}

void main() {
  late InstallRemote remote;
  late RunnerController runner;
  late List<String> log;
  late FakeChecks checks;

  void setup({
    String state = 'update',
    List<String> resources = const ['r1', 'r2'],
    bool failBefore = false,
    bool failAfter = false,
  }) {
    final store = MemoryRunnerJournal();
    log = [];
    remote = InstallRemote(store, log)
      ..installed = true
      ..panelState = state
      ..componentUpgradePlanData = {
        'component': 'trusttunnel',
        'upgradable': false,
        'fingerprint': 'c' * 64,
        'deviceChecks': {'resources': resources},
      };
    runner = RunnerController(
      serverId: 'fixture',
      transport: () => remote,
      identity: () => 'fixture|key',
      password: () => null,
      accessFailure: (_) {},
      store: store,
    )..busyRetryDelay = const Duration(milliseconds: 10);
    checks = FakeChecks(log, failBefore: failBefore, failAfter: failAfter);
    runner.deviceChecks = (token, changed) => checks;
    addTearDown(runner.dispose);
  }

  Map payload() =>
      jsonDecode(
            remote.requests
                    .lastWhere((r) => r.json['action'] == 'submit')
                    .json['payload']
                as String,
          )
          as Map;

  test('the request carries the device checks next to the chosen release', () {
    final plan = ComponentPlan.fromJson({
      'component': 'trusttunnel',
      'state': 'update',
      'supported': true,
      'version': '1.1.0',
      'installedVersion': '1.0.0',
      'toolsVersion': null,
      'fingerprint': 'c' * 64,
      'archives': <String, dynamic>{},
      'prerequisites': <String>[],
    });
    const check = {'leases': <String>[]};
    expect(RunnerRequest.componentInstall('a' * 32, plan).json['payload'], '');
    expect(
      jsonDecode(
        RunnerRequest.componentInstall(
              'a' * 32,
              plan,
              deviceCheck: check,
            ).json['payload']
            as String,
      ),
      {'deviceCheck': check},
    );
    expect(
      jsonDecode(
        RunnerRequest.componentInstall(
              'a' * 32,
              plan,
              choice: '{"version":"1.2.0"}',
              deviceCheck: check,
            ).json['payload']
            as String,
      ),
      {'version': '1.2.0', 'deviceCheck': check},
    );
  });

  test('an update with enabled connections is checked: leases, then the '
      'plan, then the job, and only a commit keeps it', () async {
    setup();
    await runner.installComponent(
      'trusttunnel',
      choice: {'version': '1.2.0', 'archive': <String, Object?>{}},
    );
    expect(runner.upgradeCheckPhase, 'committed');
    // The plan the job carries is read after the leases changed the
    // configuration; the runner is brought up to date before them.
    final begun = log.lastIndexOf('probe_begin');
    final planned = log.lastIndexOf('component_plan');
    expect(log.indexOf('component_upgrade_check'), lessThan(begun));
    expect(begun, lessThan(planned));
    expect(planned, lessThan(log.indexOf('submit')));
    expect(log.indexOf('submit'), lessThan(log.indexOf('after')));
    expect(
      log.indexOf('after'),
      lessThan(log.indexOf('component_upgrade_commit')),
    );
    expect(log.last, 'probe_end');
    final sent = payload();
    expect(sent['version'], '1.2.0');
    final check = sent['deviceCheck'] as Map;
    expect(check.keys.toSet(), {'leases', 'baseline', 'network', 'keyHash'});
    expect(check['leases'], ['1' * 32, '2' * 32]);
    expect(
      sha256
          .convert(utf8.encode(remote.committed!['key'] as String))
          .toString(),
      check['keyHash'],
    );
    expect(remote.committed!['network'], check['network']);
    expect(remote.aborted, isFalse);
    expect(runner.componentPlan, isNull);
  });

  test('the pinned release carries only the device checks', () async {
    setup();
    await runner.installComponent('trusttunnel');
    expect(runner.upgradeCheckPhase, 'committed');
    expect(payload().keys, ['deviceCheck']);
  });

  test('a worse check after the switch rolls the update back', () async {
    setup(failAfter: true);
    await runner.installComponent('trusttunnel');
    expect(remote.aborted, isTrue);
    expect(remote.committed, isNull);
    expect(runner.upgradeCheckPhase, 'rolled_back');
    expect(runner.upgradeCheckCode, 'traffic_failed');
    expect(log, contains('restore'));
    // Rolled back by the server: nothing to resume.
    expect(RunnerController.resumable(runner.selected), isFalse);
    runner.prepareResume();
    expect(runner.resumePlan, isNull);
  });

  test('a failed check before the switch submits nothing', () async {
    setup(failBefore: true);
    await runner.installComponent('trusttunnel');
    expect(remote.submissions, 0);
    expect(runner.upgradeCheckPhase, 'failed');
    expect(log.last, 'probe_end');
  });

  test(
    'a job that fails before its window names the installer reason',
    () async {
      setup();
      remote.outcome = 'failed';
      await runner.installComponent('trusttunnel');
      expect(runner.upgradeCheckCode, 'component_check_failed');
      expect(remote.committed, isNull);
    },
  );

  test('a first install is not checked', () async {
    setup(state: 'missing');
    await runner.installComponent('trusttunnel');
    expect(log, isNot(contains('probe_begin')));
    expect(log, isNot(contains('component_upgrade_check')));
    expect(log, isNot(contains('component_prepare')));
    expect(remote.submissions, 1);
    expect(payload, throwsA(anything)); // The payload is '' (pinned).
    expect(runner.upgradeCheckPhase, isNull);
  });

  test('an update without enabled connections is not checked', () async {
    setup(resources: const []);
    await runner.installComponent('trusttunnel');
    expect(log, isNot(contains('probe_begin')));
    expect(log, isNot(contains('component_prepare')));
    expect(remote.submissions, 1);
    expect(runner.upgradeCheckPhase, isNull);
  });

  test(
    'without device checks an update with connections does not start',
    () async {
      setup();
      runner.deviceChecks = null;
      await runner.installComponent('trusttunnel');
      expect(remote.submissions, 0);
      expect(runner.upgradeCheckPhase, 'failed');
      expect(runner.upgradeCheckCode, 'upgrade_checks_unavailable');
    },
  );

  test('a queued install is not repeated after its checks failed', () async {
    setup(failBefore: true);
    await runner
        .installOrUpdate('trusttunnel')
        .timeout(const Duration(seconds: 5));
    expect(remote.submissions, 0);
    expect(log.where((a) => a == 'probe_begin').length, 1);
    expect(runner.queuedInstalls, isEmpty);
  });

  test('a failed install that was not rolled back can be resumed', () {
    expect(
      RunnerController.resumable(
        runnerJob('a' * 32, kind: 'component_install', status: 'failed'),
      ),
      isTrue,
    );
  });

  test('a failed install the server would not continue offers no Retry', () {
    // A checked update, one that now needs checks or whose downloads are
    // gone: the server reports it, the app keeps no copy of the rule.
    final job = runnerJob(
      'a' * 32,
      kind: 'component_install',
      status: 'failed',
      resumable: false,
    );
    expect(RunnerController.resumable(job), isFalse);
    setup();
    runner.selected = job;
    runner.prepareResume();
    expect(runner.resumePlan, isNull);
  });

  test(
    'a non-ok upgrade check stops an update without submitting an unchecked job',
    () async {
      setup();
      remote.upgradeCheckCode = 'upgrade_disk_full';
      ComponentPlan? seenPlanAtLastNotify;
      runner.addListener(() => seenPlanAtLastNotify = runner.componentPlan);
      await runner.installComponent('trusttunnel');
      expect(remote.submissions, 0);
      expect(runner.responseCode, 'upgrade_disk_full');
      expect(runner.error, isNull);
      expect(runner.componentPlan, isNull);
      expect(runner.componentRunnerPlan, isNull);
      expect(runner.componentUpgradePlan, isNull);
      expect(runner.upgradeCheckPhase, isNull);
      expect(seenPlanAtLastNotify, isNull);
    },
  );

  test(
    'a queued update stops on a non-ok upgrade check and keeps the server code',
    () async {
      setup();
      remote.upgradeCheckCode = 'upgrade_failed';
      await runner
          .installOrUpdate('trusttunnel')
          .timeout(const Duration(seconds: 5));
      expect(remote.submissions, 0);
      expect(log.where((a) => a == 'component_upgrade_check').length, 1);
      expect(runner.responseCode, 'upgrade_failed');
      expect(runner.componentPlan, isNull);
      expect(runner.queuedInstalls, isEmpty);
    },
  );

  test(
    'an ok upgrade check without a plan fails instead of submitting unchecked',
    () async {
      setup();
      remote.omitUpgradePlan = true;
      await runner.installComponent('trusttunnel');
      expect(remote.submissions, 0);
      expect(runner.error, RunnerIssue.invalidResponse);
      expect(runner.componentPlan, isNull);
      expect(runner.componentRunnerPlan, isNull);
    },
  );

  test('a checked update prepares its release before any lease', () async {
    setup();
    final choice = {'version': '1.2.0', 'archive': <String, Object?>{}};
    await runner.installComponent('trusttunnel', choice: choice);
    expect(runner.upgradeCheckPhase, 'committed');
    // The download and build happen before the checks: the install then
    // only copies the prepared programs within the leases' time.
    expect(
      log.indexOf('component_upgrade_check'),
      lessThan(log.indexOf('component_prepare')),
    );
    expect(
      log.indexOf('component_prepare'),
      lessThan(log.indexOf('probe_begin')),
    );
    final request = remote.prepared.single.json;
    expect(request['component'], 'trusttunnel');
    expect(request['count'], 3);
    expect(jsonDecode(request['payload'] as String), choice);
    expect(remote.submissions, 1);
  });

  test('a release that was not prepared opens no checks', () async {
    setup();
    remote.prepareOutcome = 'failed';
    await runner.installComponent('trusttunnel');
    expect(log, isNot(contains('probe_begin')));
    expect(remote.submissions, 0);
    expect(runner.upgradeCheckPhase, isNull);
    expect(runner.selected?.kind, 'component_prepare');
    expect(runner.installing('trusttunnel'), isFalse);
    // Retry continues the preparation on the server.
    expect(RunnerController.resumable(runner.selected), isTrue);
  });

  test('the checks wait until the release is prepared', () async {
    setup();
    remote.prepareOutcome = 'running';
    var done = false;
    final update = runner
        .installComponent('trusttunnel')
        .whenComplete(() => done = true);
    while (!log.contains('component_prepare')) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(done, isFalse);
    expect(log, isNot(contains('probe_begin')));
    expect(runner.installing('trusttunnel'), isTrue);
    remote.job = remote.prepareJob(runner.selected!.id, 'succeeded');
    await runner.pollActiveJob();
    await update.timeout(const Duration(seconds: 5));
    expect(runner.upgradeCheckPhase, 'committed');
    expect(remote.submissions, 1);
  });

  test('a stopped preparation ends the update', () async {
    setup();
    remote.prepareOutcome = 'running';
    final update = runner.installComponent('trusttunnel');
    while (!log.contains('component_prepare')) {
      await Future<void>.delayed(Duration.zero);
    }
    remote.job = remote.prepareJob(runner.selected!.id, 'cancelled');
    await runner.pollActiveJob();
    await update.timeout(const Duration(seconds: 5));
    expect(log, isNot(contains('probe_begin')));
    expect(remote.submissions, 0);
  });
}
