import 'dart:async';
import 'dart:convert';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations_en.dart';
import 'package:tunhub/runner/runner_controller.dart';
import 'package:tunhub/runner/runner_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'runner_support.dart';

class _ConditionalJournal extends MemoryRunnerJournal
    implements ConditionalRunnerJournalStore, WorkspaceIdentityStore {
  @override
  Future<WorkspaceIdentity> readWorkspaceIdentity() async =>
      WorkspaceIdentity(workspaceId: 'a' * 32, deviceId: 'b' * 32);

  @override
  Future<void> writeRunnerJournalIfUnchanged(
    String serverId,
    String source, {
    required String? expectedSource,
  }) async {
    if (value != expectedSource) {
      throw const SyncMergeFailure(SyncMergeIssue.changed);
    }
    await writeRunnerJournal(serverId, source);
  }
}

void main() {
  const inventory = {
    'certificates': [
      {'id': 'c1', 'domain': 'vpn.example.org', 'expiresAt': 1800000000},
    ],
    'candidates': <Object?>[],
  };
  late MemoryRunnerJournal store;
  late FakeRunnerTransport remote;
  late RunnerController c;
  var connected = true;
  var identity = 'fixture|key';
  RunnerController create() => RunnerController(
    serverId: 'fixture',
    transport: () => connected ? remote : null,
    identity: () => identity,
    password: () => null,
    accessFailure: (_) {},
    store: store,
  );
  setUp(() {
    store = MemoryRunnerJournal();
    remote = FakeRunnerTransport(store);
    connected = true;
    identity = 'fixture|key';
    c = create();
  });
  tearDown(() => c.dispose());
  Future<void> install() async {
    await c.prepareInstall();
    await c.applyInstall();
  }

  test(
    'a panel login from before the rename is read again, not fatal',
    () async {
      // RU 2026-12-03: a restored backup of the old app kept its managed
      // login; every runner action then failed as an invalid response
      // before reaching the server, so runner v108 never moved it.
      store.value = jsonEncode({
        'version': 1,
        'identity': 'fixture|key',
        'pending': null,
        'selected': null,
        'cursor': 0,
        'panelAccess': {
          'id': 'e' * 32,
          'port': 2053,
          'managed': true,
          'basePath': '/',
          'username': 'antirkn', // rebrand-legacy
          'password': 'A' * 43,
          'panelVersion': '3.11.0',
          'xrayVersion': '26.11.9',
        },
        'panelVerifiedAt': '2026-12-01T00:00:00.000Z',
      });
      remote.recoveredAccess = {
        'id': 'e' * 32,
        'port': 2053,
        'username': 'tunhub',
        'password': 'A' * 43,
        'panelVersion': '3.11.0',
        'xrayVersion': '26.11.9',
      };
      await c.refresh(prepare: true);
      expect(c.error, isNull);
      expect(c.installed, isTrue);
      expect(c.panelAccess?.username, 'tunhub');
      final saved = jsonDecode(store.value!) as Map;
      expect((saved['panelAccess'] as Map)['username'], 'tunhub');
    },
  );

  test('TLS certificates are kept for the next open, written on change only, '
      'and a failed read keeps them', () async {
    remote.ttCertificates = inventory;
    await c.ttRequest('tt_certificates', background: true);
    expect(c.ttCertificates, inventory);
    final written = store.value;
    expect((jsonDecode(written!) as Map)['ttCertificates'], inventory);

    await c.ttRequest('tt_certificates', background: true);
    expect(store.value, same(written));

    connected = false;
    c.dispose();
    c = create();
    await c.restoreLocal();
    expect(c.ttCertificates, inventory);

    connected = true;
    remote.ttCertificates = null;
    await c.ttRequest('tt_certificates', background: true);
    expect(c.ttCertificates, inventory);

    identity = 'fixture|other';
    await c.restoreLocal();
    expect(c.ttCertificates, isNull);

    remote.ttCertificates = inventory;
    await c.ttRequest('tt_certificates', background: true);
    final replacement = jsonDecode(store.value!) as Map;
    expect(replacement['identity'], identity);
    expect(replacement['ttCertificates'], inventory);

    c.dispose();
    c = create();
    await c.restoreLocal();
    expect(c.ttCertificates, inventory);
  });

  test('an identical TLS inventory is written after a failed save', () async {
    remote.ttCertificates = inventory;
    store.failWrite = true;
    await c.ttRequest('tt_certificates', background: true);
    expect(c.ttCertificates, inventory);
    expect(store.value, isNull);

    store.failWrite = false;
    await c.ttRequest('tt_certificates', background: true);
    expect(store.value, isNotNull);

    c.dispose();
    c = create();
    await c.restoreLocal();
    expect(c.ttCertificates, inventory);
  });

  test('TLS cache retry preserves a concurrent job', () async {
    store = _ConditionalJournal();
    remote = FakeRunnerTransport(store);
    c.dispose();
    c = create();
    await c.restoreLocal();

    final id = 'd' * 32;
    final request = RunnerRequest.fromJson({
      'version': 1,
      'action': 'submit',
      'id': id,
      'kind': 'diagnostic',
      'count': 10,
      'interval': 2,
    });
    final operation = ServerOperation(
      operationId: id,
      executorDeviceId: 'c' * 32,
    );
    final job = runnerJob(id);
    final before = jsonEncode({
      'version': 1,
      'identity': identity,
      'pending': request.json,
      'selected': job.toJson(),
      'cursor': job.sequence,
      'operation': operation.toJson(),
    });
    store.value = before;
    remote.ttCertificates = inventory;

    await c.ttRequest('tt_certificates', background: true);
    expect(c.ttCertificates, inventory);
    expect(store.value, before);

    remote.ttCertificates = null;
    await c.ttRequest('tt_certificates', background: true);
    expect(c.ttCertificates, inventory);

    remote.ttCertificates = inventory;
    await c.ttRequest('tt_certificates', background: true);

    final journal = jsonDecode(store.value!) as Map;
    expect(c.observesOperation, isTrue);
    expect(journal['ttCertificates'], inventory);
    expect(journal['pending'], request.json);
    expect(journal['selected'], job.toJson());
    expect(journal['cursor'], job.sequence);
    expect(journal['operation'], operation.toJson());
  });

  test(
    'reboot persists before submit and recovers lost reply without resending',
    () async {
      await install();
      remote.loseSubmitResponse = true;
      await c.rebootServer();
      expect(remote.submissions, 1);
      expect(remote.submitWithoutPersistence, isFalse);
      expect(c.pending?.json['kind'], 'server_reboot');
      final id = c.pending!.id;
      c.dispose();
      c = create();
      await c.restoreLocal();
      remote.loseSubmitResponse = false;
      await c.refresh();
      expect(c.selected?.id, id);
      expect(c.pending, isNull);
      expect(remote.submissions, 1);
      await c.rebootServer();
      expect(remote.submissions, 1);
    },
  );

  test(
    'recovery clears a persisted unsent hardening job before reconnect',
    () async {
      final id = 'a' * 32;
      store.value = jsonEncode({
        'version': 1,
        'identity': identity,
        'cursor': 0,
        'pending': RunnerRequest.sshHarden(id, {
          'username': 'fixture',
          'port': 2222,
          'sudoPassword': 'test-only',
        }, 'f' * 64).json,
      });
      expect(c.pending, isNull);
      await c.clearHardenPending(id);
      expect(c.pending, isNull);
      expect((jsonDecode(store.value!) as Map)['pending'], isNull);
      await c.retryPending();
      expect(remote.submissions, 0);
    },
  );

  test(
    'connect prepares runner once and recovers existing panel independently of last job',
    () async {
      remote.job = runnerJob('d' * 32, status: 'succeeded', progress: 10);
      remote.discovery = {
        'failed': false,
        'cliAvailable': true,
        'panels': [
          {
            'source': 'systemd',
            'port': 2053,
            'listen': '127.0.0.1',
            'basePath': '/',
            'tls': false,
            'inbounds': <Object?>[],
          },
        ],
      };
      remote.recoveredAccess = {
        'id': 'e' * 32,
        'port': 2053,
        'username': 'tunhub',
        'password': 'A' * 43,
        'panelVersion': '3.7.0',
        'xrayVersion': '26.7.28',
      };
      await c.refresh(prepare: true);
      expect(c.error, isNull);
      expect(remote.installs, 1);
      expect(c.panelDetected, isTrue);
      expect(c.panelAccess?.id, 'e' * 32);
      expect(c.panelVerifiedAt, isNotNull);
      c.chooseComponents();
      expect(c.choosingPanel, isFalse);
      await c.preparePanel();
      expect(remote.submissions, 0);
      await c.refresh(prepare: true);
      expect(remote.installs, 1);
      c.disconnected();
      expect(c.panelVerifiedAt, isNull);
    },
  );

  test(
    'ready after a dropped session verifies the kept panel access again',
    () async {
      remote.job = runnerJob('d' * 32, status: 'succeeded', progress: 10);
      remote.discovery = {
        'failed': false,
        'cliAvailable': true,
        'panels': [
          {
            'source': 'systemd',
            'port': 2053,
            'listen': '127.0.0.1',
            'basePath': '/',
            'tls': false,
            'inbounds': <Object?>[],
          },
        ],
      };
      remote.recoveredAccess = {
        'id': 'e' * 32,
        'port': 2053,
        'username': 'tunhub',
        'password': 'A' * 43,
        'panelVersion': '3.7.0',
        'xrayVersion': '26.7.28',
      };
      await c.refresh(prepare: true);
      expect(c.panelVerifiedAt, isNotNull);
      // RU 2026-12-01: the session dropped during the SNI search. The access
      // stays, the verification goes, and VPN work needs both.
      c.disconnected();
      expect(c.panelAccess?.id, 'e' * 32);
      expect(c.panelVerifiedAt, isNull);
      expect(c.panelLoginRequired, isFalse);
      final checks = remote.panelChecks;
      // AmneziaWG, TrustTunnel and system actions do not log in to 3x-ui.
      expect(await c.ensureReady(), isTrue);
      expect(remote.panelChecks, checks);
      expect(c.panelVerifiedAt, isNull);
      // VLESS work does.
      expect(await c.ensurePanelReady(), isTrue);
      expect(remote.panelChecks, checks + 1);
      expect(c.panelVerifiedAt, isNotNull);
      // Verified once: the next ready check costs no request.
      expect(await c.ensurePanelReady(), isTrue);
      expect(remote.panelChecks, checks + 1);
    },
  );

  group('a failed panel check says why', () {
    setUp(() async {
      remote.job = runnerJob('d' * 32, status: 'succeeded', progress: 10);
      remote.discovery = {
        'failed': false,
        'cliAvailable': true,
        'panels': [
          {
            'source': 'systemd',
            'port': 2053,
            'listen': '127.0.0.1',
            'basePath': '/',
            'tls': false,
            'inbounds': <Object?>[],
          },
        ],
      };
      remote.recoveredAccess = {
        'id': 'e' * 32,
        'port': 2053,
        'username': 'tunhub',
        'password': 'A' * 43,
        'panelVersion': '3.7.0',
        'xrayVersion': '26.7.28',
      };
      await c.refresh(prepare: true);
      expect(c.panelVerifiedAt, isNotNull);
      c.disconnected();
    });

    test('a passing problem is kept and checked again next time', () async {
      // RU 2026-12-01: the check failed, the transport reported "ok", and
      // VPN work refused the panel with no reason anywhere.
      for (final issue in [
        'panel_login_limited',
        'panel_unreachable',
        'panel_not_ready',
      ]) {
        remote.panelIssue = issue;
        final checks = remote.panelChecks;
        expect(await c.ensurePanelReady(), isTrue);
        expect(remote.panelChecks, checks + 1);
        expect(c.panelVerifiedAt, isNull);
        expect(c.panelIssue, issue);
        expect(c.responseCode, issue);
        expect(c.panelLoginRequired, isFalse);
        expect(c.error, isNull);
      }
      remote.panelIssue = null;
      await c.ensurePanelReady();
      expect(c.panelVerifiedAt, isNotNull);
      expect(c.panelIssue, isNull);
      expect(c.responseCode, 'ok');
    });

    test(
      'a check refused while the runner was busy asks for no login',
      () async {
        for (final code in ['probe_busy', 'busy', 'xray_check_busy']) {
          remote.panelVerifyCode = code;
          final checks = remote.panelChecks;
          expect(await c.ensurePanelReady(), isTrue);
          expect(remote.panelChecks, checks + 1);
          expect(c.panelVerifiedAt, isNull);
          expect(c.panelIssue, code);
          expect(c.panelLoginRequired, isFalse);
          expect(c.panelAccess?.id, 'e' * 32);
        }
        remote.panelVerifyCode = 'ok';
        await c.ensurePanelReady();
        expect(c.panelVerifiedAt, isNotNull);
      },
    );

    test('a refused login asks for it instead of retrying', () async {
      remote.panelIssue = 'panel_auth_failed';
      await c.ensurePanelReady();
      expect(c.panelLoginRequired, isTrue);
      expect(c.panelIssue, 'panel_auth_failed');
      final checks = remote.panelChecks;
      await c.ensurePanelReady();
      expect(remote.panelChecks, checks);
    });

    test('the session ending forgets the reason', () async {
      remote.panelIssue = 'panel_unreachable';
      await c.ensurePanelReady();
      expect(c.panelIssue, 'panel_unreachable');
      c.disconnected();
      expect(c.panelIssue, isNull);
    });

    test('a check asked during another operation waits for it', () async {
      final gate = remote.gates['tt_discover'] = Completer<void>();
      final read = c.ttRequest('tt_discover', background: true);
      await pumpEventQueue();
      expect(c.backgroundBusy, isTrue);
      final checks = remote.panelChecks;
      final verify = c.verifyPanel();
      await pumpEventQueue();
      expect(remote.panelChecks, checks);
      gate.complete();
      await read;
      await verify;
      expect(remote.panelChecks, checks + 1);
      expect(c.panelVerifiedAt, isNotNull);
    });
  });

  group('REALITY check from the server', () {
    setUp(() async {
      remote.job = runnerJob('d' * 32, status: 'succeeded', progress: 10);
      remote.discovery = {
        'failed': false,
        'cliAvailable': true,
        'panels': [
          {
            'source': 'systemd',
            'port': 2053,
            'listen': '127.0.0.1',
            'basePath': '/',
            'tls': false,
            'inbounds': <Object?>[],
          },
        ],
      };
      remote.recoveredAccess = {
        'id': 'e' * 32,
        'port': 2053,
        'username': 'tunhub',
        'password': 'A' * 43,
        'panelVersion': '3.7.0',
        'xrayVersion': '26.7.28',
      };
      await c.refresh(prepare: true);
      expect(c.panelAccess, isNotNull);
    });

    test('a failed check stays with its caller, not the runner', () async {
      // RU 2026-12-01: a failed finalist check left `error` set, and the
      // save that followed reinstalled the runner and lost the inbound.
      remote.realityScanCode = 'probe_busy';
      expect(await c.scanReality('a.example:443', 'a.example'), isNull);
      expect(c.error, isNull);
      remote.realityScanCode = 'ok';
      remote.realityScan = null;
      expect(await c.scanReality('a.example:443', 'a.example'), isNull);
      expect(c.error, isNull);
      remote.realityScan = {'feasible': true, 'latencyMs': 12};
      expect(await c.scanReality('a.example:443', 'a.example'), {
        'feasible': true,
        'latencyMs': 12,
      });
      expect(c.busy, isFalse);
    });

    test('a check waits for the operation in flight', () async {
      // The form checks a chosen target while a finalist check (or a
      // background poll) still runs: it waits its turn instead of failing.
      final gate = remote.gates['tt_discover'] = Completer<void>();
      final read = c.ttRequest('tt_discover', background: true);
      await pumpEventQueue();
      expect(c.backgroundBusy, isTrue);
      final first = c.scanReality('a.example:443', 'a.example');
      final second = c.scanReality('b.example:443', 'b.example');
      await pumpEventQueue();
      expect(
        remote.requests.where((r) => r.json['action'] == 'reality_scan'),
        isEmpty,
      );
      gate.complete();
      await read;
      expect(await first, {'feasible': true});
      expect(await second, {'feasible': true});
      expect(
        remote.requests.where((r) => r.json['action'] == 'reality_scan'),
        hasLength(2),
      );
    });
  });

  test(
    'inspection, plan preview and dismissal have no server effect',
    () async {
      await c.refresh();
      await c.prepareInstall();
      c.dismissPlan();
      expect(remote.installs, 0);
      expect(remote.requests, isEmpty);
      await c.applyInstall();
      expect(remote.installs, 0);
      await install();
      expect(remote.installs, 1);
      expect(remote.submissions, 0);
    },
  );
  test('persist before submit; double click sends one request', () async {
    await install();
    remote.submitGate = Completer<void>();
    final first = c.startDiagnostic();
    await Future<void>.delayed(Duration.zero);
    await c.startDiagnostic();
    expect(remote.submissions, 1);
    expect(remote.submitWithoutPersistence, isFalse);
    remote.submitGate!.complete();
    await first;
    expect(c.selected!.status, 'running');
    expect(c.pending, isNull);
  });
  test('storage failure prevents first submission', () async {
    await install();
    store.failWrite = true;
    await c.startDiagnostic();
    expect(remote.submissions, 0);
    expect(c.error, RunnerIssue.storage);
    store.failWrite = false;
    await c.retryPending();
    expect(remote.submissions, 1);
    expect(remote.submitWithoutPersistence, isFalse);
  });
  test(
    'lost response and app restart recover result without resubmission',
    () async {
      await install();
      remote.loseSubmitResponse = true;
      await c.startDiagnostic();
      expect(c.pending, isNotNull);
      expect(c.connectionLost, isTrue);
      final id = c.pending!.id;
      c.dispose();
      c = create();
      await c.refresh();
      expect(c.selected!.id, id);
      expect(c.pending, isNull);
      expect(remote.submissions, 1);
      expect(remote.requests.last.json['action'], 'status');
    },
  );
  test(
    'cursor and received events persist together, then merge incrementally',
    () async {
      await install();
      await c.startDiagnostic();
      final id = c.selected!.id;
      final cursor = c.cursor;
      remote.job = runnerJob(id, progress: 2, sequence: 3);
      await c.refresh();
      expect(remote.requests.last.json['cursor'], cursor);
      expect(c.selected!.events.map((e) => e.sequence), [2, 3]);
      final saved = jsonDecode(store.value!) as Map;
      expect(saved['cursor'], 3);
      expect((saved['selected']['events'] as List).length, 2);
    },
  );
  test('active polling reads only status after initial inspection', () async {
    await install();
    await c.startDiagnostic();
    final inspections = remote.inspections;
    final requests = remote.requests.length;
    await c.pollActiveJob();
    expect(remote.inspections, inspections);
    expect(remote.requests.skip(requests).map((r) => r.json['action']), [
      'status',
    ]);
  });
  test(
    'disconnect does not cancel the server job; late response is ignored',
    () async {
      await install();
      remote.submitGate = Completer<void>();
      final work = c.startDiagnostic();
      await Future<void>.delayed(Duration.zero);
      connected = false;
      c.disconnected();
      remote.submitGate!.complete();
      await work;
      expect(c.selected, isNull);
      expect(c.pending, isNotNull);
      expect(remote.cancellations, 0);
      expect(c.busy, isFalse);
      connected = true;
      await c.refresh();
      expect(c.selected, isNotNull);
      expect(remote.submissions, 1);
    },
  );
  test(
    'explicit cancellation is a request, observed terminal result is displayed',
    () async {
      await install();
      await c.startDiagnostic();
      await c.cancelJob();
      expect(remote.cancellations, 1);
      expect(c.selected!.status, 'cancelled');
      await c.cancelJob();
      expect(remote.cancellations, 1);
    },
  );
  test(
    'changed server identity cannot resubmit an old pending request',
    () async {
      await install();
      remote.loseSubmitResponse = true;
      await c.startDiagnostic();
      identity = 'replacement|new-key';
      remote.job = null;
      remote.loseSubmitResponse = false;
      await c.refresh();
      expect(c.pending, isNull);
      expect(c.selected, isNull);
      expect(remote.submissions, 1);
    },
  );
  test('failed history read keeps the current result', () async {
    await install();
    await c.startDiagnostic();
    final previous = c.selected;
    remote.failStatus = true;
    await c.selectJob('b' * 32);
    expect(c.selected, same(previous));
    expect(c.error, RunnerIssue.invalidResponse);
  });

  test('request validation blocks injected commands and out-of-range work', () {
    expect(
      () => RunnerRequest.diagnostic('../../etc/shadow'),
      throwsFormatException,
    );
    expect(
      () => RunnerRequest.diagnostic('a' * 32, count: 61),
      throwsFormatException,
    );
    expect(
      () => RunnerRequest.fromJson({
        'version': 1,
        'action': 'list',
        'shell': 'id',
      }),
      throwsFormatException,
    );
  });

  test(
    'upgradable predecessor runner is automatically upgraded during prepare refresh and ensureReady',
    () async {
      remote.installed = true;
      remote.customRelease = 'c' * 64;
      remote.upgradable = true;
      await c.refresh();
      expect(c.installed, isFalse);
      expect(c.installation?.upgradable, isTrue);
      expect(remote.installs, 0);

      final ready = await c.ensureReady();
      expect(ready, isTrue);
      expect(remote.installs, 1);
      expect(c.installed, isTrue);
      expect(c.installation?.release, remote.bundledRelease);
      expect(c.installation?.upgradable, isFalse);
    },
  );

  test(
    'resetJobQueue cancels active jobs and clears local queue state',
    () async {
      await install();
      // Simulate a hung / active job
      c.pending = RunnerRequest.diagnostic('d' * 32);
      c.connectionLost = true;
      c.busy = true;

      await c.resetJobQueue();
      expect(c.busy, isFalse);
      expect(c.pending, isNull);
      expect(c.connectionLost, isFalse);
      expect(
        remote.requests.any((r) => r.json['action'] == 'cancel'),
        isFalse, // no server active jobs in initial store
      );
    },
  );

  test(
    'non-terminal apt_update and apt_upgrade do not block canRequestAction',
    () async {
      await install();
      expect(c.canRequestAction, isTrue);

      c.jobs = [runnerJob('1' * 32, kind: 'diagnostic', status: 'running')];
      expect(c.canRequestAction, isFalse);

      c.jobs = [
        runnerJob(
          '2' * 32,
          kind: 'apt_update',
          count: 2,
          interval: 1,
          status: 'running',
        ),
      ];
      expect(c.canRequestAction, isTrue);

      c.jobs = [
        runnerJob(
          '3' * 32,
          kind: 'apt_upgrade',
          count: 2,
          interval: 1,
          status: 'planned',
        ),
      ];
      expect(c.canRequestAction, isTrue);
    },
  );

  test(
    'submit succeeds without invalidResponse when response contains multiple jobs in queue',
    () async {
      await install();
      final candidate = {
        'component': 'panel',
        'version': '3.11.0',
        'architecture': 'x86_64',
        'assetName': 'x-ui-linux-amd64.tar.gz',
        'url': 'https://example.com/x-ui.tar.gz',
        'bytes': 80000000,
        'sha256': '',
      };
      final plan = {
        'component': 'panel',
        'currentVersion': '3.8.0',
        'targetVersion': '3.11.0',
        'fingerprint': 'a' * 64,
      };
      final oldJob = runnerJob(
        'b' * 32,
        kind: 'apt_update',
        count: 2,
        interval: 1,
        status: 'planned',
      );
      remote.extraSubmitJobs = [oldJob];

      await c.applyComponentUpgrade(plan, candidate);
      expect(c.error, isNull);
      expect(c.pending, isNull);
      expect(c.selected?.kind, equals('component_upgrade_apply'));
    },
  );

  for (final (name, reply) in [
    ('another job', () => [runnerJob('f' * 32)]),
    ('no job', () => <RunnerJob>[]),
  ]) {
    test('an ok submit reply with $name confirms nothing', () async {
      await install();
      remote.customSubmitJobs = reply();
      await c.startDiagnostic();
      final id = c.pending?.id;
      expect(id, isNotNull);
      expect(c.selected, isNull);
      expect(c.responseCode, RunnerController.unconfirmedCode);
      expect(c.jobs.map((j) => j.id), isNot(contains('f' * 32)));
      // The request survives a restart and its fate is read back by its ID.
      c.dispose();
      c = create();
      await c.restoreLocal();
      expect(c.pending?.id, id);
      remote.customSubmitJobs = null;
      await c.retryPending();
      expect(c.pending, isNull);
      expect(c.selected?.id, id);
      expect(remote.submissions, 1);
    });
  }

  test(
    'a status reply about another job is not taken for the read one',
    () async {
      await install();
      await c.startDiagnostic();
      final id = c.selected!.id;
      final before = c.selected!.toJson();
      remote.customStatusJobs = [
        runnerJob('f' * 32, status: 'succeeded', sequence: 9),
      ];
      await c.selectJob(id);
      expect(c.selected?.toJson(), before);
      expect(c.jobs.map((j) => j.id), isNot(contains('f' * 32)));
    },
  );

  test('each TT/AWG read keeps its own code', () async {
    await install();
    // A refusal of one call is not seen by the next one.
    final refused = await c.ttRequest('tt_certificates');
    expect(refused.ok, isFalse);
    expect(refused.code, 'tt_failed');
    connected = false;
    final offline = await c.awgRequest('awg_discover');
    expect(offline.code, RunnerCall.notConnected);
    connected = true;
    // Another operation holds the runner: nothing is sent.
    remote.submitGate = Completer<void>();
    final running = c.startDiagnostic();
    await Future<void>.delayed(Duration.zero);
    final before = remote.requests.length;
    final held = await c.awgRequest('awg_discover');
    expect(held.code, RunnerCall.busy);
    expect(remote.requests.length, before);
    remote.submitGate!.complete();
    await running;
    // A successful read with data.
    remote.ttCertificates = {'certificates': <Object?>[]};
    final read = await c.ttRequest('tt_certificates');
    expect(read.ok, isTrue);
    expect(read.data, {'certificates': <Object?>[]});
  });

  for (final (name, fingerprint, valid) in [
    ('missing', null, false),
    ('a number', 7, false),
    ('not a digest', 'abc', false),
    ('a digest', 'a' * 64, true),
  ]) {
    test('a plan whose fingerprint is $name ${valid ? 'is' : 'is not'} '
        'accepted', () {
      final json = <String, dynamic>{
        'fingerprint': ?fingerprint,
        'remove': true,
      };
      if (valid) {
        final plan = ProtocolPlan.fromJson(json);
        expect(plan.fingerprint, 'a' * 64);
        expect(plan.fields['remove'], isTrue);
      } else {
        expect(() => ProtocolPlan.fromJson(json), throwsFormatException);
      }
    });
  }

  test('a malformed TT plan is refused before any request is built', () async {
    await install();
    final malformed = _PlanTransport(store, {'fingerprint': 7});
    remote = malformed;
    final plan = await c.ttPlan('tt_certificate_plan', {'id': 'x'});
    expect(plan.code, 'tt_failed');
    expect(
      malformed.requests.where((r) => r.json['action'] == 'submit'),
      isEmpty,
    );
  });

  test('a job the runner no longer has ends the wait for it', () async {
    await install();
    await c.startDiagnostic();
    final id = c.selected!.id;
    final waiting = c.settled(id, within: const Duration(seconds: 5));
    remote.job = null;
    await c.selectJob(id);
    expect(await waiting, isNull);
  });

  test('test_ui_upgrade_labels_parity resolves all upgrade event codes', () {
    final l = AppLocalizationsEn();
    final codes = [
      'upgrade_preparing',
      'upgrade_downloading',
      'upgrade_backing_up',
      'upgrade_syntax_checking',
      'upgrade_switching',
      'upgrade_verifying',
      'upgrade_rolling_back',
      'upgrade_completed',
      'upgrade_rolled_back',
      'upgrade_syntax_failed',
      'upgrade_healthcheck_failed',
      'upgrade_download_missing',
      'upgrade_download_failed',
      'upgrade_checksum_failed',
      'upgrade_conflict',
    ];
    for (final code in codes) {
      final label = tryResolveUpgradeLabel(l, code);
      expect(label, isNotNull, reason: 'Code $code must be resolved');
      expect(label!.isNotEmpty, isTrue);
      if (!code.endsWith('_failed') && code != 'upgrade_conflict') {
        expect(label, isNot(contains('Failed')));
      }
    }
  });
}

class _PlanTransport extends FakeRunnerTransport {
  _PlanTransport(super.store, this.plan) {
    installed = true;
  }
  final Map<String, Object?> plan;

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    if (request.json['action'] != 'tt_certificate_plan') {
      return super.request(request, cancellation, sudoPassword: sudoPassword);
    }
    requests.add(request);
    return RunnerResponse.fromJson({
      'version': 1,
      'code': 'ok',
      'alive': true,
      'jobs': <Object?>[],
      'tt': plan,
    });
  }
}
