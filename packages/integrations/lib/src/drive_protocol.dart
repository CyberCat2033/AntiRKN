import 'dart:convert';

import 'drive_http.dart';

abstract final class DriveProtocol {
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,256}$');

  static bool isValidId(String id) => _idPattern.hasMatch(id);

  static bool isRateLimited(DriveHttpResponse response) {
    if (response.status == 429) return true;
    if (response.status != 403) return false;
    try {
      final body = jsonDecode(utf8.decode(response.bytes)) as Map;
      final errors = body['error']['errors'] as List;
      return errors.any(
        (e) => const {
          'rateLimitExceeded',
          'userRateLimitExceeded',
        }.contains(e['reason']),
      );
    } catch (_) {
      return false;
    }
  }

  static Duration? retryAfter(DriveHttpResponse response) {
    final value = response.headers['retry-after'];
    if (value == null) return null;
    final seconds = int.tryParse(value);
    return seconds == null || seconds < 0
        ? null
        : Duration(seconds: seconds.clamp(0, 86400));
  }
}
