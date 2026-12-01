import 'dart:convert';
import 'dart:typed_data';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:dartssh2/dartssh2.dart';

/// One HTTP/1.1 request to the panel and its whole raw response.
typedef PanelExchange = Future<Uint8List> Function(List<int> request);

/// Why the device could not confirm a managed panel, as a code only:
/// `panel_auth_failed` (login refused), `panel_login_limited` (HTTP 429),
/// `panel_unreachable` (no answer, HTTP or API failure) or `panel_not_ready`
/// (Xray not running, or the panel no longer matches the saved access).
final class PanelVerifyFailure implements Exception {
  const PanelVerifyFailure(this.code);
  final String code;
}

/// A panel answer other than 200; only its status is kept.
final class PanelHttpStatus extends FormatException {
  const PanelHttpStatus(this.status) : super('panel_status');
  final int? status;
}

/// Bounded HTTP/1.1 over direct-tcpip, with no listening port on the device.
/// Every channel targets the panel's loopback address inside the existing SSH.
final class SshPanelApi {
  SshPanelApi(
    SSHClient client,
    PanelAccess access,
    CancellationToken cancellation, {
    Future<void> Function(Duration) pause = Future<void>.delayed,
  }) : this.over(
         access,
         cancellation,
         _sshExchange(client, access.port, cancellation),
         pause: pause,
       );

  /// [exchange] carries each request; tests answer it without SSH.
  SshPanelApi.over(
    this.access,
    this.cancellation,
    this._exchange, {
    this.pause = Future<void>.delayed,
  });
  final PanelAccess access;
  final CancellationToken cancellation;
  final PanelExchange _exchange;
  final Future<void> Function(Duration) pause;
  final Map<String, String> _cookies = {};
  String? _csrf;

  /// Xray restarts after a panel change or upgrade: its state is read again
  /// a few times before the panel counts as not ready.
  static const xrayStateAttempts = 6;
  static const xrayStatePause = Duration(seconds: 1);

  static PanelExchange _sshExchange(
    SSHClient client,
    int port,
    CancellationToken cancellation,
  ) => (request) async {
    SSHForwardChannel? opened;
    var accepting = true;
    try {
      final socket = await cancellation.bind(
        client
            .forwardLocal('127.0.0.1', port)
            .then((channel) {
              if (accepting) {
                opened = channel;
              } else {
                channel.destroy();
              }
              return channel;
            })
            .timeout(const Duration(seconds: 30)),
      );
      final received = BytesBuilder(copy: false);
      final future = socket.stream.forEach((chunk) {
        if (received.length + chunk.length > 512 * 1024) {
          throw const FormatException('panel_size');
        }
        received.add(chunk);
      });
      socket.sink.add(request);
      // The channel upload loop drains sink.add itself. Flushing the shared
      // native socket concurrently with SSH packet writes breaks dart:io's sink.
      await cancellation.bind(future.timeout(const Duration(seconds: 30)));
      return received.takeBytes();
    } finally {
      accepting = false;
      opened?.destroy();
    }
  };

  Future<Object?> call(String path, [Map<String, Object?>? data]) async {
    cancellation.check();
    final body = data == null ? <int>[] : utf8.encode(jsonEncode(data));
    final request = StringBuffer()
      ..write(
        '${data == null ? 'GET' : 'POST'} ${access.basePath.endsWith('/') ? access.basePath.substring(0, access.basePath.length - 1) : access.basePath}$path HTTP/1.1\r\n',
      )
      ..write('Host: 127.0.0.1:${access.port}\r\n')
      ..write('Origin: http://127.0.0.1:${access.port}\r\n')
      ..write('Connection: close\r\nAccept: application/json\r\n')
      ..write('Content-Length: ${body.length}\r\n');
    if (data != null) request.write('Content-Type: application/json\r\n');
    if (_csrf != null) request.write('X-CSRF-Token: $_csrf\r\n');
    if (_cookies.isNotEmpty) {
      request.write(
        'Cookie: ${_cookies.entries.map((e) => '${e.key}=${e.value}').join('; ')}\r\n',
      );
    }
    request.write('\r\n');
    final raw = await _exchange([...utf8.encode(request.toString()), ...body]);
    cancellation.check();
    final result = parsePanelHttp(raw);
    for (final cookie in result.cookies) {
      final pair = cookie.split(';').first;
      final index = pair.indexOf('=');
      if (index > 0) {
        _cookies[pair.substring(0, index)] = pair.substring(index + 1);
      }
    }
    final json = jsonDecode(utf8.decode(result.body)) as Map;
    if (json['success'] != true) throw const FormatException('panel_api');
    return json['obj'];
  }

