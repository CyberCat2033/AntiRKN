import 'dart:async';
import 'dart:convert';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/vpn/vpn_controller.dart';
import 'package:antirkn_profile_compiler/antirkn_profile_compiler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'vpn_controller_test.dart' as f;
import 'awg_test.dart' as awg;
import 'tt_test.dart' as tt;

class DeviceStore extends f.MemoryVpn implements WorkspaceIdentityStore {
  DeviceStore(this.device);
  final String device;
  @override
  Future<WorkspaceIdentity> readWorkspaceIdentity() async =>
      WorkspaceIdentity(workspaceId: '0' * 32, deviceId: device);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class CountingStore extends f.MemoryVpn {
  int writes = 0;
  int? failAt;

  @override
  Future<int> writeVpn(String source, {required int expectedRevision}) {
    writes++;
    if (writes == failAt) {
      throw const VaultFailure(VaultIssue.writeFailed);
    }
    return super.writeVpn(source, expectedRevision: expectedRevision);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  VpnUser user(VpnController c) =>
      c.workspace.users.singleWhere((u) => u.id == f.alice);

  test(
    'batch deletion validates the complete selection and commits before offline revocation',
    () async {
      final store = f.MemoryVpn();
      final c = f.controller(store, {});
      addTearDown(c.dispose);
      await f.setup(c);
      final reviewed = c.workspace.users.toList();
      await c.saveUser(VpnUser(id: f.bob, login: 'bob', name: 'Changed'));
      await c.deleteUsers(reviewed);
      expect(c.error, 'vpn_conflict');
      expect(c.workspace.users.every((u) => !u.deleted), true);
      final current = c.workspace.users.toList();
      store.fail = true;
      await c.deleteUsers(current);
      expect(c.error, 'vpn_storage');
      expect(c.workspace.users.every((u) => !u.deleted), true);
      store.fail = false;
      await c.deleteUsers(current);
      expect(c.workspace.users.every((u) => u.deleted), true);
      expect(c.pendingRevocations, hasLength(2));
      final restored = f.controller(store, {});
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.pendingRevocations, hasLength(2));
    },
  );

  test(
    'offline deletion persists; restart revokes both servers; same login can be added again',
    () async {
      final store = f.MemoryVpn(), remotes = <String, f.Remote>{};
      remotes.addAll({'one': f.Remote(store), 'two': f.Remote(store)});
      var c = f.controller(store, remotes);
      await f.setup(c);
      await c.prepare();
      await c.apply();
      final one = remotes.remove('one')!;
      await c.deleteUser(user(c));
      expect(user(c).deleted, true);
      expect(user(c).enabled, false);
      expect(user(c).deletionComplete, false);
      expect(c.hasRunning, false);
      expect(c.hasPendingRevocation('one'), true);
      expect(c.results.containsKey(f.alice), false);
      expect(c.workspace.profiles.containsKey(f.alice), false);
      expect((jsonDecode(store.raw!) as Map)['version'], 4);
      c.dispose();
      c = f.controller(store, remotes);
      addTearDown(c.dispose);
      await c.load();
      remotes['one'] = one;
      await c.reconcile();
      expect(c.error, isNull);
      expect(user(c).deletionComplete, true);
      for (final remote in remotes.values) {
        expect(remote.submissions.length, 2);
        for (final resource in remote.state) {
          final clients = resource['clients'] as List;
          expect(
            clients.singleWhere((u) => u['id'] == f.alice)['enabled'],
            false,
          );
          expect(clients.singleWhere((u) => u['id'] == f.bob)['enabled'], true);
        }
      }
      await c.saveUser(VpnUser(id: 'c' * 32, login: 'alice', name: 'Alice'));
      expect(c.error, isNull);
      expect(
        c.workspace.users
            .where((u) => !u.deleted && u.login == 'alice')
            .single
            .id,
        'c' * 32,
      );
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      expect(c.error, 'vpn_user_deleted');
    },
  );

  test(
    'force-hidden deletion does not invisibly block a later client addition',
    () async {
      final store = f.MemoryVpn();
      final server = f.Remote(store);
      final remotes = <String, f.Remote>{'one': server};
      var reconnect = false;
      VpnController controller() => VpnController(
        repository: store,
        template: () => f.template,
        remote: (id) => remotes[id] == null
            ? null
            : VpnRemote(
                transport: remotes[id]!,
                panelId: f.panel,
                identity: 'identity-$id',
              ),
        connectForDeletion: (_) async => false,
        connectForAction: (_) async {
          if (!reconnect) return false;
          remotes['one'] = server;
          return true;
        },
        timer: (duration, callback) => Timer(Duration.zero, () {}),
      );

      var c = controller();
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      await c.saveInbound(f.inbound('one', '1' * 32));
      await c.prepareAndApply();
      expect(c.results[f.alice]!.hasBlockingErrors, false);

      remotes.clear();
      await c.deleteUser(user(c));
      c.dispose();
      final saved = jsonDecode(store.raw!) as Map<String, dynamic>;
      final deleted = (saved['users'] as List).single as Map<String, dynamic>;
      final target = (deleted['deletion']['targets']['one'] as Map);
      target['connectionAttempts'] = 3;
      target['connectAfter'] = 0;
      store.raw = jsonEncode(saved);

      c = controller();
      addTearDown(c.dispose);
      await c.load();
      expect(c.canForceDelete(user(c)), true);
      await c.forceDeleteClient(f.alice);
      expect(user(c).deletion!['hidden'], true);
      expect(c.pendingRevocations, hasLength(1));
      expect(c.hasUnappliedActiveAccess, false);
      await c.recoverHiddenPendingAccessChanges();
      expect(c.pendingRevocations, hasLength(1));

      await c.saveUser(VpnUser(id: f.bob, login: 'bob', name: 'Bob'));
      expect(c.hasUnappliedActiveAccess, true);
      server.running = true;
      reconnect = true;
      await c.recoverHiddenPendingAccessChanges();

      expect(c.error, isNull);
      expect(user(c).deletionComplete, false);
      expect(c.pendingRevocations, hasLength(1));
      expect(c.results[f.bob]!.hasBlockingErrors, true);
      expect(c.workspace.servers['one']?['authorizedPayload'], isNotNull);

      server.running = false;
      for (final job in server.jobs.values) {
        job['status'] = 'succeeded';
        job['checkpoint'] = job['count'];
      }
      await c.reconcile();

      expect(c.error, isNull);
      expect(user(c).deletionComplete, true);
      expect(c.pendingRevocations, isEmpty);
      expect(c.results[f.bob]!.hasBlockingErrors, false);
      expect(c.workspace.profiles[f.bob]?['yaml'], contains('VLESS-Bob'));
      expect(
        server.state
            .expand((resource) => resource['clients'] as List)
            .where((client) => client['id'] == f.bob)
            .single['enabled'],
        true,
      );
    },
  );

  test('storage failure cannot revoke, hide client or delete file', () async {
    final store = f.MemoryVpn(), remotes = <String, f.Remote>{};
    remotes.addAll({'one': f.Remote(store), 'two': f.Remote(store)});
    final c = f.controller(store, remotes);
    addTearDown(c.dispose);
    await f.setup(c);
    await c.prepare();
    await c.apply();
    for (final remote in remotes.values) {
      remote.actions.clear();
    }
    store.fail = true;
    await c.deleteUser(user(c));
    expect(c.error, 'vpn_storage');
    expect(user(c).deleted, false);
    expect(remotes.values.expand((r) => r.actions), isEmpty);
  });
  test(
    'second device waits; offline or running jobs prevent takeover; completed job is reused',
    () async {
      final first = DeviceStore('a' * 32), second = DeviceStore('b' * 32);
      final remotes = <String, f.Remote>{
        'one': f.Remote(first),
        'two': f.Remote(first),
      };
      final a = f.controller(first, remotes);
      addTearDown(a.dispose);
      await f.setup(a);
      await a.prepare();
      await a.apply();
      remotes['one']!.loseReply = true;
      await a.deleteUser(user(a));
      expect(user(a).deletionComplete, false);
      second.raw = first.raw;
      second.revision = first.revision;
      final access = <String, f.Remote>{};
      final b = f.controller(second, access);
      addTearDown(b.dispose);
      await b.load();
      final before = remotes.values.fold<int>(
        0,
        (n, r) => n + r.actions.length,
      );
      await b.reconcile();
      expect(
        remotes.values.fold<int>(0, (n, r) => n + r.actions.length),
        before,
      );
      await b.retryDeletion(f.alice);
      expect(b.error, 'vpn_connection');
      expect(b.ownsDeletion(user(b)), false);
      access.addAll(remotes);
      final id = user(a).deletion!['targets']['one']['request']['id'] as String;
      final job = remotes['one']!.jobs[id]!;
      remotes['one']!.jobs[id] = {...job, 'status': 'running', 'checkpoint': 1};
      await b.retryDeletion(f.alice);
      expect(b.error, 'vpn_busy');
      expect(b.ownsDeletion(user(b)), false);
      remotes['one']!.jobs[id] = job;
      final submits = remotes['one']!.actions
          .where((v) => v == 'submit')
          .length;
      await b.retryDeletion(f.alice);
      expect(b.error, isNull);
      expect(b.ownsDeletion(user(b)), true);
      expect(user(b).deletionComplete, true);
      expect(
        remotes['one']!.actions.where((v) => v == 'submit').length,
        submits,
      );
    },
  );

  test(
    'lost submit reply recovers the existing ID without another submit',
    () async {
      final store = f.MemoryVpn(), remotes = <String, f.Remote>{};
      remotes.addAll({'one': f.Remote(store), 'two': f.Remote(store)});
      final c = f.controller(store, remotes);
      addTearDown(c.dispose);
      await f.setup(c);
      await c.prepare();
      await c.apply();
      remotes['one']!.loseReply = true;
      await c.deleteUser(user(c));
      final count = remotes['one']!.actions.where((a) => a == 'submit').length;
      expect(user(c).deletionComplete, false);
      await c.retryDeletion(f.alice);
      expect(c.error, isNull);
      expect(user(c).deletionComplete, true);
      expect(remotes['one']!.actions.where((a) => a == 'submit').length, count);
    },
  );

  test(
    'deletion preserves actual server resources and unrelated unapproved drafts',
    () async {
      final store = f.MemoryVpn(), remotes = <String, f.Remote>{};
      remotes.addAll({'one': f.Remote(store), 'two': f.Remote(store)});
      final c = f.controller(store, remotes);
      addTearDown(c.dispose);
      await f.setup(c);
      await c.prepare();
      await c.apply();
      final old = c.workspace.inbounds.first;
      await c.saveInbound(
        VlessInbound(
          serverId: old.serverId,
          spec: {...old.spec, 'name': 'Unapproved draft'},
        ),
      );
      await c.deleteUser(user(c));
      expect(user(c).deletionComplete, true);
      expect(remotes['one']!.state.first['spec']['name'], old.name);
      expect(
        c.workspace.inbounds.singleWhere((r) => r.id == old.id).name,
        'Unapproved draft',
      );
    },
  );

  test(
    'inconsistent access sets stop a target rather than granting unrelated users',
    () async {
      final store = f.MemoryVpn(), remotes = <String, f.Remote>{};
      remotes.addAll({'one': f.Remote(store), 'two': f.Remote(store)});
      final c = f.controller(store, remotes);
      addTearDown(c.dispose);
      await f.setup(c);
      await c.prepare();
      await c.apply();
      (remotes['one']!.state.first['clients'] as List).singleWhere(
        (u) => u['id'] == f.bob,
      )['enabled'] = false;
      await c.deleteUser(user(c));
      expect(user(c).deletionComplete, false);
      expect(user(c).deletion!['targets']['one']['error'], 'vpn_conflict');
      expect(remotes['one']!.submissions.length, 1);
      expect(user(c).deletion!['targets']['two']['status'], 'revoked');
    },
  );

  for (final protocol in ['awg', 'tt']) {
    test(
      '$protocol revokes only selected credentials and preserves node settings',
      () async {
        final store = f.MemoryVpn();
        final actual = protocol == 'awg'
            ? (awg.AwgRemote(store)..busyOnce = false)
            : (tt.TtRemote(store)..busyOnce = false);
        final target = protocol == 'awg' ? awgTarget('one') : ttTarget('one');
        final c = f.controller(store, {target: actual});
        addTearDown(c.dispose);
        await c.load();
        await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
        await c.saveUser(VpnUser(id: f.bob, login: 'bob', name: 'Bob'));
        if (protocol == 'awg') {
          await c.saveAwg(AwgInterface(serverId: 'one', spec: awg.spec()));
        } else {
          await c.saveTt(TrustTunnelEndpoint(serverId: 'one', spec: tt.spec()));
        }
        await c.prepare();
        await c.apply();
        final before = jsonEncode(actual.state.single['spec']);
        await c.deleteUser(user(c));
        expect(c.error, isNull);
        expect(user(c).deletionComplete, true);
        expect(jsonEncode(actual.state.single['spec']), before);
        final clients = actual.state.single['clients'] as List;
        expect(
          clients.singleWhere((u) => u['id'] == f.alice)['enabled'],
          false,
        );
        expect(clients.singleWhere((u) => u['id'] == f.bob)['enabled'], true);
      },
    );
  }

  test(
    'optional file cleanup retries separately after access revocation',
    () async {
      final c = f.controller(f.MemoryVpn(), {});
      addTearDown(c.dispose);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      var calls = 0;
      c.deletePublishedFile = (user, guard) async {
        await guard();
        expect(user.deleted, true);
        expect(user.revocationComplete, true);
        calls++;
        if (calls == 1) {
          throw const PublicationFailure(PublicationIssue.unauthorized);
        }
      };
      await c.deleteUser(
        user(c),
        file: {
          'accountKey': 'account',
          'fileId': 'exact-file',
          'registryId': 'registry',
          'folderId': 'folder',
        },
      );
      expect(user(c).revocationComplete, true);
      expect(user(c).deletionComplete, false);
      expect(user(c).deletion!['file']['error'], 'unauthorized');
      expect(c.hasRunning, false);
      await c.saveUser(VpnUser(id: 'c' * 32, login: 'alice', name: 'Alice'));
      await c.prepare();
      expect(c.error, isNull);
      await c.retryDeletion(f.alice);
      expect(user(c).deletionComplete, true);
      expect(calls, 2);
    },
  );
  test(
    'a busy runner makes a revocation wait, not fail, and it finishes on the next pass',
    () async {
      final store = f.MemoryVpn();
      final actual = awg.AwgRemote(store)..busyOnce = false;
      final c = f.controller(store, {awgTarget('one'): actual});
      addTearDown(c.dispose);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      await c.saveUser(VpnUser(id: f.bob, login: 'bob', name: 'Bob'));
      await c.saveAwg(AwgInterface(serverId: 'one', spec: awg.spec()));
      await c.prepare();
      await c.apply();
      // Another job runs on the server when the revocation is submitted.
      actual.busyOnce = true;
      await c.deleteUser(user(c));
      final waiting =
          (user(c).deletion!['targets'] as Map)[awgTarget('one')] as Map;
      expect(waiting['status'], 'waiting');
      expect(waiting['error'], isNull);
      expect(waiting['retryAt'], 0);
      expect(user(c).deletionComplete, false);

      await c.reconcile();
      expect(user(c).deletionComplete, true);
      final clients = actual.state.single['clients'] as List;
      expect(clients.singleWhere((u) => u['id'] == f.alice)['enabled'], false);
    },
  );

  test(
    'a revocation waits while another target of the same server runs its job',
    () async {
      final store = f.MemoryVpn();
      final vless = f.Remote(store);
      final amnezia = awg.AwgRemote(store)..busyOnce = false;
      final c = f.controller(store, {'one': vless, awgTarget('one'): amnezia});
      addTearDown(c.dispose);
      await f.setup(c);
      await c.saveAwg(AwgInterface(serverId: 'one', spec: awg.spec()));
      await c.prepare();
      await c.apply();
      expect(c.error, isNull);
      // Both runners keep a submitted job running.
      vless.running = true;
      amnezia.busyOnce = false;
      vless.actions.clear();
      amnezia.actions.clear();
      final submitsBefore = amnezia.submissions.length;
      await c.deleteUser(user(c));
      final targets = user(c).deletion!['targets'] as Map;
      final vlessTarget = targets['one'] as Map;
      final awgRecord = targets[awgTarget('one')] as Map;
      // Exactly one target of the server was submitted; the other waits
      // without an error and without a refused submission.
      final submitted = [
        if (vless.actions.contains('submit')) 'one',
        if (amnezia.submissions.length > submitsBefore) awgTarget('one'),
      ];
      expect(submitted, hasLength(1));
      final other = submitted.single == 'one' ? awgRecord : vlessTarget;
      expect(other['status'], 'waiting');
      expect(other['error'], isNull);
      for (final record in [vlessTarget, awgRecord]) {
        expect(record['error'], isNull);
      }
    },
  );

  test(
    'proxy names append inbound only for multiple VLESS and keep stable duplicate suffixes',
    () async {
      final store = f.MemoryVpn();
      final c = f.controller(store, {
        'one': f.Remote(store),
        'two': f.Remote(store),
        awgTarget('one'): awg.AwgRemote(store)..busyOnce = false,
        ttTarget('one'): tt.TtRemote(store)..busyOnce = false,
      });
      addTearDown(c.dispose);
      await f.setup(c);
      for (final r in c.workspace.inbounds.toList()) {
        await c.saveInbound(
          VlessInbound(
            serverId: r.serverId,
            spec: {...r.spec, 'name': 'Node_${r.id[0]}'},
          ),
        );
      }
      await c.saveAwg(
        AwgInterface(
          serverId: 'one',
          spec: {...awg.spec(), 'id': 'd' * 32, 'name': 'Amnezia'},
        ),
      );
      await c.saveTt(
        TrustTunnelEndpoint(
          serverId: 'one',
          spec: {...tt.spec(), 'id': 'e' * 32, 'name': 'Trust'},
        ),
      );
      await c.prepare();
      await c.apply();
      expect(c.error, isNull);
      expect(
        awgUserAccesses(
          c.workspace,
          f.alice,
          serverNames: c.profileServerNames,
        ).single.name,
        'AmneziaWG-Alice_Server one',
      );
      expect(
        ttUserAccesses(
          c.workspace,
          f.alice,
          serverNames: c.profileServerNames,
        ).single.name,
        'TrustTunnel-Alice_Server one',
      );
      final vless = vlessUserAccesses(
        c.workspace,
        f.alice,
        serverNames: c.profileServerNames,
      );
      final expected = <String>{
        'VLESS-Alice_Server one-Node_1',
        'VLESS-Alice_Server one-Node_2',
        'VLESS-Alice_Server two-Node_3',
        'VLESS-Alice_Server two-Node_4',
      };
      expect(vless.map((p) => p.name).toSet(), expected);
      final before = awgUserAccesses(
        c.workspace,
        f.alice,
        serverNames: c.profileServerNames,
      ).single.fields;
      final renamed = c.workspace.copy(
        users: [
          VpnUser(id: f.alice, login: 'alice', name: 'USER'),
          c.workspace.users.last,
        ],
      );
      final after = awgUserAccesses(
        renamed,
        f.alice,
        serverNames: c.profileServerNames,
      ).single.fields;
      expect(after, {...before, 'name': 'AmneziaWG-USER_Server one'});
      final nodes = c.workspace.inbounds
          .map(
            (r) => VlessInbound(
              serverId: r.serverId,
              spec: {...r.spec, 'name': 'Same'},
            ),
          )
          .toList();
      final duplicate = c.workspace.copy(
        inbounds: nodes,
        servers: {
          for (final entry in c.workspace.servers.entries)
            entry.key: {
              ...entry.value,
              'observed': [
                for (final o in entry.value['observed'] as List? ?? [])
                  {
                    ...o as Map,
                    'spec':
                        nodes.where((r) => r.id == o['id']).firstOrNull?.spec ??
                        o['spec'],
                  },
              ],
            },
        },
      );
      final names = vlessUserAccesses(
        duplicate,
        f.alice,
        serverNames: c.profileServerNames,
      ).map((p) => p.name).toSet();
      expect(names.length, nodes.length);
      expect(names, {
        'VLESS-Alice_Server one-Same',
        'VLESS-Alice_Server one-Same_2',
        'VLESS-Alice_Server two-Same',
        'VLESS-Alice_Server two-Same_2',
      });
      expect(
        vlessUserAccesses(
          duplicate.copy(inbounds: nodes.reversed.toList()),
          f.alice,
          serverNames: c.profileServerNames,
        ).map((p) => p.name).toSet(),
        names,
      );
    },
  );

  test(
    'deleteUsers returns immediately without blocking on remote server reconciliation when awaitReconcile is false',
    () async {
      final store = f.MemoryVpn(), remotes = <String, f.Remote>{};
      remotes.addAll({'one': f.Remote(store), 'two': f.Remote(store)});
      final c = f.controller(store, remotes);
      addTearDown(c.dispose);
      await f.setup(c);
      await c.prepare();
      await c.apply();

      final targetUser = user(c);
      await c.deleteUsers([targetUser]);

      expect(user(c).deleted, true);
      expect(user(c).enabled, false);

      // Wait for background reconciliation initiated by unawaited(reconcile()) to finish
      while (c.busy) {
        await Future<void>.delayed(Duration.zero);
      }

      expect(c.busy, false);
      expect(user(c).deletionComplete, true);
      expect(c.pendingRevocations, isEmpty);
    },
  );

  test(
    'forceDeleteClient triggers published file cleanup even when server is unreachable (Audit #23)',
    () async {
      final store = f.MemoryVpn();
      final c = f.controller(store, {});
      addTearDown(c.dispose);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      await c.saveInbound(f.inbound('one', '1' * 32));

      var fileDeleted = false;
      c.deletePublishedFile = (u, guard) async {
        await guard();
        fileDeleted = true;
      };

      await c.deleteUser(
        user(c),
        file: {
          'accountKey': 'account',
          'fileId': 'exact-file',
          'registryId': 'registry',
          'folderId': 'folder',
        },
      );

      // Simulate unreachable server with 3 failed connection attempts
      final saved = jsonDecode(store.raw!) as Map<String, dynamic>;
      final deleted =
          (saved['users'] as List).firstWhere((u) => u['id'] == f.alice)
              as Map<String, dynamic>;
      final target = (deleted['deletion']['targets']['one'] as Map);
      target['connectionAttempts'] = 3;
      target['connectAfter'] = 0;
      store.raw = jsonEncode(saved);

      await c.load();

      expect(c.canForceDelete(user(c)), true);
      expect(user(c).deletion!['file']['status'], 'waiting');
      expect(fileDeleted, false);

      // Force delete client when server is unreachable
      await c.forceDeleteClient(f.alice);

      // File must be deleted from Google Drive, not leaked
      expect(fileDeleted, true);
      expect(user(c).deletion!['hidden'], true);
      expect(user(c).deletion!['file']['status'], 'deleted');
      expect(user(c).deletion!['file']['error'], isNull);
    },
  );

  test(
    '_connectDeletionServers limits simultaneous physical servers to four',
    () async {
      final store = f.MemoryVpn();
      var concurrentConnections = 0;
      var maxConcurrent = 0;
      final connectedServers = <String>[];

      final c = f.controller(
        store,
        {},
        connectForDeletion: (serverId) async {
          concurrentConnections++;
          if (concurrentConnections > maxConcurrent) {
            maxConcurrent = concurrentConnections;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
          connectedServers.add(serverId);
          concurrentConnections--;
          return true;
        },
      );
      addTearDown(c.dispose);
      await c.load();
      await c.saveUser(VpnUser(id: f.alice, login: 'alice', name: 'Alice'));
      for (var index = 1; index <= 6; index++) {
        await c.saveInbound(f.inbound('server$index', '$index' * 32));
      }

      await c.deleteUsers([user(c)], awaitReconcile: true);

      expect(connectedServers, hasLength(6));
      expect(connectedServers.toSet(), hasLength(6));
      expect(maxConcurrent, 4);
    },
  );

  test('one connection round commits all deletion attempts together', () async {
    final store = CountingStore();
    final contacted = <String>[];
    final c = f.controller(
      store,
      {},
      connectForDeletion: (serverId) async {
        contacted.add(serverId);
        return false;
      },
    );
    addTearDown(c.dispose);
    await f.setup(c);
    final before = store.writes;

    await c.deleteUsers(c.workspace.users.toList(), awaitReconcile: true);

    expect(c.error, isNull);
    expect(contacted.toSet(), {'one', 'two'});
    expect(store.writes - before, 2); // Tombstones, then one round checkpoint.
    for (final deleted in c.workspace.users) {
      expect(deleted.deleted, true);
      for (final target in (deleted.deletion!['targets'] as Map).values) {
        expect(target['connectionAttempts'], 1);
        expect(target['error'], 'vpn_connection');
      }
    }
  });

  test('failed connection checkpoint leaves every tombstone waiting', () async {
    final store = CountingStore();
    final c = f.controller(store, {}, connectForDeletion: (_) async => false);
    addTearDown(c.dispose);
    await f.setup(c);
    store.failAt = store.writes + 2;

    await c.deleteUsers(c.workspace.users.toList(), awaitReconcile: true);

    expect(c.error, 'vpn_storage');
    expect(c.workspace.users.every((user) => user.deleted), true);
    for (final deleted in c.workspace.users) {
      for (final target in (deleted.deletion!['targets'] as Map).values) {
        expect(target['status'], 'waiting');
        expect(target.containsKey('connectionAttempts'), false);
      }
    }
  });

  test(
    'a connected server that cannot run VPN work names the blocker',
    () async {
      final store = f.MemoryVpn();
      var issue = 'vpn_panel_login';
      final c = f.controller(
        store,
        {},
        connectForDeletion: (_) async => true,
        remoteIssue: (_) => issue,
      );
      addTearDown(c.dispose);
      await f.setup(c);

      await c.deleteUser(user(c));
      for (final target in (user(c).deletion!['targets'] as Map).values) {
        expect(target['error'], 'vpn_panel_login');
        expect(target['connectionAttempts'], 0);
      }
      expect(c.attention.first.blocker, 'vpn_panel_login');

      // A busy runner is transient: the named blocker stays.
      issue = 'vpn_runner_busy';
      await c.retryDeletion(f.alice);
      expect(c.attention.first.blocker, 'vpn_panel_login');

      issue = 'vpn_runner_not_ready';
      await c.retryDeletion(f.alice);
      expect(c.attention.first.blocker, 'vpn_runner_not_ready');
    },
  );

  test('a removal owned by another device is named as such', () async {
    final store = f.MemoryVpn();
    final c = f.controller(store, {}, connectForDeletion: (_) async => false);
    addTearDown(c.dispose);
    await f.setup(c);
    await c.deleteUser(user(c));
    // The first controller has no device identity; this device has one.
    final mine = VpnController(
      repository: DeviceStore('d' * 32)
        ..raw = store.raw
        ..revision = store.revision,
      template: () => f.template,
      remote: (_) => null,
      timer: (d, cb) => Timer(Duration.zero, () {}),
    );
    addTearDown(mine.dispose);
    await mine.load();
    expect(mine.attention.first.blocker, 'vpn_deletion_other_device');
  });

  test('a refused SSH connection keeps its own reason', () async {
    final store = f.MemoryVpn();
    var issue = 'ssh:authentication';
    final c = f.controller(
      store,
      {},
      connectForDeletion: (_) async => false,
      remoteIssue: (_) => issue,
    );
    addTearDown(c.dispose);
    await f.setup(c);
    await c.deleteUser(user(c));
    for (final target in (user(c).deletion!['targets'] as Map).values) {
      expect(target['error'], 'ssh:authentication');
    }
    expect(c.attention.first.blocker, 'ssh:authentication');
    expect(c.attention.first.action, VpnAttentionAction.openServer);

    // A network failure is retried quietly until the third attempt.
    issue = 'ssh:network';
    await c.retryDeletion(f.alice);
    expect(c.attention.every((a) => !a.needsUser), true);
    expect(c.attention.first.removing.single.id, f.alice);
  });

  test(
    'an unreachable removal offers force deletion after three attempts',
    () async {
      final store = f.MemoryVpn();
      final c = f.controller(
        store,
        {},
        connectForDeletion: (_) async => false,
        remoteIssue: (_) => 'ssh:timeout',
      );
      await f.setup(c);
      await c.deleteUser(user(c));
      expect(c.attention.first.needsUser, false);
      c.dispose();
      final saved = jsonDecode(store.raw!) as Map<String, dynamic>;
      for (final deleted in saved['users'] as List) {
        if (deleted['deletion'] == null) continue;
        for (final target in (deleted['deletion']['targets'] as Map).values) {
          target['connectionAttempts'] = 3;
        }
      }
      store.raw = jsonEncode(saved);
      final later = f.controller(
        store,
        {},
        connectForDeletion: (_) async => false,
        remoteIssue: (_) => 'ssh:timeout',
      );
      addTearDown(later.dispose);
      await later.load();
      expect(later.attention.first.needsUser, true);
      expect(later.attention.first.action, VpnAttentionAction.forceDelete);
    },
  );

  test(
    'a running revocation is followed within a second, not by the 5 s timer',
    () async {
      final store = f.MemoryVpn();
      final one = f.Remote(store);
      final c = f.controller(store, {'one': one});
      addTearDown(c.dispose);
      await f.setup(c);
      await c.prepare(serverIds: {'one'});
      await c.apply();
      await c.reconcile();
      expect(c.error, isNull);
      // The runner takes the revocation and is still applying it.
      one.running = true;
      await c.deleteUser(user(c));
      final record = (user(c).deletion!['targets'] as Map)['one'] as Map;
      expect(record['status'], 'running');
      final state = c.attention
          .singleWhere((a) => a.serverId == 'one')
          .targets
          .singleWhere((t) => t.target == 'one');
      expect(state.code, 'vpn_revoking');
      expect(state.progress, isNotNull);
      // The job finishes on the server; the periodic timer of this
      // controller never fires, so only the follow-up pass can see it.
      for (final id in one.jobs.keys.toList()) {
        one.jobs[id] = {
          ...one.jobs[id]!,
          'status': 'succeeded',
          'checkpoint': one.jobs[id]!['count'],
        };
      }
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (!vpnRevocationSettled(
            (user(c).deletion!['targets'] as Map)['one'],
          ) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        vpnRevocationSettled((user(c).deletion!['targets'] as Map)['one']),
        true,
      );
    },
  );

  test('removing several clients revokes them in one job per target', () async {
    final store = f.MemoryVpn();
    final one = f.Remote(store), two = f.Remote(store);
    final c = f.controller(store, {'one': one, 'two': two});
    addTearDown(c.dispose);
    await f.setup(c);
    await c.prepare();
    await c.apply();
    await c.reconcile();
    final before = {one.submissions.length, two.submissions.length};
    expect(before, {1});
    await c.deleteUsers(c.workspace.users.toList(), awaitReconcile: true);
    expect(c.error, isNull);
    for (final remote in [one, two]) {
      expect(remote.submissions, hasLength(2));
      final revoked = remote.submissions.values.last['revokedUsers'] as List;
      expect(revoked.toSet(), {f.alice, f.bob});
    }
    expect(c.workspace.users.every((u) => u.deletionComplete), true);
    final requests = {
      for (final u in c.workspace.users)
        for (final t in (u.deletion!['targets'] as Map).values)
          (t['request'] as Map)['id'],
    };
    expect(requests, hasLength(2));
  });

  test('a single removal keeps the job ID older apps gave it', () async {
    final store = f.MemoryVpn();
    final one = f.Remote(store);
    final c = f.controller(store, {'one': one});
    addTearDown(c.dispose);
    await f.setup(c);
    await c.prepare(serverIds: {'one'});
    await c.apply();
    await c.deleteUser(user(c));
    final deletion = user(c).deletion!;
    expect(
      ((deletion['targets'] as Map)['one']['request'] as Map)['id'],
      vlessRevision({
        'deletion': deletion['id'],
        'target': 'one',
        'generation': 0,
      }).substring(0, 32),
    );
  });
}
