import 'dart:convert';
import 'dart:typed_data';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub_integrations/tunhub_integrations.dart';
import 'package:test/test.dart';

class Tokens
    implements SyncAccessTokenProvider, RefreshableSyncAccessTokenProvider {
  @override
  String accountKey = 'fixture-account';
  int rejected = 0;
  @override
  Future<String> accessToken() async => 'private-fixture-token';
  @override
  Future<void> invalidateAccessToken(String value) async {
    rejected++;
  }
}

class Http implements DriveHttp {
  final requests =
      <({String method, Uri uri, Map<String, String> headers, String? body})>[];
  late Future<DriveHttpResponse> Function(Uri) reply;
  @override
  Future<DriveHttpResponse> send(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    Uint8List? body,
    required int responseLimit,
  }) async {
    requests.add((
      method: method,
      uri: uri,
      headers: headers,
      body: body == null ? null : utf8.decode(body),
    ));
    return reply(uri);
  }
}

DriveHttpResponse response(
  int status,
  Object body, [
  Map<String, String> headers = const {},
]) => DriveHttpResponse(
  status,
  headers,
  Uint8List.fromList(utf8.encode(body is String ? body : jsonEncode(body))),
);
Matcher issue(PublicationIssue value) =>
    isA<PublicationFailure>().having((e) => e.issue, 'issue', value);
