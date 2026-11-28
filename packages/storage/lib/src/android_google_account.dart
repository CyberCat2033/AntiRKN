import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_integrations/antirkn_integrations.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'secret_vault.dart';
import 'shared_access_token.dart';

abstract interface class GoogleAuthorizationBridge {
  Future<String?> authorize({required bool interactive, String? email});
  Future<void> clearToken();
}

abstract interface class PublicationGoogleAuthorizationBridge {
  Future<String?> authorizePublications({
    required bool interactive,
    String? email,
  });
}

final class MethodChannelGoogleAuthorization
    implements GoogleAuthorizationBridge, PublicationGoogleAuthorizationBridge {
  const MethodChannelGoogleAuthorization();
  static const _channel = MethodChannel('org.antirkn/google_authorization');
  @override
  Future<String?> authorize({required bool interactive, String? email}) =>
      _authorize(interactive: interactive, email: email);
  @override
  Future<String?> authorizePublications({
    required bool interactive,
    String? email,
  }) => _authorize(interactive: interactive, email: email, publications: true);
  Future<String?> _authorize({
    required bool interactive,
    String? email,
    bool publications = false,
  }) async {
    try {
      return await _channel.invokeMethod<String>('authorize', {
        'interactive': interactive,
        'email': email,
        if (publications) 'publications': true,
      });
    } on PlatformException catch (error) {
      throw GoogleAccountFailure(switch (error.code) {
        'google_configuration' => GoogleAccountIssue.configuration,
        'google_denied' => GoogleAccountIssue.denied,
        'google_network' => GoogleAccountIssue.network,
        'google_reauthorize' => GoogleAccountIssue.reauthorize,
        'google_busy' => GoogleAccountIssue.busy,
        _ => GoogleAccountIssue.unavailable,
      });
    } catch (_) {
      throw const GoogleAccountFailure(GoogleAccountIssue.unavailable);
    }
  }

  @override
  Future<void> clearToken() => _channel.invokeMethod<void>('clearToken');
}

final class _Token implements SyncAccessTokenProvider {
  const _Token(this.value);
  final String value;
  @override
  String get accountKey => 'authorization-identity-check';
  @override
  Future<String> accessToken() async => value;
}

