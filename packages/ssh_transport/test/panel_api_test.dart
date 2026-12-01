import 'dart:convert';
import 'dart:typed_data';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_ssh_transport/src/panel_api.dart';
import 'package:test/test.dart';

void main() {
  Uint8List bytes(String value) => Uint8List.fromList(latin1.encode(value));
  test('HTTP length and session cookies are preserved', () {
    final response = parsePanelHttp(
      bytes(
        'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nSet-Cookie: session=fixture; HttpOnly\r\n\r\n{}',
      ),
    );
    expect(utf8.decode(response.body), '{}');
    expect(response.cookies, ['session=fixture; HttpOnly']);
  });
  test('chunked JSON is assembled', () {
    final response = parsePanelHttp(
      bytes(
        'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\n1\r\n}\r\n0\r\n\r\n',
      ),
    );
    expect(utf8.decode(response.body), '{}');
  });
  test('redirect, truncation and ambiguous framing are rejected', () {
    for (final value in [
      'HTTP/1.1 302 Found\r\nLocation: https://example.invalid\r\n\r\n',
      'HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n{}',
      'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 2\r\n\r\n{}',
      'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n8\r\n{}',
    ]) {
      expect(() => parsePanelHttp(bytes(value)), throwsFormatException);
    }
  });

  test('a non-200 status is kept for the caller', () {
    expect(
      () => parsePanelHttp(bytes('HTTP/1.1 429 Too Many Requests\r\n\r\n')),
      throwsA(isA<PanelHttpStatus>().having((e) => e.status, 'status', 429)),
    );
  });

  group('verify reports why the panel is not confirmed', () {
    final access = PanelAccess.fromJson({
      'id': 'e' * 32,
      'port': 2053,
      'username': 'antirkn',
      'password': 'A' * 43,
      'panelVersion': '3.7.0',
      'xrayVersion': '26.7.28',
    });
    String ok(Object? obj) {
      final body = jsonEncode({'success': true, 'obj': obj});
      return 'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n\r\n$body';
    }

    late Map<String, String Function()> answers;
    late List<String> paths;
    late List<Duration> pauses;
    late CancellationToken token;
    var states = <String>[];

    setUp(() {
      paths = [];
      pauses = [];
      token = CancellationToken();
      states = ['running'];
      answers = {
        '/csrf-token': () => ok('csrf'),
        '/login': () => ok(null),
        '/panel/api/setting/all': () => ok({
          'webListen': '127.0.0.1',
          'webPort': 2053,
          'webBasePath': '/',
          'subEnable': false,
        }),
        '/panel/api/inbounds/list': () => ok(<Object?>[]),
        '/panel/api/server/status': () => ok({
          'panelVersion': '3.7.0',
          'xray': {
            'state': states.length > 1 ? states.removeAt(0) : states.single,
            'version': '26.7.28',
          },
        }),
      };
    });

    SshPanelApi api() => SshPanelApi.over(access, token, (request) async {
      final path = latin1.decode(request).split(' ')[1];
      paths.add(path);
      final answer = answers[path];
      if (answer == null) throw StateError('unexpected');
      return bytes(answer());
    }, pause: (duration) async => pauses.add(duration));

    Future<String?> failure() async {
      try {
        await api().verify();
        return null;
      } on PanelVerifyFailure catch (e) {
        return e.code;
      }
    }

    test('a matching panel with Xray running is verified', () async {
      expect(await failure(), isNull);
      expect(paths.last, '/panel/api/server/status');
      expect(pauses, isEmpty);
    });

    test('login refusals keep their own codes', () async {
      answers['/login'] = () => 'HTTP/1.1 429 Too Many Requests\r\n\r\n';
      expect(await failure(), 'panel_login_limited');
      answers['/login'] = () => 'HTTP/1.1 401 Unauthorized\r\n\r\n';
      expect(await failure(), 'panel_auth_failed');
      // 3x-ui answers a wrong password with 200 and success: false.
      answers['/login'] = () {
        const body = '{"success":false,"msg":"wrong"}';
        return 'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n\r\n$body';
      };
      expect(await failure(), 'panel_auth_failed');
    });

    test('no answer or a failing API is an unreachable panel', () async {
      answers['/csrf-token'] = () => 'HTTP/1.1 502 Bad Gateway\r\n\r\n';
      expect(await failure(), 'panel_unreachable');
      answers['/csrf-token'] = () => throw StateError('channel');
      expect(await failure(), 'panel_unreachable');
      answers['/csrf-token'] = () => ok('csrf');
      answers['/login'] = () => 'HTTP/1.1 500 Internal Server Error\r\n\r\n';
      expect(await failure(), 'panel_unreachable');
    });

    test('a restarting Xray is read again before it counts', () async {
      states = ['stop', 'stop', 'running'];
      expect(await failure(), isNull);
      expect(pauses, [SshPanelApi.xrayStatePause, SshPanelApi.xrayStatePause]);
    });

    test('Xray that never runs or a changed panel is not ready', () async {
      states = ['stop'];
      expect(await failure(), 'panel_not_ready');
      expect(
        paths.where((p) => p == '/panel/api/server/status'),
        hasLength(SshPanelApi.xrayStateAttempts),
      );
      states = ['running'];
      answers['/panel/api/setting/all'] = () => ok({
        'webListen': '0.0.0.0',
        'webPort': 2053,
        'webBasePath': '/',
        'subEnable': false,
      });
      expect(await failure(), 'panel_not_ready');
    });

    test('a cancelled check stays cancelled', () async {
      answers['/login'] = () {
        token.cancel();
        return ok(null);
      };
      await expectLater(
        api().verify(),
        throwsA(
          isA<SshFailure>().having((e) => e.issue, 'issue', SshIssue.cancelled),
        ),
      );
    });
  });
}
