import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

enum OnboardingPhase {
  hidden,

  /// The first-launch offer: show the guide, skip it or restore a backup.
  invite,

  /// Steps over the real interface.
  tour,

  /// Interrupted with Back or Escape: a small note offers to continue.
  paused,
}

/// How the guide was left. Kept on this device only: the `settings` table
/// never enters a backup or the synchronized snapshot.
enum OnboardingOutcome {
  /// Skipped or closed.
  skipped,

  /// Finished at the first client's QR code.
  done,

  /// The user chose to restore a backup from the offer.
  restore,

  /// The workspace already had data when this version first opened it.
  existing,
}

/// The guide's state that outlives one shell: signing in can bring a cloud
/// copy, which reopens the workspace, and the guide continues there.
class GuideProgress {
  OnboardingPhase phase = OnboardingPhase.hidden;

  /// The user went on without a Google account.
  bool accountSkipped = false;

  /// The form field the guide points at; focus moves it as well.
  String? field;
}

/// The visual guide. Which step shows is derived from the app's state (see
/// `resolveGuideStep`); this keeps only what the state cannot say: whether
/// the guide runs, whether the account step was skipped and the field in a
/// form. It never creates, enters or confirms anything itself.
///
/// On a clean first launch it offers itself once. A workspace with data
/// is never interrupted; the guide opens from Settings at any time.
class OnboardingController extends ChangeNotifier {
  OnboardingController({this.settings, GuideProgress? progress})
    : progress = progress ?? GuideProgress();

  static const settingKey = 'onboarding';

  final SettingsStore? settings;
  final GuideProgress progress;
  bool _offerChecked = false, _disposed = false;

  OnboardingPhase get phase => progress.phase;
  bool get visible => phase != OnboardingPhase.hidden;

  /// Offers the guide when this device never answered it and the workspace
  /// is [empty]. A workspace with data is remembered as [existing], so a
  /// later empty state (everything deleted) does not offer it either.
  /// Unreadable settings decide nothing.
  Future<void> offerOnFirstLaunch({required bool empty}) async {
    if (_offerChecked) return;
    _offerChecked = true;
    // Already running: the shell reopened under a running guide.
    if (phase != OnboardingPhase.hidden) return;
    final store = settings;
    if (store == null) return;
    final String? saved;
    try {
      saved = await store.readSetting(settingKey);
    } catch (_) {
      return;
    }
    if (saved != null || _disposed || phase != OnboardingPhase.hidden) return;
    if (!empty) return _save(OnboardingOutcome.existing);
    _set(OnboardingPhase.invite);
  }

  /// Starts the guide from the offer or from Settings.
  void start() {
    progress
      ..accountSkipped = false
      ..field = null;
    _set(OnboardingPhase.tour);
  }

  /// Back or Escape: out of the way, with a note to continue.
  void pause() {
    if (phase == OnboardingPhase.tour) _set(OnboardingPhase.paused);
  }

  void resume() {
    if (phase == OnboardingPhase.paused) _set(OnboardingPhase.tour);
  }

  void skipAccount() {
    progress.accountSkipped = true;
    _changed();
  }

  void pointAt(String? field) {
    if (progress.field == field) return;
    progress.field = field;
    _changed();
  }

  /// Hides the guide and remembers [outcome]. Nothing else happens: no
  /// step, form or server operation starts from here.
  void close(OnboardingOutcome outcome) {
    if (_disposed || phase == OnboardingPhase.hidden) return;
    progress.field = null;
    _set(OnboardingPhase.hidden);
    unawaited(_save(outcome));
  }

  void _set(OnboardingPhase value) {
    if (_disposed) return;
    progress.phase = value;
    notifyListeners();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _save(OnboardingOutcome outcome) async {
    try {
      await settings?.writeSetting(settingKey, outcome.name);
    } catch (_) {
      // The offer may come back on the next launch; nothing else depends on it.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
