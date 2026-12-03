import 'dart:async';

import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:flutter/widgets.dart';

import 'app_update_settings_store.dart';

/// The one view model of the app update for the settings card and the home
/// banner: preferences, the skipped version and the coordinator's state.
class AppUpdateController extends ChangeNotifier {
  AppUpdateController({
    this.coordinator,
    this.settings,
    this.backgroundChecks = true,
    this.openUrl,
    this.interval = const Duration(hours: 6),
  });

  /// Null when this platform or build cannot update itself.
  final AppUpdateCoordinator? coordinator;
  final AppUpdateSettingsStore? settings;

  /// Automatic checks at start and periodically; off in widget tests.
  final bool backgroundChecks;
  final Future<void> Function(Uri uri)? openUrl;
  final Duration interval;

  bool automatic = true, suggestions = true, storageFailed = false;
  String? skippedVersion;
  DateTime? checkedAt;
  StreamSubscription<AppUpdateState>? _subscription;
  Timer? _timer;
  bool _disposed = false;

  AppUpdateState get state =>
      coordinator?.state ?? const AppUpdateUnavailable();
  InstalledApp? get installed => coordinator?.installed;
  bool get busy => coordinator?.busy ?? false;

  /// The offered update behind the current state, if any.
  UpdateOffered? get offer => switch (state) {
    AppUpdateAvailable(:final offer) ||
    AppUpdateDownloading(:final offer) ||
    AppUpdateVerifying(:final offer) ||
    AppUpdateReadyToInstall(:final offer) ||
    AppUpdateInstalling(:final offer) => offer,
    AppUpdateFailed(:final offer) => offer,
    _ => null,
  };

  /// The home screen notice: suggestions on, something to act on, and not
  /// a version the person chose to skip (a started download still shows).
  bool get showOnHome {
    final current = offer;
    if (!suggestions || current == null) return false;
    return state is! AppUpdateAvailable ||
        current.payload.version != skippedVersion;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    _subscription = coordinator?.states.listen((state) {
      if (state is AppUpdateUpToDate || state is AppUpdateAvailable) {
        checkedAt = DateTime.now();
      }
      _notify();
    });
    final preferences =
        await settings?.readPreferences() ??
        const (
          automatic: true,
          suggestions: true,
          skippedVersion: null,
          storageFailed: false,
        );
    automatic = preferences.automatic ?? automatic;
    suggestions = preferences.suggestions ?? suggestions;
    if (preferences.storageFailed) {
      storageFailed = true;
    } else {
      skippedVersion = preferences.skippedVersion;
    }
    await coordinator?.confirmStartup();
    if (_disposed) return;
    _notify();
    if (backgroundChecks) {
      _timer = Timer.periodic(const Duration(minutes: 30), (_) => maybeCheck());
      maybeCheck();
    }
  }

  /// A cheap manifest check at most every [interval] while automatic.
  void maybeCheck() {
    if (!automatic || !backgroundChecks || _disposed || busy) return;
    final current = state;
    if (current is! AppUpdateIdle &&
        current is! AppUpdateUpToDate &&
        current is! AppUpdateFailed) {
      return;
    }
    final at = checkedAt;
    if (at == null || DateTime.now().difference(at) >= interval) {
      unawaited(check());
    }
  }

  Future<void> setPreference({bool? automatic, bool? suggestions}) async {
    try {
      await settings?.writePreferences(
        automatic: automatic,
        suggestions: suggestions,
      );
      this.automatic = automatic ?? this.automatic;
      this.suggestions = suggestions ?? this.suggestions;
      storageFailed = false;
    } catch (_) {
      storageFailed = true;
    }
    _notify();
    maybeCheck();
  }

  Future<void> check() async => coordinator?.check();
  Future<void> download() async => coordinator?.download();
  Future<void> install() async => coordinator?.install();
  void cancel() => coordinator?.cancel();

  /// Hides the offered version until a newer one is released.
  Future<void> skip() async {
    final version = offer?.payload.version;
    if (version == null) return;
    try {
      await settings?.writeSkippedVersion(version);
      skippedVersion = version;
      storageFailed = false;
    } catch (_) {
      storageFailed = true;
    }
    _notify();
  }

  Future<void> openReleasePage() async {
    final url = offer?.payload.notesUrl;
    if (url != null) await openUrl?.call(Uri.parse(url));
  }

  /// What is new since the installed version, in [languageCode].
  List<AppUpdateChangelogEntry> changes(String languageCode) {
    final current = offer;
    final app = installed;
    if (current == null || app == null) return const [];
    return appUpdateChangesSince(
      current.payload.changelog,
      installedVersion: app.version,
      languageCode: languageCode,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    unawaited(_subscription?.cancel());
    // A reopened workspace makes a new controller: the old coordinator's
    // check or download must not run on beside it, and its state stream is
    // closed.
    coordinator?.cancel();
    unawaited(coordinator?.dispose());
    super.dispose();
  }
}

class AppUpdateScope extends InheritedNotifier<AppUpdateController> {
  /// [controller] is null until it is created; the scope stays in the tree
  /// either way, so its subtree keeps its state when the controller arrives.
  const AppUpdateScope({
    required AppUpdateController? controller,
    required super.child,
    super.key,
  }) : super(notifier: controller);
  static AppUpdateController? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppUpdateScope>()?.notifier;
}