void main() {
  late Tokens tokens;
  late Http http;
  late GoogleDrivePublisher drive;
  const file = PublicationFile(
    id: 'fixture',
    name: 'a.yml',
    mimeType: 'application/yaml',
    version: '7',
    etag: '"actual-etag"',
    editable: true,
    properties: {'retained': 'value'},
  );
  setUp(() {
    tokens = Tokens();
    http = Http()..reply = (_) async => response(200, {});
    drive = GoogleDrivePublisher(tokens: tokens, http: http);
  });
  test(
    'metadata and bytes use v2 real ETag; stale write never falls back',
    () async {
      http.reply = (_) async => response(200, {
        'id': 'fixture',
        'title': 'a.yml',
        'mimeType': 'application/yaml',
        'etag': '"next-etag"',
      });
      await drive.updateFile(
        file,
        Uint8List.fromList(utf8.encode('mode: rule\n')),
        properties: {'tunhubHead': 'new-head'},
      );
      final request = http.requests.single;
      expect(request.method, 'PUT');
      expect(request.uri.path, '/upload/drive/v2/files/fixture');
      expect(request.uri.queryParameters['uploadType'], 'multipart');
      expect(request.headers['If-Match'], '"actual-etag"');
      expect(request.body, contains('new-head'));
      expect(request.body, contains('retained'));
      expect(request.body, contains('tunhubHash'));
      http.reply = (_) async =>
          response(412, {'error': 'private-provider-text'});
      await expectLater(
        drive.updateProperties(file, {'x': 'y'}),
        throwsA(issue(PublicationIssue.conflict)),
      );
      expect(http.requests, hasLength(2));
      expect(http.requests.last.uri.path, '/drive/v2/files/fixture');
    },
  );
  test(
    'created YAML is read back through v2 instead of trusting the v3 reply',
    () async {
      http.reply = (uri) async => uri.path == '/upload/drive/v3/files'
          // The real v3 create reply: no ETag, properties or capabilities.
          ? response(200, {
              'kind': 'drive#file',
              'id': 'fixture',
              'name': 'alice.yml',
              'mimeType': 'application/yaml',
            })
          : response(200, {
              'id': 'fixture',
              'title': 'alice.yml',
              'mimeType': 'application/yaml',
              'version': '2',
              'etag': '"created-etag"',
              'labels': {'trashed': false},
              'webContentLink': 'https://drive.google.com/uc?id=fixture',
              'capabilities': {'canEdit': true},
              'properties': [
                for (final p in {
                  'tunhubWorkspace': 'w',
                  'tunhubUser': 'u',
                  'tunhubHead': 'h',
                  'tunhubExecutor': 'e',
                  'tunhubHash': 'x',
                }.entries)
                  {'key': p.key, 'value': p.value, 'visibility': 'PRIVATE'},
                {'key': 'foreign', 'value': 'v', 'visibility': 'PUBLIC'},
              ],
            });
      final created = await drive.createYaml(
        fileId: 'fixture',
        folderId: 'folder',
        name: 'alice.yml',
        workspaceId: 'w',
        userId: 'u',
        headId: 'h',
        executorId: 'e',
        bytes: Uint8List.fromList(utf8.encode('mode: rule\n')),
      );
      expect(http.requests.map((r) => '${r.method} ${r.uri.path}'), [
        'POST /upload/drive/v3/files',
        'GET /drive/v2/files/fixture',
      ]);
      expect(
        http.requests.last.uri.queryParameters['fields'],
        contains('etag'),
      );
      expect(created.editable, isTrue);
      expect(created.etag, '"created-etag"');
      expect(created.properties['tunhubUser'], 'u');
      expect(created.properties['tunhubHash'], 'x');
      expect(created.properties.containsKey('foreign'), isFalse);

      http.requests.clear();
      await drive.createRegistry(
        'fixture',
        'folder',
        'w',
        Uint8List.fromList(utf8.encode('{}')),
      );
      expect(http.requests.single.method, 'POST');

      http.reply = (_) async => response(200, {'kind': 'drive#file'});
      await expectLater(
        drive.createYaml(
          fileId: 'fixture',
          folderId: 'folder',
          name: 'alice.yml',
          workspaceId: 'w',
          userId: 'u',
          headId: 'h',
          executorId: 'e',
          bytes: Uint8List(1),
        ),
        throwsA(issue(PublicationIssue.invalid)),
      );
    },
  );
  test('update returns the stored file and never a guessed one', () async {
    http.reply = (_) async => response(200, {
      'id': 'fixture',
      'title': 'a.yml',
      'mimeType': 'application/yaml',
      'etag': '"next-etag"',
      'capabilities': {'canEdit': true},
      'properties': [
        {'key': 'tunhubHash', 'value': 'stored', 'visibility': 'PRIVATE'},
      ],
    });
    final written = await drive.updateFile(
      file,
      Uint8List.fromList(utf8.encode('mode: rule\n')),
      properties: const {},
    );
    expect(written.etag, '"next-etag"');
    expect(written.properties['tunhubHash'], 'stored');
    expect(written.checksum, isNull);
    expect(
      http.requests.single.uri.queryParameters['fields'],
      contains('sha256Checksum'),
    );
    expect(
      http.requests.single.uri.queryParameters['fields'],
      contains('properties'),
    );
    http.reply = (_) async => response(200, {
      'id': 'fixture',
      'title': 'a.yml',
      'mimeType': 'application/yaml',
      'etag': '"next-etag"',
      'sha256Checksum': 'AB' * 32,
    });
    expect(
      (await drive.updateFile(
        file,
        Uint8List(1),
        properties: const {},
      )).checksum,
      'ab' * 32,
    );
    http.reply = (_) async => response(200, {
      'id': 'fixture',
      'title': 'a.yml',
      'mimeType': 'application/yaml',
      'sha256Checksum': 'not-a-hash',
    });
    expect(
      (await drive.updateFile(
        file,
        Uint8List(1),
        properties: const {},
      )).checksum,
      isNull,
    );
    http.reply = (_) async => response(200, {});
    await expectLater(
      drive.updateFile(file, Uint8List(1), properties: const {}),
      throwsA(issue(PublicationIssue.invalid)),
    );
  });
  test('missing validators and oversized bytes fail before network', () async {
    const missing = PublicationFile(
      id: 'fixture',
      name: '',
      mimeType: '',
      version: '',
      etag: '',
      editable: true,
      properties: {},
    );
    await expectLater(
      drive.updateProperties(missing, {}),
      throwsA(issue(PublicationIssue.invalid)),
    );
    await expectLater(
      drive.updateFile(
        file,
        Uint8List(publicationProfileLimit + 1),
        properties: {},
      ),
      throwsA(issue(PublicationIssue.size)),
    );
    expect(http.requests, isEmpty);
  });
  test(
    'trash marks exactly the bound file using its ETag; stale delete has no fallback',
    () async {
      await drive.trashFile(file, 'd' * 32);
      final request = http.requests.single;
      expect(request.method, 'PATCH');
      expect(request.uri.path, '/drive/v2/files/fixture');
      expect(request.headers['If-Match'], file.etag);
      final body = jsonDecode(request.body!) as Map;
      expect(body['labels'], {'trashed': true});
      expect(
        body['properties'],
        contains(
          equals({
            'key': 'tunhubDeleted',
            'value': 'd' * 32,
            'visibility': 'PRIVATE',
          }),
        ),
      );
      expect(
        body['properties'],
        contains(
          equals({
            'key': 'retained',
            'value': 'value',
            'visibility': 'PRIVATE',
          }),
        ),
      );
      http.reply = (_) async => response(412, {});
      await expectLater(
        drive.trashFile(file, 'd' * 32),
        throwsA(issue(PublicationIssue.conflict)),
      );
      expect(http.requests, hasLength(2));
      expect(
        http.requests.every(
          (r) => r.method == 'PATCH' && r.uri.path.endsWith('/fixture'),
        ),
        isTrue,
      );
    },
  );
  test(
    'public redirects carry no credentials; foreign hosts and login HTML rejected',
    () async {
      final yaml = Uint8List.fromList(utf8.encode('mode: rule\n'));
      http.reply = (uri) async => uri.host == 'drive.google.com'
          ? response(302, '', {
              'location':
                  'https://drive.usercontent.google.com/download?id=fixture',
            })
          : response(200, 'mode: rule\n');
      await drive.verifyPublicLink(
        'https://drive.google.com/uc?id=fixture',
        yaml,
      );
      expect(http.requests.every((r) => r.headers.isEmpty), isTrue);
      http.reply = (_) async =>
          response(302, '', {'location': 'https://attacker.invalid/steal'});
      await expectLater(
        drive.verifyPublicLink('https://drive.google.com/uc?id=fixture', yaml),
        throwsA(issue(PublicationIssue.linkUnavailable)),
      );
      expect(http.requests.last.uri.host, 'drive.google.com');
      http.reply = (_) async => response(200, '<html>Sign in</html>');
      await expectLater(
        drive.verifyPublicLink('https://drive.google.com/uc?id=fixture', yaml),
        throwsA(issue(PublicationIssue.linkUnavailable)),
      );
    },
  );
  test(
    'permission recovery reuses link; private policy refuses anonymous file',
    () async {
      http.reply = (_) async => response(200, {
        'permissions': [
          {
            'id': 'anyoneWithLink',
            'type': 'anyone',
            'role': 'reader',
            'allowFileDiscovery': false,
          },
        ],
      });
      expect(await drive.enableLink('fixture'), (
        id: 'anyoneWithLink',
        created: false,
      ));
      expect(http.requests.every((r) => r.method == 'GET'), isTrue);
      await expectLater(
        drive.checkPrivate('fixture'),
        throwsA(issue(PublicationIssue.conflict)),
      );
      http.reply = (_) async => response(200, {
        'permissions': [
          {'id': 'owner', 'type': 'user', 'role': 'owner'},
        ],
      });
      await drive.checkPrivate('fixture');
      await expectLater(
        drive.removeLink('fixture', 'owner'),
        throwsA(issue(PublicationIssue.conflict)),
      );
      http.reply = (_) async => http.requests.last.method == 'GET'
          ? response(200, {
              'permissions': [
                {'id': 'owner', 'type': 'user', 'role': 'owner'},
              ],
            })
          : response(200, {'id': 'anyoneWithLink'});
      expect(await drive.enableLink('fixture'), (
        id: 'anyoneWithLink',
        created: true,
      ));
      expect(http.requests.last.method, 'POST');
    },
  );
  test('401 invalidates token and changed account remains typed', () async {
    http.reply = (_) async => response(401, 'private-server-text');
    await expectLater(
      drive.getFile('fixture'),
      throwsA(issue(PublicationIssue.unauthorized)),
    );
    expect(tokens.rejected, 1);

    tokens.accountKey = 'other';
    await expectLater(
      drive.getFile('fixture'),
      throwsA(issue(PublicationIssue.accountChanged)),
    );
    expect(http.requests, hasLength(1));
  });

  test('HTTP 429 carries only a valid Retry-After delay', () async {
    for (final entry in const <String?, Duration?>{
      null: null,
      '': null,
      'invalid': null,
      '-1': null,
      '0': Duration.zero,
      '120': Duration(seconds: 120),
      '86401': Duration(days: 1),
    }.entries) {
      final header = entry.key;
      http.reply = (_) async => response(429, {}, {'retry-after': ?header});
      await expectLater(
        drive.getFile('fixture'),
        throwsA(
          isA<PublicationFailure>()
              .having((e) => e.issue, 'issue', PublicationIssue.rateLimited)
              .having((e) => e.retryAfter, 'retryAfter', entry.value),
        ),
        reason: 'Retry-After: $header',
      );
    }
  });

  test('HTTP 403 distinguishes rate limits from forbidden', () async {
    for (final entry in const {
      'rateLimitExceeded': PublicationIssue.rateLimited,
      'userRateLimitExceeded': PublicationIssue.rateLimited,
      'insufficientFilePermissions': PublicationIssue.forbidden,
    }.entries) {
      http.reply = (_) async => response(403, {
        'error': {
          'errors': [
            {'reason': entry.key},
          ],
        },
      });
      await expectLater(
        drive.getFile('fixture'),
        throwsA(issue(entry.value)),
        reason: entry.key,
      );
    }
  });

  test('invalid file IDs are rejected before sending a request', () async {
    for (final id in ['', '../x', 'x' * 257]) {
      await expectLater(
        drive.getFile(id),
        throwsA(issue(PublicationIssue.invalid)),
      );
    }
    expect(http.requests, isEmpty);
  });
}