  /// Logs in and checks that the panel still matches [access] with Xray
  /// running. A failure is a [PanelVerifyFailure] code, as the runner's own
  /// login reports it; a cancelled [cancellation] propagates as it is.
  Future<void> verify() async {
    try {
      await _verify();
    } on PanelVerifyFailure {
      rethrow;
    } catch (_) {
      cancellation.check();
      throw const PanelVerifyFailure('panel_unreachable');
    }
  }

  Future<void> _verify() async {
    _csrf = await call('/csrf-token') as String;
    try {
      await call('/login', {
        'username': access.username,
        'password': access.password,
      });
    } on PanelHttpStatus catch (e) {
      if (e.status == 429) {
        throw const PanelVerifyFailure('panel_login_limited');
      }
      if (e.status == 401) throw const PanelVerifyFailure('panel_auth_failed');
      rethrow;
    } on FormatException catch (e) {
      // 3x-ui answers a wrong login with 200 and `success: false`.
      if (e.message == 'panel_api') {
        throw const PanelVerifyFailure('panel_auth_failed');
      }
      rethrow;
    }
    _csrf = await call('/csrf-token') as String;
    final settings = await call('/panel/api/setting/all', {}) as Map;
    final inbounds = await call('/panel/api/inbounds/list');
    if (settings['webListen'] != '127.0.0.1' ||
        settings['webPort'] != access.port ||
        settings['webBasePath'] != access.basePath ||
        settings['subEnable'] != false ||
        inbounds is! List) {
      throw const PanelVerifyFailure('panel_not_ready');
    }
    for (var attempt = 1; ; attempt++) {
      final status = await call('/panel/api/server/status') as Map;
      final xray = status['xray'] as Map?;
      if (status['panelVersion'] != access.panelVersion) {
        throw const PanelVerifyFailure('panel_not_ready');
      }
      if (xray?['state'] == 'running') {
        if (xray?['version'] != access.xrayVersion) {
          throw const PanelVerifyFailure('panel_not_ready');
        }
        return;
      }
      if (attempt >= xrayStateAttempts) {
        throw const PanelVerifyFailure('panel_not_ready');
      }
      await cancellation.bind(pause(xrayStatePause));
    }
  }
}

({Uint8List body, List<String> cookies}) parsePanelHttp(Uint8List raw) {
  final source = latin1.decode(raw);
  final split = source.indexOf('\r\n\r\n');
  if (split < 0 || split > 16384) throw const FormatException('panel_headers');
  final lines = source.substring(0, split).split('\r\n');
  final status = RegExp(
    r'^HTTP/1\.[01] ([0-9]{3})(?: |$)',
  ).firstMatch(lines.first);
  if (status?.group(1) != '200') {
    throw PanelHttpStatus(int.tryParse(status?.group(1) ?? ''));
  }
  final headers = <String, List<String>>{};
  for (final line in lines.skip(1)) {
    final index = line.indexOf(':');
    if (index <= 0) throw const FormatException('panel_header');
    headers
        .putIfAbsent(line.substring(0, index).toLowerCase(), () => [])
        .add(line.substring(index + 1).trim());
  }
  final transfer = headers['transfer-encoding'];
  final lengths = headers['content-length'];
  var body = Uint8List.sublistView(raw, split + 4);
  if (transfer != null) {
    if (transfer.length != 1 ||
        transfer.single.toLowerCase() != 'chunked' ||
        lengths != null) {
      throw const FormatException('panel_encoding');
    }
    final output = BytesBuilder(copy: false);
    var offset = 0;
    final chunks = latin1.decode(body);
    while (true) {
      final end = chunks.indexOf('\r\n', offset);
      if (end < 0) throw const FormatException('panel_chunk');
      final size = int.tryParse(
        chunks.substring(offset, end).split(';').first,
        radix: 16,
      );
      if (size == null || size < 0) throw const FormatException('panel_chunk');
      offset = end + 2;
      if (size == 0) {
        if (chunks.substring(offset) != '\r\n') {
          throw const FormatException('panel_chunk_end');
        }
        break;
      }
      if (offset + size + 2 > body.length ||
          chunks.substring(offset + size, offset + size + 2) != '\r\n') {
        throw const FormatException('panel_chunk');
      }
      output.add(Uint8List.sublistView(body, offset, offset + size));
      offset += size + 2;
    }
    body = output.takeBytes();
  } else if (lengths != null &&
      (lengths.length != 1 || int.tryParse(lengths.single) != body.length)) {
    throw const FormatException('panel_length');
  }
  return (body: body, cookies: headers['set-cookie'] ?? []);
}
