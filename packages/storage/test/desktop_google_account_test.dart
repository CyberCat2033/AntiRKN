import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_integrations/antirkn_integrations.dart';
import 'package:antirkn_storage/antirkn_storage.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../integrations/test/fixtures/drive_fixture.dart';

final client = GoogleDesktopClient.parse(
  jsonEncode({
    'installed': {
      'project_id': 'public-project',
      'client_id': '123-desktop.apps.googleusercontent.com',
      'client_secret': 'public-client-secret',
      'auth_uri': 'https://accounts.google.com/o/oauth2/auth',
      'token_uri': 'https://oauth2.googleapis.com/token',
    },
  }),
);

class OAuth implements GoogleDesktopOAuth, GooglePublicationOAuth {
  int publications = 0;
  @override
  Future<GoogleOAuthTokens?> authorizePublications(
    GoogleDesktopClient client,
    GoogleOAuthCancellation cancellation,
  ) {
    publications++;
    return authorize(client, cancellation);
  }

  GoogleOAuthTokens? tokens = const GoogleOAuthTokens(
    'public-fixture-token',
    'public-refresh-token',
    Duration(hours: 1),
  );
  GoogleAccountIssue? error;
  int authorizations = 0, refreshes = 0;
  Future<void> Function(GoogleOAuthCancellation)? waiting;
  Future<void>? refreshGate;
  final refreshArguments = <String>[];
  final clients = <String>[];
  @override
  Future<GoogleOAuthTokens?> authorize(
    GoogleDesktopClient client,
    GoogleOAuthCancellation cancellation,
  ) async {
    authorizations++;
    clients.add('authorize ${client.clientId} ${client.clientSecret}');
    await waiting?.call(cancellation);
    if (error != null) throw GoogleAccountFailure(error!);
    return tokens;
  }

  @override
  Future<GoogleOAuthTokens> refresh(
    GoogleDesktopClient client,
    String token,
  ) async {
    refreshes++;
    refreshArguments.add(token);
    clients.add('refresh ${client.clientId} ${client.clientSecret}');
    if (refreshGate case final gate?) await gate;
    if (error != null) throw GoogleAccountFailure(error!);
    return tokens!;
  }
}

class Http implements DriveHttp {
  String id = 'public-account';
  String? photo;
  bool offline = false, reject = false;
  DriveHttp? drive;
  int identities = 0;
  @override
  Future<DriveHttpResponse> send(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    Uint8List? body,
    required int responseLimit,
  }) async {
    if (offline) throw const SyncTransportFailure(SyncTransportIssue.network);
    if (uri.path == '/drive/v3/about') {
      identities++;
      expect(headers['Authorization'], 'Bearer public-fixture-token');
      return DriveHttpResponse(
        200,
        {},
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'user': {
                'permissionId': id,
                'emailAddress': 'fixture@example.com',
                'displayName': 'Fixture',
                'photoLink': ?photo,
              },
            }),
          ),
        ),
      );
    }
    if (reject) {
      return DriveHttpResponse(401, {}, Uint8List.fromList(utf8.encode('{}')));
    }
    return drive!.send(
      method,
      uri,
      headers: headers,
      body: body,
      responseLimit: responseLimit,
    );
  }
}

class Keys implements VaultKeyStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String id) async => values[id];
  @override
  Future<void> write(String id, String value) async {
    values[id] = value;
  }

  @override
  Future<void> delete(String id) async {
    values.remove(id);
  }
}

class AndroidBridge
    implements GoogleAuthorizationBridge, PublicationGoogleAuthorizationBridge {
  @override
  Future<String?> authorizePublications({
    required bool interactive,
    String? email,
  }) => authorize(interactive: interactive, email: email);

  @override
  Future<String?> authorize({required bool interactive, String? email}) async =>
      'public-fixture-token';
  @override
  Future<void> clearToken() async {}
}

