import 'dart:async';
import 'dart:convert';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_integrations/antirkn_integrations.dart';
import 'package:antirkn_storage/antirkn_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class Keys implements VaultKeyStore {
  final data = <String, String>{};
  bool fail = false;
  @override
  Future<String?> read(String id) async => data[id];
  @override
  Future<void> write(String id, String value) async {
    if (fail) throw StateError('fixture');
    data[id] = value;
  }

  @override
  Future<void> delete(String id) async {
    if (fail) throw StateError('fixture');
    data.remove(id);
  }
}

class Bridge
    implements GoogleAuthorizationBridge, PublicationGoogleAuthorizationBridge {
  int publications = 0;
  @override
  Future<String?> authorizePublications({
    required bool interactive,
    String? email,
  }) async {
    publications++;
    return authorize(interactive: interactive, email: email);
  }

  String? token = 'PRIVATE-ANDROID-TOKEN-FIXTURE';
  final calls = <bool>[];
  String? email;
  int cleared = 0;

  Future<String?>? silentResult;
  @override
  Future<String?> authorize({required bool interactive, String? email}) async {
    calls.add(interactive);
    this.email = email;
    if (silentResult case final result? when !interactive) return result;
    return token;
  }

  @override
  Future<void> clearToken() async {
    cleared++;
  }
}

class Http implements DriveHttp {
  int status = 200;
  String id = '123456';
  String? photo;
  int requests = 0;
  @override
  Future<DriveHttpResponse> send(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    Uint8List? body,
    required int responseLimit,
  }) async {
    requests++;
    expect(method, 'GET');
    expect(uri.path, '/drive/v3/about');
    expect(headers['Authorization'], 'Bearer PRIVATE-ANDROID-TOKEN-FIXTURE');
    return DriveHttpResponse(
      status,
      {},
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'user': {
              'permissionId': id,
              'emailAddress': 'fixture@example.com',
              'displayName': 'Fixture User',
              'photoLink': ?photo,
            },
          }),
        ),
      ),
    );
  }
}

