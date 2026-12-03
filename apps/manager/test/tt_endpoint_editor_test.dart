import 'dart:convert';

import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/network/network_controller.dart';
import 'package:tunhub/network/sample_inventory_reader.dart';
import 'package:tunhub/runner/runner_controller.dart';
import 'package:tunhub/vpn/tt_certificates.dart';
import 'package:tunhub/vpn/tt_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'runner_support.dart';
import 'ssh_support.dart';
import 'tt_test.dart' as fixture;

class CertificateTransport extends FakeRunnerTransport {
  CertificateTransport(super.store);
  Map<String, dynamic>? planned;
  final certificates = <Map<String, Object?>>[];
  final removed = <String>[];
  String planCode = 'ok';

  /// How a removal job ends; only a succeeded one removes the certificate.
  String removal = 'succeeded';

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    final action = request.json['action'];
    if (action == 'tt_certificate_plan' || action == 'tt_certificates') {
      requests.add(request);
      if (action == 'tt_certificate_plan') {
        planned =
            jsonDecode(request.json['payload'] as String)
                as Map<String, dynamic>;
      }
      return RunnerResponse.fromJson({
        'version': 1,
        'code': action == 'tt_certificate_plan' ? planCode : 'ok',
        'alive': true,
        'jobs': <Object?>[],
        'tt': action == 'tt_certificate_plan'
            ? {
                'fingerprint': 'f' * 64,
                if (planned!['remove'] == true)
                  'remove': true
                else
                  'dns': {'addresses': planned!['expectedIps']},
              }
            : {'certificates': certificates, 'candidates': <Object?>[]},
      });
    }
    if (action == 'submit' && request.json['kind'] == 'tt_certificate') {
      final p = jsonDecode(request.json['payload'] as String) as Map;
      final status = p['remove'] == true ? removal : 'succeeded';
      if (p['remove'] != true) {
        certificates.add({'id': p['id'], 'domain': p['domain']});
      } else if (status == 'succeeded') {
        removed.add(p['id'] as String);
        certificates.removeWhere((c) => c['id'] == p['id']);
      }
      job = runnerJob(
        request.id!,
        kind: 'tt_certificate',
        count: 4,
        progress: status == 'succeeded' ? 4 : 2,
        status: status,
      );
    }
    return super.request(request, cancellation, sudoPassword: sudoPassword);
  }
}