class Store implements GoogleSessionStore {
  String? value;
  bool fail = false;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> replace(String? expected, String? next) async {
    if (fail || expected != value) throw StateError('private-storage-error');
    value = next;
  }
}

Matcher issue(GoogleAccountIssue value) =>
    isA<GoogleAccountFailure>().having((e) => e.issue, 'issue', value);

void main() {
  late OAuth oauth;
  late Http http;
  late Store store;
  var now = DateTime.utc(2026, 9, 15);
  GoogleDesktopClient? embedded;
  DesktopGoogleAccountService service({GoogleSessionStore? secrets}) =>
      DesktopGoogleAccountService(
        store: secrets ?? store,
        oauth: oauth,
        loadClient: () async => client,
        embeddedClient: () => embedded,
        http: http,
        now: () => now,
      );
  setUp(() {
    oauth = OAuth();
    http = Http();
    store = Store();
    now = DateTime.utc(2026, 9, 15);
    embedded = null;
  });

  GoogleDesktopClient built({
    String project = 'public-project',
    String id = '123-desktop.apps.googleusercontent.com',
    String secret = 'rotated-client-secret',
  }) => GoogleDesktopClient.of(
    projectId: project,
    clientId: id,
    clientSecret: secret,
  );

  test(
    'a session of an imported client moves to the build client at the next sign-in',
    () async {
      await service().signIn(); // 0.1.2: the user's own Desktop JSON.
      embedded = built(id: '456-build.apps.googleusercontent.com');
      final upgraded = service();
      await upgraded.restore();
      // Another client id: its refresh token is kept until the build client
      // is refused, then a new sign-in is asked for, not a configuration error.
      oauth.error = GoogleAccountIssue.configuration;
      now = now.add(const Duration(hours: 2));
      await expectLater(
        upgraded.accessToken(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
      );
      expect(
        oauth.clients.last,
        'refresh 123-desktop.apps.googleusercontent.com public-client-secret',
      );
      expect((await service().restore()), isNotNull);
      oauth.error = null;
      await upgraded.signIn();
      expect(
        oauth.clients.last,
        'authorize 456-build.apps.googleusercontent.com rotated-client-secret',
      );
      expect(store.value, contains('456-build.apps.googleusercontent.com'));
      expect(store.value, isNot(contains('public-client-secret')));
    },
  );

  test('a rotated secret of the same client is taken from the build', () async {
    await service().signIn();
    embedded = built();
    final upgraded = service();
    await upgraded.restore();
    final key = upgraded.accountKey;
    now = now.add(const Duration(hours: 2));
    expect(await upgraded.accessToken(), 'public-fixture-token');
    expect(
      oauth.clients.last,
      'refresh 123-desktop.apps.googleusercontent.com rotated-client-secret',
    );
    expect(upgraded.accountKey, key);
    expect(store.value, contains('rotated-client-secret'));
    expect(store.value, isNot(contains('public-client-secret')));
    expect(store.value, contains('public-refresh-token'));
  });

  test(
    'a refused build client stays a configuration error, not a sign-in loop',
    () async {
      embedded = built(secret: client.clientSecret);
      final account = service();
      await account.signIn();
      oauth.error = GoogleAccountIssue.configuration;
      now = now.add(const Duration(hours: 2));
      await expectLater(
        account.accessToken(),
        throwsA(issue(GoogleAccountIssue.configuration)),
      );
      expect(store.value, isNot(contains('"reauthorize":true')));
    },
  );

  test('compiled-in desktop client is validated; absent defines fall back', () {
    expect(
      embeddedDesktopGoogleClient(
        projectId: '',
        clientId: '',
        clientSecret: '',
      ),
      isNull,
    );
    final embedded = embeddedDesktopGoogleClient(
      projectId: client.projectId,
      clientId: client.clientId,
      clientSecret: client.clientSecret,
    )!;
    expect(embedded.encode(), client.encode());
    for (final broken in [
      ('', client.clientId, client.clientSecret),
      (client.projectId, client.clientId, ''),
      (client.projectId, '', client.clientSecret),
      (client.projectId, 'evil.example.com', client.clientSecret),
    ]) {
      expect(
        () => embeddedDesktopGoogleClient(
          projectId: broken.$1,
          clientId: broken.$2,
          clientSecret: broken.$3,
        ),
        throwsA(
          isA<GoogleAccountFailure>().having(
            (e) => e.issue,
            'issue',
            GoogleAccountIssue.configuration,
          ),
        ),
      );
    }
  });

  test(
    'publication consent is retained across restart and refresh; denial preserves session',
    () async {
      final first = service();
      await first.signIn();
      final binding = first.accountKey;
      expect(first.publicationAuthorized, isTrue);
      oauth.error = GoogleAccountIssue.denied;
      await expectLater(
        first.authorizePublications(),
        throwsA(issue(GoogleAccountIssue.denied)),
      );
      expect(first.accountKey, binding);
      expect(first.publicationAuthorized, isTrue);
      oauth.error = null;
      await first.authorizePublications();
      expect(first.publicationAuthorized, isTrue);
      final restored = service();
      await restored.restore();
      expect(restored.publicationAuthorized, isTrue);
      expect(restored.accountKey, binding);
      now = now.add(const Duration(hours: 2));
      await restored.accessToken();
      expect(restored.publicationAuthorized, isTrue);
      final again = service();
      await again.restore();
      expect(again.publicationAuthorized, isTrue);
      await again.signOut();
      expect(again.publicationAuthorized, isFalse);
    },
  );
  test(
    'a refresh stores the newer profile of the same account, e.g. its picture',
    () async {
      // Stored before the picture was kept: no 'photo'.
      await service().signIn();
      final old = service();
      expect((await old.restore())!.photoUrl, isNull);
      final key = old.accountKey;
      const photo = 'https://lh3.googleusercontent.com/a/fixture=s64';
      http.photo = photo;
      expect(await old.accessToken(), 'public-fixture-token');
      expect(old.account!.photoUrl, photo);
      expect(old.accountKey, key);
      expect(store.value, contains('public-refresh-token'));
      expect((await service().restore())!.photoUrl, photo);
      // A failed profile write keeps the access; the next refresh retries.
      now = now.add(const Duration(hours: 2));
      http.photo = null;
      store.fail = true;
      expect(await old.accessToken(), 'public-fixture-token');
      store.fail = false;
      expect((await service().restore())!.photoUrl, photo);
    },
  );
  test(
    'local restore, cached access, expiry refresh and rotation keep provider identity and binding',
    () async {
      final first = service();
      expect(await first.restore(), isNull);
      final account = await first.signIn();
      final binding = first.accountKey;
      expect(account!.permissionId, 'public-account');
      expect(store.value, isNot(contains('public-fixture-token')));
      await first.accessToken();
      await first.accessToken();
      expect(oauth.refreshes, 0);
      await first.close();
      final second = service();
      final count = http.identities;
      await second.restore();
      expect(http.identities, count);
      expect(second.accountKey, binding);
      expect(await second.accessToken(), 'public-fixture-token');
      expect(oauth.refreshes, 1);
      now = now.add(const Duration(hours: 2));
      oauth.tokens = const GoogleOAuthTokens(
        'public-fixture-token',
        'rotated-refresh',
        Duration(hours: 1),
      );
      await second.accessToken();
      expect(store.value, contains('rotated-refresh'));
      now = now.add(const Duration(hours: 2));
      oauth.tokens = const GoogleOAuthTokens(
        'public-fixture-token',
        null,
        Duration(hours: 1),
      );
      await second.accessToken();
      expect(oauth.refreshArguments.last, 'rotated-refresh');
      expect(store.value, contains('rotated-refresh'));
      expect(second.accountKey, binding);
      await second.close();
    },
  );

  test(
    'cancel, denied login, failed readback and failed save preserve previous account',
    () async {
      final auth = service();
      await auth.signIn();
      final previous = store.value, binding = auth.accountKey;
      oauth.tokens = null;
      expect(await auth.signIn(), isNull);
      oauth.error = GoogleAccountIssue.denied;
      await expectLater(
        auth.signIn(),
        throwsA(issue(GoogleAccountIssue.denied)),
      );
      oauth.error = null;
      oauth.tokens = const GoogleOAuthTokens(
        'public-fixture-token',
        'new-refresh',
        Duration(hours: 1),
      );
      http.offline = true;
      await expectLater(
        auth.signIn(),
        throwsA(issue(GoogleAccountIssue.network)),
      );
      http.offline = false;
      http.id = 'other-account';
      store.fail = true;
      await expectLater(
        auth.signIn(),
        throwsA(issue(GoogleAccountIssue.storage)),
      );
      expect(store.value, previous);
      expect(auth.accountKey, binding);
      await auth.close();
    },
  );

  test(
    '401 invalidates cached access; revoked refresh persists reauthorization without retry storms',
    () async {
      final auth = service();
      await auth.signIn();
      http.reject = true;
      final remote = GoogleDriveSyncStore(tokens: auth, http: http);
      await expectLater(
        remote.findSnapshot(),
        throwsA(
          isA<SyncTransportFailure>().having(
            (e) => e.issue,
            'issue',
            SyncTransportIssue.unauthorized,
          ),
        ),
      );
      expect(await auth.accessToken(), 'public-fixture-token');
      expect(oauth.refreshes, 1);
      now = now.add(const Duration(hours: 2));
      oauth.error = GoogleAccountIssue.network;
      final previous = store.value;
      await expectLater(
        auth.accessToken(),
        throwsA(issue(GoogleAccountIssue.network)),
      );
      expect(store.value, previous);
      oauth.error = GoogleAccountIssue.reauthorize;
      await expectLater(
        remote.findSnapshot(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
      );
      final requests = oauth.refreshes;
      await auth.close();
      final reopened = service();
      expect(await reopened.restore(), isNotNull);
      expect(reopened.publicationAuthorized, isFalse);
      await expectLater(
        reopened.accessToken(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
      );
      expect(oauth.refreshes, requests);
      oauth.error = null;
      await reopened.signIn();
      expect(await reopened.accessToken(), 'public-fixture-token');
      await reopened.close();
    },
  );

  test(
    'refreshed token for another identity never reaches Drive operations',
    () async {
      final auth = service();
      await auth.signIn();
      http.id = 'other';
      now = now.add(const Duration(hours: 2));
      await expectLater(
        auth.accessToken(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
      );
      expect((await auth.restore())!.permissionId, 'public-account');
      await auth.close();
    },
  );

  test(
    'logout is local, atomic on failure, and invalidates a second process cached session',
    () async {
      final first = service();
      await first.signIn();
      final second = service();
      await second.restore();
      await second.accessToken();
      store.fail = true;
      await expectLater(
        first.signOut(),
        throwsA(issue(GoogleAccountIssue.storage)),
      );
      expect(await first.accessToken(), 'public-fixture-token');
      store.fail = false;
      http.offline = true;
      await first.signOut();
      expect(store.value, isNull);
      await expectLater(
        second.accessToken(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
      );
      expect(await service().restore(), isNull);
      expect(() => first.accountKey, throwsA(isA<SyncTransportFailure>()));
      http.offline = false;
      await first.signIn();
      await expectLater(
        second.accessToken(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
        reason:
            'new login has a fresh session ID even for the same refresh token',
      );
      http.id = 'another-account';
      final before = first.accountKey;
      await first.signIn();
      expect(first.accountKey, isNot(before));
      expect((await service().restore())!.permissionId, 'another-account');
      await first.close();
      await second.close();
    },
  );

  test(
    'close cancels pending browser and joins late result without saving credentials',
    () async {
      final auth = service();
      final entered = Completer<void>();
      oauth.waiting = (cancellation) async {
        entered.complete();
        await cancellation.whenCancelled;
      };
      final attempt = auth.signIn();
      await entered.future;
      await expectLater(auth.signIn(), throwsA(issue(GoogleAccountIssue.busy)));
      await auth.close();
      expect(await attempt, isNull);
      expect(store.value, isNull);
      expect(http.identities, 0);
    },
  );

  test('concurrent accessToken calls queue and share one refresh', () async {
    final auth = service();
    await auth.signIn();
    now = now.add(const Duration(hours: 2));
    final gate = Completer<void>();
    oauth.refreshGate = gate.future;
    final results = Future.wait([auth.accessToken(), auth.accessToken()]);
    await Future<void>.delayed(Duration.zero);
    expect(oauth.refreshes, 1);

    gate.complete();
    expect(await results, ['public-fixture-token', 'public-fixture-token']);
    expect(oauth.refreshes, 1);
    await auth.close();
  });

  test(
    'refresh rejects interactive sign-in and releases restore after an exception',
    () async {
      final auth = service();
      await auth.signIn();
      now = now.add(const Duration(hours: 2));
      final gate = Completer<void>();
      oauth.refreshGate = gate.future;
      final refresh = expectLater(
        auth.accessToken(),
        throwsA(issue(GoogleAccountIssue.storage)),
      );
      var restoreCompleted = false;
      final restore = auth.restore().then((account) {
        restoreCompleted = true;
        return account;
      });
      await expectLater(auth.signIn(), throwsA(issue(GoogleAccountIssue.busy)));
      expect(restoreCompleted, isFalse);
      expect(oauth.authorizations, 1);
      expect(oauth.refreshes, 1);

      gate.completeError(StateError('fixture'));
      await refresh;
      expect((await restore)?.permissionId, 'public-account');
      oauth.refreshGate = null;
      expect(await auth.accessToken(), 'public-fixture-token');
      await auth.close();
    },
  );

  test('close waits for a refresh and rejects queued and new calls', () async {
    final auth = service();
    await auth.signIn();
    now = now.add(const Duration(hours: 2));
    final gate = Completer<void>();
    oauth.refreshGate = gate.future;
    final refresh = auth.accessToken();
    await Future<void>.delayed(Duration.zero);
    expect(oauth.refreshes, 1);
    final queued = expectLater(
      auth.signOut(),
      throwsA(issue(GoogleAccountIssue.unavailable)),
    );
    var closeCompleted = false;
    final close = auth.close().then((_) {
      closeCompleted = true;
    });
    await expectLater(
      auth.signIn(),
      throwsA(issue(GoogleAccountIssue.unavailable)),
    );
    expect(closeCompleted, isFalse);

    gate.complete();
    expect(await refresh, 'public-fixture-token');
    await queued;
    await close;
    expect(auth.account, isNull);
    expect(store.value, isNotNull);
  });

  test('sign-out waits for a refresh', () async {
    final auth = service();
    await auth.signIn();
    now = now.add(const Duration(hours: 2));
    final gate = Completer<void>();
    oauth.refreshGate = gate.future;
    final refresh = auth.accessToken();
    final signOut = auth.signOut();
    await Future<void>.delayed(Duration.zero);
    expect(oauth.refreshes, 1);
    expect(store.value, isNotNull);

    gate.complete();
    expect(await refresh, 'public-fixture-token');
    await signOut;
    expect(auth.account, isNull);
    expect(store.value, isNull);
    await auth.close();
  });

  test(
    'encrypted file: restart, wrong key, corruption, stale writer, and logout tombstone',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'desktop-google-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/session');
      final encrypted = EncryptedGoogleSessionStore(
        file: file,
        key: SecretKeyData(List.filled(32, 1)),
      );
      final auth = service(secrets: encrypted);
      await auth.signIn();
      final bytes = await file.readAsString();
      for (final text in [
        'public-refresh-token',
        'public-client-secret',
        'public-account',
        'fixture@example.com',
      ]) {
        expect(bytes, isNot(contains(text)));
      }
      final wrong = EncryptedGoogleSessionStore(
        file: file,
        key: SecretKeyData(List.filled(32, 2)),
      );
      await expectLater(
        service(secrets: wrong).restore(),
        throwsA(issue(GoogleAccountIssue.storage)),
      );
      final current = await encrypted.read();
      await expectLater(encrypted.replace(null, 'stale'), throwsA(anything));
      expect(await encrypted.read(), current);
      final restarted = service(secrets: encrypted);
      expect(await restarted.restore(), isNotNull);
      await restarted.signOut();
      expect(await encrypted.read(), isNull);
      expect(await file.readAsString(), isNot(bytes));
      await file.writeAsString(bytes.replaceFirst('box', 'damaged'));
      await expectLater(
        restarted.restore(),
        throwsA(issue(GoogleAccountIssue.storage)),
      );
      await auth.close();
      await restarted.close();
    },
  );

  test(
    'desktop and Android accounts share one snapshot; offline upload retries without losing local data',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'desktop-android-sync-',
      );
      final drive = DriveFixture();
      await drive.start();
      http.drive = drive;
      final databases = <WorkspaceDatabase>[];
      final sessions = <AutoSyncSession>[];
      WorkspaceDatabase database(String name, int key) {
        final db = WorkspaceDatabase.open(
          '${directory.path}/$name.sqlite',
          key: SecretKeyData(List.filled(32, key)),
        );
        databases.add(db);
        return db;
      }

      addTearDown(() async {
        for (final s in sessions) {
          await s.close();
        }
        for (final d in databases) {
          await d.close();
        }
        await drive.close();
        await directory.delete(recursive: true);
      });
      Future<AutoSyncSession> open(
        WorkspaceDatabase db,
        SyncAccessTokenProvider tokens,
      ) async {
        final s = await db.openAutoSync(
          tokens,
          remote: GoogleDriveSyncStore(tokens: tokens, http: http),
        );
        sessions.add(s);
        return s;
      }

      Future<void> upload(AutoSyncSession session, {bool retry = false}) async {
        await session.exchange(
          cancellation: SyncCancellation(),
          apply: (_) async => true,
          forceRecovery: retry,
        );
      }

      final linux = database('linux', 41);
      await linux.writeDraft('initial template');
      final desktop = service(secrets: linux.googleSessionStore());
      await desktop.signIn();
      final phone = AndroidGoogleAccountService(
        projectId: client.projectId,
        keys: Keys(),
        bridge: AndroidBridge(),
        http: http,
        supported: true,
      );
      await phone.signIn();
      expect(phone.accountKey, desktop.accountKey);
      final a = await open(linux, desktop);
      http.reject = true;
      await expectLater(upload(a), throwsA(isA<SyncTransportFailure>()));
      http.reject = false;
      await upload(a, retry: true);
      expect(oauth.refreshes, 1);

      var android = database('android', 42);
      expect(
        await android.pullCurrentSnapshot(
          phone,
          remote: GoogleDriveSyncStore(tokens: phone, http: http),
        ),
        isTrue,
      );
      await android.close();
      android = database('android', 42);
      expect(await android.readDraft(), 'initial template');
      expect(await android.googleSessionStore().read(), isNull);
      final b = await open(android, phone);
      await android.writeDraft('from phone');
      http.offline = true;
      await expectLater(upload(b), throwsA(anything));
      http.offline = false;
      await upload(b, retry: true);
      expect(
        await linux.pullCurrentSnapshot(
          desktop,
          remote: GoogleDriveSyncStore(tokens: desktop, http: http),
        ),
        isTrue,
      );
      expect(await linux.googleSessionStore().read(), isNotNull);
      await linux.close();
      final refreshed = database('linux', 41);
      expect(await refreshed.readDraft(), 'from phone');
      await desktop.close();
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