Matcher issue(GoogleAccountIssue issue) =>
    isA<GoogleAccountFailure>().having((e) => e.issue, 'issue', issue);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Keys keys;
  late Bridge bridge;
  late Http http;
  AndroidGoogleAccountService service({
    String project = 'fixture-project',
    Duration authorizationTimeout = const Duration(seconds: 25),
    DateTime Function()? now,
  }) => AndroidGoogleAccountService(
    projectId: project,
    keys: keys,
    bridge: bridge,
    http: http,
    supported: true,
    authorizationTimeout: authorizationTimeout,
    now: now,
  );
  setUp(() {
    keys = Keys();
    bridge = Bridge();
    http = Http();
  });
  test(
    'real account readback before secure save; tokens never persist and restore is local',
    () async {
      final auth = service();
      expect(await auth.restore(), isNull);
      final account = await auth.signIn();
      expect(account!.email, 'fixture@example.com');
      expect(
        keys.data.values.single,
        isNot(contains('PRIVATE-ANDROID-TOKEN-FIXTURE')),
      );
      final requests = http.requests;
      final next = service();
      expect((await next.restore())!.permissionId, account.permissionId);
      expect(http.requests, requests);
      expect(next.accountKey, auth.accountKey);
      expect(await next.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
      expect(bridge.calls, [true, false]);
      expect(bridge.email, account.email);
    },
  );
  test(
    'a renewal stores the newer profile of the same account, e.g. its picture',
    () async {
      // Stored before the picture was kept: no 'photo'.
      await service().signIn();
      expect(service().account, isNull);
      final old = service();
      expect((await old.restore())!.photoUrl, isNull);
      final key = old.accountKey;
      const photo = 'https://lh3.googleusercontent.com/a/fixture=s64';
      http.photo = photo;
      await old.accessToken();
      expect(old.account!.photoUrl, photo);
      expect(old.accountKey, key);
      final restored = service();
      expect((await restored.restore())!.photoUrl, photo);
      // A failed write keeps the renewal and the profile in memory.
      http.photo = null;
      keys.fail = true;
      final next = service();
      await next.restore();
      expect(await next.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
      expect(next.account!.photoUrl, isNull);
      keys.fail = false;
      expect((await service().restore())!.photoUrl, photo);
    },
  );
  test(
    'cancel, network failure and storage failure preserve previous connected account',
    () async {
      final auth = service();
      await auth.signIn();
      final previous = keys.data.values.single;
      bridge.token = null;
      expect(await auth.signIn(), isNull);
      expect(keys.data.values.single, previous);
      bridge.token = 'PRIVATE-ANDROID-TOKEN-FIXTURE';
      for (final (status, accountIssue) in [
        (401, GoogleAccountIssue.reauthorize),
        (403, GoogleAccountIssue.denied),
        (503, GoogleAccountIssue.network),
      ]) {
        http.status = status;
        await expectLater(auth.signIn(), throwsA(issue(accountIssue)));
        expect(keys.data.values.single, previous);
      }
      http.status = 200;
      keys.fail = true;
      await expectLater(
        auth.signIn(),
        throwsA(issue(GoogleAccountIssue.storage)),
      );
      expect(keys.data.values.single, previous);
    },
  );
  test(
    'logout removes account; other project cannot reuse identity; silent switch is refused',
    () async {
      final auth = service();
      await auth.signIn();
      expect(await service(project: 'other-project').restore(), isNull);
      http.id = 'different';
      await expectLater(
        auth.accessToken(),
        throwsA(issue(GoogleAccountIssue.reauthorize)),
      );
      await auth.signOut();
      expect(keys.data, isEmpty);
      expect(bridge.cleared, 1);
      expect(() => auth.accountKey, throwsA(isA<SyncTransportFailure>()));
      expect(await service().restore(), isNull);
    },
  );
  test(
    'publication consent survives restore; silent renewal requests both scopes',
    () async {
      final first = service();
      await first.signIn();
      final binding = first.accountKey;
      expect(first.publicationAuthorized, isTrue);
      await first.authorizePublications();
      expect(first.publicationAuthorized, isTrue);
      expect(first.accountKey, binding);
      final restored = service();
      await restored.restore();
      expect(restored.publicationAuthorized, isTrue);
      await restored.accessToken();
      expect(bridge.publications, 3);
      expect(bridge.calls.last, isFalse);
      await restored.signOut();
      expect(restored.publicationAuthorized, isFalse);
    },
  );
  test('publication method channel explicitly requests extra scope', () async {
    const channel = MethodChannel('org.antirkn/google_authorization');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments, {
        'interactive': true,
        'email': null,
        'publications': true,
      });
      return 'fixture';
    });
    expect(
      await const MethodChannelGoogleAuthorization().authorizePublications(
        interactive: true,
      ),
      'fixture',
    );
  });
  test('unconfigured build fails before native authorization', () async {
    await expectLater(
      service(project: '').signIn(),
      throwsA(issue(GoogleAccountIssue.configuration)),
    );
    expect(bridge.calls, isEmpty);
    expect(http.requests, 0);
  });
  test(
    'missing build project hides but does not erase the saved account',
    () async {
      final configured = service();
      final account = await configured.signIn();
      final saved = keys.data.values.single;
      bridge.calls.clear();
      final unconfigured = service(project: '');
      expect(await unconfigured.restore(), isNull);
      await expectLater(
        unconfigured.signIn(),
        throwsA(issue(GoogleAccountIssue.configuration)),
      );
      expect(bridge.calls, isEmpty);
      expect(keys.data.values.single, saved);
      final restored = service();
      expect((await restored.restore())!.permissionId, account!.permissionId);
      expect(restored.accountKey, configured.accountKey);
    },
  );
  test(
    'method channel requests authorization and maps errors without exposing provider text',
    () async {
      const channel = MethodChannel('org.antirkn/google_authorization');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'authorize');
        expect(call.arguments, {'interactive': true, 'email': null});
        throw PlatformException(
          code: 'google_configuration',
          message: 'PRIVATE-PROVIDER-DETAIL',
        );
      });
      const native = MethodChannelGoogleAuthorization();
      try {
        await native.authorize(interactive: true);
        fail('expected');
      } on GoogleAccountFailure catch (e) {
        expect(e.issue, GoogleAccountIssue.configuration);
        expect(e.toString(), isNot(contains('PRIVATE-PROVIDER-DETAIL')));
      }
    },
  );
  test(
    'concurrent silent requests share one bridge call and one identity check',
    () async {
      final auth = service();
      await auth.signIn();
      bridge.calls.clear();
      final requests = http.requests;
      final result = Completer<String?>();
      bridge.silentResult = result.future;
      final tokens = Future.wait([
        for (var index = 0; index < 4; index++) auth.accessToken(),
      ]);
      expect(bridge.calls, [false]);
      expect(http.requests, requests);

      result.complete(bridge.token);
      expect(await tokens, List.filled(4, bridge.token));
      expect(bridge.calls, [false]);
      expect(http.requests, requests + 1);
    },
  );
  test(
    'a cached token is reused until Drive rejects it; 401 clears the cache',
    () async {
      final auth = service();
      await auth.signIn();
      bridge.calls.clear();
      final requests = http.requests;
      expect(await auth.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
      expect(await auth.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
      expect(bridge.calls, [false]);
      expect(http.requests, requests + 1);
      await auth.invalidateAccessToken('PRIVATE-ANDROID-TOKEN-FIXTURE');
      expect(bridge.cleared, 1);
      expect(await auth.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
      expect(bridge.calls, [false, false]);
      // The account was confirmed by the first renewal: no second identity
      // request.
      expect(http.requests, requests + 1);
    },
  );
  test('a token is reused for 45 minutes, not five', () async {
    var now = DateTime.utc(2026, 11, 28, 20);
    final auth = service(now: () => now);
    await auth.signIn();
    bridge.calls.clear();
    await auth.accessToken();
    now = now.add(const Duration(minutes: 40));
    await auth.accessToken();
    expect(bridge.calls, [false]);
    now = now.add(const Duration(minutes: 5));
    await auth.accessToken();
    expect(bridge.calls, [false, false]);
  });
  test(
    'an unanswered silent authorization fails as temporary, then recovers',
    () async {
      final auth = service(
        authorizationTimeout: const Duration(milliseconds: 100),
      );
      await auth.signIn();
      bridge.silentResult = Completer<String?>().future;
      await expectLater(
        auth.accessToken(),
        throwsA(issue(GoogleAccountIssue.network)),
      );
      bridge.silentResult = null;
      expect(await auth.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
    },
  );
  test(
    'silent renewal rejects interactive sign-in and releases restore after an exception',
    () async {
      final auth = service();
      await auth.signIn();
      final result = Completer<String?>();
      bridge.silentResult = result.future;
      final renewal = expectLater(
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
      expect(bridge.calls, [true, false]);

      result.completeError(StateError('fixture'));
      await renewal;
      expect((await restore)?.permissionId, '123456');
      bridge.silentResult = null;
      expect(await auth.accessToken(), 'PRIVATE-ANDROID-TOKEN-FIXTURE');
    },
  );
  test('sign-out waits for a silent renewal', () async {
    final auth = service();
    await auth.signIn();
    final result = Completer<String?>();
    bridge.silentResult = result.future;
    final renewal = auth.accessToken();
    final signOut = auth.signOut();
    await Future<void>.delayed(Duration.zero);
    expect(keys.data, isNotEmpty);
    expect(bridge.cleared, 0);

    result.complete(bridge.token);
    expect(await renewal, bridge.token);
    await signOut;
    expect(auth.account, isNull);
    expect(keys.data, isEmpty);
    expect(bridge.cleared, 1);
  });
}