void main() {
  for (final language in ['ru', 'en']) {
    testWidgets(
      'Endpoint issues SNI certificate without losing draft, then exports listening port $language',
      (tester) async {
        tester.view.physicalSize = const Size(700, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryRunnerJournal();
        final remote = CertificateTransport(store);
        final runner = RunnerController(
          serverId: 'fixture',
          transport: () => remote,
          identity: () => 'fixture|key',
          password: () => null,
          accessFailure: (_) {},
          store: store,
        );
        final network = NetworkController(reader: SampleInventoryReader());
        addTearDown(network.dispose);
        await tester.runAsync(network.load);
        await runner.refresh(prepare: true);
        TrustTunnelEndpoint? result;
        late AppLocalizations l;
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: AppTheme.create(Brightness.light),
            home: Builder(
              builder: (context) {
                l = AppLocalizations.of(context);
                return Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      result = await showDialog<TrustTunnelEndpoint>(
                        context: context,
                        builder: (_) => ManagedTtDialog(
                          serverId: 'fixture',
                          spec: {
                            ...fixture.spec(),
                            'certificateId': '',
                            'listen': language == 'ru'
                                ? '0.0.0.0'
                                : '203.0.113.1',
                          },
                          runner: runner,
                          picker: FakeKeyPicker(),
                          network: network,
                          motion: MotionPreference.off,
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                );
              },
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('tt-endpoint')), findsNothing);
        expect(find.byKey(const ValueKey('tt-externalPort')), findsNothing);
        await tester.enterText(
          find.byKey(const ValueKey('tt-name')),
          'Preserved draft',
        );
        await tester.enterText(find.byKey(const ValueKey('tt-port')), '8443');
        final issue = find.byKey(const ValueKey('tt-issue-certificate'));
        await tester.ensureVisible(issue);
        await tester.tap(issue);
        await tester.pumpAndSettle();
        final dialog = find.byType(TtCertificateDialog);
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('tt-certificate-domain')),
              )
              .controller!
              .text,
          'vpn.example.com',
        );
        for (final key in ['listen', 'expectedIps', 'email']) {
          expect(find.byKey(ValueKey('tt-certificate-$key')), findsNothing);
        }
        remote.planCode = 'tt_dns_mismatch';
        // Two steps (UI-61): "Check" shows the plan, "Apply" submits it.
        await tester.tap(
          find.descendant(of: dialog, matching: find.text(l.uiCheck)),
        );
        await tester.pumpAndSettle();
        expect(remote.submissions, 0);
        expect(find.text(l.ttDnsMismatch), findsOneWidget);
        remote.planCode = 'ok';
        await tester.tap(
          find.descendant(of: dialog, matching: find.text(l.uiCheck)),
        );
        await tester.pumpAndSettle();
        expect(remote.submissions, 0);
        await tester.tap(
          find.descendant(of: dialog, matching: find.text(l.uiApply)),
        );
        await tester.pumpAndSettle();
        expect(remote.planned!['mode'], 'acme');
        if (language == 'en') {
          expect(remote.planned!['expectedIps'], contains('203.0.113.1'));
        }
        expect(remote.planned!['expectedIps'], contains('203.0.113.20'));
        expect(
          remote.planned!['listen'],
          language == 'ru' ? '0.0.0.0' : '203.0.113.1',
        );
        expect(remote.planned!['autoDetectIps'], isTrue);
        expect(remote.planned!['email'], '');
        expect(find.text(l.vpnApply), findsNothing);
        expect(find.byType(TtCertificateDialog), findsNothing);
        expect(remote.submissions, 1);
        expect(remote.submitWithoutPersistence, isFalse);
        final regen = find.byKey(const ValueKey('tt-regenerate-passwords'));
        await tester.ensureVisible(regen);
        expect(find.text(l.vpnDeleteHelp), findsNothing);
        // Kept passwords need no note; only a pending rotation is stated.
        expect(find.text(l.ttPasswordsRegenerated), findsNothing);
        if (language == 'ru') {
          await tester.tap(regen);
          await tester.pumpAndSettle();
          expect(find.text(l.ttPasswordsRegenerated), findsOneWidget);
        }
        await tester.tap(find.text(l.vpnSave));
        await tester.pumpAndSettle();
        expect(result!.spec['certificateId'], remote.certificates.single['id']);
        expect(result!.name, 'Preserved draft');
        expect(result!.spec['port'], 8443);
        expect(result!.spec['externalPort'], 8443);
        expect(result!.spec['endpoint'], 'vpn.example.com');
        expect(result!.spec['rotation'], language == 'ru' ? 1 : 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        runner.dispose();
      },
    );
  }

  testWidgets('a new endpoint takes 443 or 8443, whichever is free there', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryRunnerJournal();
    final runner = RunnerController(
      serverId: 'fixture',
      transport: () => CertificateTransport(store),
      identity: () => 'fixture|key',
      password: () => null,
      accessFailure: (_) {},
      store: store,
    );
    final network = NetworkController(reader: SampleInventoryReader());
    addTearDown(network.dispose);
    late AppLocalizations l;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: AppTheme.create(Brightness.light),
        home: Builder(
          builder: (context) {
            l = AppLocalizations.of(context);
            return Scaffold(
              body: ManagedTtDialog(
                serverId: 'fixture',
                spec: {
                  ...fixture.spec(),
                  'certificateId': '',
                  'listen': '0.0.0.0',
                },
                heldPorts: const [(address: '*', port: 443)],
                runner: runner,
                picker: FakeKeyPicker(),
                network: network,
                motion: MotionPreference.off,
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final port = find.byKey(const ValueKey('tt-port'));
    String text() => tester.widget<TextField>(port).controller!.text;
    expect(text(), '8443');
    await tester.enterText(find.byKey(const ValueKey('tt-port')), '443');
    await tester.pumpAndSettle();
    expect(find.text(l.vpnPortTaken), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('tt-listen')), '::');
    await tester.pumpAndSettle();
    expect(text(), '443');
    await tester.pumpWidget(const SizedBox());
    runner.dispose();
  });

  testWidgets('a new endpoint listens on the first public IPv4', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(700, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryRunnerJournal();
    final runner = RunnerController(
      serverId: 'sample-vps',
      transport: () => CertificateTransport(store),
      identity: () => 'sample-vps|key',
      password: () => null,
      accessFailure: (_) {},
      store: store,
    );
    final network = NetworkController(reader: const SampleInventoryReader());
    addTearDown(network.dispose);
    TextEditingController field(String key) =>
        tester.widget<TextField>(find.byKey(ValueKey('tt-$key'))).controller!;
    Future<void> open({bool existing = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: AppTheme.create(Brightness.light),
          home: Scaffold(
            body: ManagedTtDialog(
              key: UniqueKey(),
              serverId: 'sample-vps',
              spec: {
                ...fixture.spec(),
                'certificateId': '',
                'listen': '0.0.0.0',
              },
              existing: existing,
              // 443 is taken on another address only: busy for 0.0.0.0.
              heldPorts: const [(address: '10.0.0.5', port: 443)],
              runner: runner,
              picker: FakeKeyPicker(),
              network: network,
              motion: MotionPreference.off,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // 0.0.0.0 only until the inventory names the server's public IPv4; the
    // port is picked again for that address.
    await open();
    expect((field('listen').text, field('port').text), ('0.0.0.0', '8443'));
    await tester.runAsync(network.load);
    await tester.pumpAndSettle();
    expect(
      (field('listen').text, field('port').text),
      ('93.184.215.14', '443'),
    );
    // The person's choice is kept when the inventory refreshes.
    await tester.enterText(find.byKey(const ValueKey('tt-listen')), '0.0.0.0');
    network.accept(network.inventory!);
    await tester.pumpAndSettle();
    expect(field('listen').text, '0.0.0.0');
    await open();
    expect(
      (field('listen').text, field('port').text),
      ('93.184.215.14', '443'),
    );
    // A saved endpoint keeps its own address and port.
    await open(existing: true);
    expect((field('listen').text, field('port').text), ('0.0.0.0', '443'));
    await tester.pumpWidget(const SizedBox());
    runner.dispose();
  });

  testWidgets(
    'Issue stays visible while another server job runs and says why it waits',
    (tester) async {
      tester.view.physicalSize = const Size(700, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryRunnerJournal();
      final remote = CertificateTransport(store);
      final runner = RunnerController(
        serverId: 'fixture',
        transport: () => remote,
        identity: () => 'fixture|key',
        password: () => null,
        accessFailure: (_) {},
        store: store,
      );
      final network = NetworkController(reader: SampleInventoryReader());
      addTearDown(network.dispose);
      await tester.runAsync(network.load);
      await runner.refresh(prepare: true);
      // AmneziaWG is being built: the server runs one job at a time.
      runner.jobs = [
        runnerJob('b' * 32, kind: 'component_install', status: 'running'),
      ];
      late AppLocalizations l;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: AppTheme.create(Brightness.light),
          home: Builder(
            builder: (context) {
              l = AppLocalizations.of(context);
              return Scaffold(
                body: ManagedTtDialog(
                  serverId: 'fixture',
                  spec: {...fixture.spec(), 'certificateId': ''},
                  runner: runner,
                  picker: FakeKeyPicker(),
                  network: network,
                  motion: MotionPreference.off,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final issue = find.byKey(const ValueKey('tt-issue-certificate'));
      expect(issue, findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(issue).onPressed, isNull);
      expect(find.text(l.ttIssueWaiting), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      runner.dispose();
    },
  );

  testWidgets(
    'A certificate row deletes after a confirmation; ACME has nothing to edit',
    (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryRunnerJournal();
      final remote = CertificateTransport(store);
      final runner = RunnerController(
        serverId: 'fixture',
        transport: () => remote,
        identity: () => 'fixture|key',
        password: () => null,
        accessFailure: (_) {},
        store: store,
      );
      final network = NetworkController(reader: SampleInventoryReader());
      addTearDown(network.dispose);
      await runner.refresh(prepare: true);
      final certificate = <String, Object?>{
        'id': 'c' * 32,
        'domain': 'vpn.example.com',
        'mode': 'acme',
        'expiresAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 90 * 86400,
        'configuration': {'domain': 'vpn.example.com'},
      };
      remote.certificates.add(certificate);
      runner.ttCertificates = {
        'certificates': [certificate],
      };
      late AppLocalizations l;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: AppTheme.create(Brightness.light),
          home: Builder(
            builder: (context) {
              l = AppLocalizations.of(context);
              return Scaffold(
                body: SingleChildScrollView(
                  child: TtCertificates(
                    runner: runner,
                    picker: FakeKeyPicker(),
                    network: network,
                    motion: MotionPreference.off,
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Tapping the row shows the details; ACME offers no edit there.
      await tester.tap(find.text('vpn.example.com'));
      await tester.pumpAndSettle();
      expect(find.text(l.ttRenewAcme), findsOneWidget);
      expect(find.byKey(const ValueKey('tt-certificate-edit')), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      final delete = find.byKey(ValueKey('tt-certificate-delete-${'c' * 32}'));
      expect(find.byTooltip(l.vpnEdit), findsNothing);
      // In use: the server refuses and says why; nothing is removed.
      remote.planCode = 'tt_certificate_in_use';
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('tt-certificate-delete-confirm')),
      );
      await tester.pumpAndSettle();
      expect(remote.planned, {'id': 'c' * 32, 'remove': true});
      expect(find.text(l.ttCertInUse), findsOneWidget);
      expect(remote.removed, isEmpty);
      ScaffoldMessenger.of(
        tester.element(find.byType(TtCertificates)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      // Cancelling the confirmation plans nothing.
      remote.planned = null;
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.sshCancel).last);
      await tester.pumpAndSettle();
      expect(remote.planned, isNull);
      // Unused: the plan is applied at once.
      remote.planCode = 'ok';
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('tt-certificate-delete-confirm')),
      );
      await tester.pumpAndSettle();
      expect(remote.removed, ['c' * 32]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      runner.dispose();
    },
  );

  for (final status in ['succeeded', 'failed', 'cancelled', 'running']) {
    testWidgets('a certificate removal that ends $status '
        '${status == 'succeeded' ? 'is' : 'is not'} confirmed', (tester) async {
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add(call.arguments as String);
          }
          return null;
        },
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
      final store = MemoryRunnerJournal();
      final remote = CertificateTransport(store)..removal = status;
      final runner = RunnerController(
        serverId: 'fixture',
        transport: () => remote,
        identity: () => 'fixture|key',
        password: () => null,
        accessFailure: (_) {},
        store: store,
      );
      final network = NetworkController(reader: SampleInventoryReader());
      addTearDown(network.dispose);
      await runner.refresh(prepare: true);
      final certificate = <String, Object?>{
        'id': 'c' * 32,
        'domain': 'vpn.example.com',
        'mode': 'acme',
        'expiresAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 90 * 86400,
        'configuration': {'domain': 'vpn.example.com'},
      };
      remote.certificates.add(certificate);
      runner.ttCertificates = {
        'certificates': [certificate],
      };
      late AppLocalizations l;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: AppTheme.create(Brightness.light),
          home: Builder(
            builder: (context) {
              l = AppLocalizations.of(context);
              return Scaffold(
                body: SingleChildScrollView(
                  child: TtCertificates(
                    runner: runner,
                    picker: FakeKeyPicker(),
                    network: network,
                    motion: MotionPreference.off,
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('tt-certificate-delete-${'c' * 32}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('tt-certificate-delete-confirm')),
      );
      await tester.pumpAndSettle();
      // Queued is not removed: an unfinished job is waited for, at most
      // three minutes, and then reported as still running.
      if (status == 'running') {
        expect(haptics, isEmpty);
        await tester.pump(const Duration(minutes: 3));
        await tester.pumpAndSettle();
      }
      if (status == 'succeeded') {
        expect(haptics, ['HapticFeedbackType.mediumImpact']);
        expect(find.byType(SnackBar), findsNothing);
        expect(runner.ttCertificates?['certificates'], isEmpty);
      } else {
        expect(haptics, isEmpty);
        expect(
          find.text(switch (status) {
            'failed' => l.vpnFailed,
            'cancelled' => l.runnerCancelled,
            _ => l.runnerRunning,
          }),
          findsOneWidget,
        );
        expect(remote.removed, isEmpty);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      runner.dispose();
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