/// Only account metadata is persisted in the platform's encrypted SecretStore.
/// Google Play services obtains/renews access tokens; our tokens stay in memory.
final class AndroidGoogleAccountService
    implements
        GoogleSyncAccountService,
        GooglePublicationAuthorization,
        GoogleAccountProfileSource,
        RefreshableSyncAccessTokenProvider {
  AndroidGoogleAccountService({
    this.projectId = const String.fromEnvironment('ANTIRKN_GOOGLE_PROJECT_ID'),
    VaultKeyStore keys = const PlatformVaultKeyStore(),
    GoogleAuthorizationBridge bridge = const MethodChannelGoogleAuthorization(),
    DriveHttp? http,
    bool? supported,
    this.authorizationTimeout = const Duration(seconds: 25),
    this.tokenLifetime = const Duration(minutes: 45),
    DateTime Function()? now,
  }) : _keys = keys,
       _bridge = bridge,
       _http = http,
       _now = now ?? DateTime.now,
       supported = supported ?? Platform.isAndroid;
  final String projectId;
  final VaultKeyStore _keys;
  final GoogleAuthorizationBridge _bridge;
  final DriveHttp? _http;
  final DateTime Function() _now;

  /// A silent renewal that Play services never answers fails as a temporary
  /// network issue instead of stalling startup or sync.
  final Duration authorizationTimeout;

  /// Play services renews tokens but does not report their expiry. A token
  /// is reused this long (minus the cache margin), below Google's hour. A
  /// token Drive rejects earlier (401) is invalidated and renewed by the
  /// caller. With 5 min nearly every return to the app began with a silent
  /// authorization (up to 25 s) and an identity request (2026-11-28: sync
  /// exchanges of 40-85 s).
  final Duration tokenLifetime;

  /// The stored account was confirmed by its Drive identity in this process:
  /// later silent renewals are bound to its e-mail and skip the extra
  /// request. Cleared with the account.
  bool _identityConfirmed = false;
  late final _token = SharedAccessToken(now: _now);
  @override
  final bool supported;
  static const _storageId = 'google-drive-account-v1';
  GoogleDriveAccount? _account;
  String? _accountKey;
  @override
  GoogleDriveAccount? get account => _account;

  /// The running operation. Background ones (restore, silent renewal,
  /// sign-out) queue behind it; only an interactive sign-in is refused as
  /// busy, so a slow renewal never makes a stored account look signed out.
  Future<void>? _pending;
  @override
  bool publicationAuthorized = false;

  @override
  String get accountKey =>
      _accountKey ??
      (throw const SyncTransportFailure(SyncTransportIssue.unauthorized));

  Future<T> _operation<T>(
    Future<T> Function() action, {
    bool interactive = false,
  }) async {
    if (interactive && _pending != null) {
      throw const GoogleAccountFailure(GoogleAccountIssue.busy);
    }
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    try {
      return await action();
    } on GoogleAccountFailure {
      rethrow;
    } on SyncTransportFailure catch (error) {
      throw GoogleAccountFailure(switch (error.issue) {
        SyncTransportIssue.unauthorized => GoogleAccountIssue.reauthorize,
        SyncTransportIssue.forbidden => GoogleAccountIssue.denied,
        _ => GoogleAccountIssue.network,
      });
    } catch (_) {
      throw const GoogleAccountFailure(GoogleAccountIssue.storage);
    } finally {
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }

  void _checkConfiguration() {
    if (!supported) {
      throw const GoogleAccountFailure(GoogleAccountIssue.unavailable);
    }
    if (!RegExp(r'^[a-z][a-z0-9-]{4,61}[a-z0-9]$').hasMatch(projectId)) {
      throw const GoogleAccountFailure(GoogleAccountIssue.configuration);
    }
  }

  Future<void> _remember(GoogleDriveAccount? account) async {
    _token.clear();
    _identityConfirmed = false;
    _account = account;
    _accountKey = account == null
        ? null
        : (await Sha256().hash(
            utf8.encode(
              jsonEncode([
                'drive-appdata-account-v1',
                projectId,
                account.permissionId,
              ]),
            ),
          )).bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  }

  @override
  Future<GoogleDriveAccount?> restore() => _operation(() async {
    if (!supported) return null;
    final text = await _keys.read(_storageId);
    if (text == null) {
      publicationAuthorized = false;
      await _remember(null);
      return null;
    }
    final value = jsonDecode(text) as Map<String, dynamic>;
    if (value['project'] != projectId) {
      publicationAuthorized = false;
      await _remember(null);
      return null;
    }
    publicationAuthorized = value['publications'] == true;
    final account = GoogleDriveAccount.fromJson(
      value['account'] as Map<String, dynamic>,
    );
    await _remember(account);
    return account;
  });

  Future<void> _write(
    GoogleDriveAccount account, {
    required bool publications,
  }) => _keys.write(
    _storageId,
    jsonEncode({
      'project': projectId,
      'account': account.toJson(),
      'publications': publications,
    }),
  );

  Future<GoogleDriveAccount> _identity(String token) =>
      GoogleDriveSyncStore(tokens: _Token(token), http: _http).readAccount();

  @override
  Future<GoogleDriveAccount?> signIn() => _signIn(true);
  @override
  Future<GoogleDriveAccount?> authorizePublications() => _signIn(true);
  Future<GoogleDriveAccount?> _signIn(bool publications) =>
      _operation(() async {
        _checkConfiguration();
        final token = publications
            ? await (_bridge as PublicationGoogleAuthorizationBridge)
                  .authorizePublications(interactive: true)
            : await _bridge.authorize(interactive: true);
        if (token == null) return null;
        final account = await _identity(token);
        await _write(account, publications: publications);
        await _remember(account);
        publicationAuthorized = publications;
        return account;
      }, interactive: true);

  /// Concurrent callers share one silent renewal and one identity check.
  @override
  Future<String> accessToken() => _token.get(
    () => _operation(() async {
      _checkConfiguration();
      final account = _account;
      if (account == null) {
        throw const GoogleAccountFailure(GoogleAccountIssue.reauthorize);
      }
      final started = _now();
      final token =
          await (publicationAuthorized
                  ? (_bridge as PublicationGoogleAuthorizationBridge)
                        .authorizePublications(
                          interactive: false,
                          email: account.email,
                        )
                  : _bridge.authorize(interactive: false, email: account.email))
              .timeout(
                authorizationTimeout,
                onTimeout: () => throw const GoogleAccountFailure(
                  GoogleAccountIssue.network,
                ),
              );
      if (token == null) {
        throw const GoogleAccountFailure(GoogleAccountIssue.reauthorize);
      }
      if (_identityConfirmed) return (token, started.add(tokenLifetime));
      final identity = await _identity(token);
      if (identity.permissionId != account.permissionId) {
        throw const GoogleAccountFailure(GoogleAccountIssue.reauthorize);
      }
      if (identity != account) {
        // The same account, a newer profile (an account stored before the
        // picture was kept has none). The key is unchanged; a failed write
        // only leaves the old profile for the next renewal.
        _account = identity;
        try {
          await _write(identity, publications: publicationAuthorized);
        } catch (_) {}
      }
      _identityConfirmed = true;
      return (token, started.add(tokenLifetime));
    }),
  );

  @override
  Future<void> invalidateAccessToken(String rejected) {
    _token.invalidate(rejected);
    return _bridge.clearToken();
  }

  @override
  Future<void> signOut() => _operation(() async {
    await _keys.delete(_storageId);
    await _remember(null);
    publicationAuthorized = false;
    // Cache cleanup may fail offline. Local sign-out still disables all access.
    try {
      await _bridge.clearToken();
    } catch (_) {}
  });
}
