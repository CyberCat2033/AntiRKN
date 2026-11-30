import 'dart:async';

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

/// The controls the guide points at. Each one is a real control of its page
/// wrapped in an `AppSpotlightTarget` with this id.
abstract final class OnboardingTargets {
  static const addServer = 'onboarding-add-server';
  static const firstServer = 'onboarding-first-server';
  static const addClient = 'onboarding-add-client';
  static const firstClient = 'onboarding-first-client';

  /// The settings menu row of the backup page (see `SettingsHub`).
  static const backup = 'settings-backup';
}

enum OnboardingPhase {
  hidden,

  /// The first-launch offer: show the guide, skip it or restore a backup.
  invite,

  /// A step of the guide over the real interface.
  tour,
}

/// How the guide was left. Kept on this device only: the `settings` table
/// never enters a backup or the synchronized snapshot.
enum OnboardingOutcome {
  /// Skipped, closed with Back or Escape, or its control disappeared.
  skipped,

  /// The last step was confirmed or a highlighted control was used.
  done,

  /// The user chose to restore a backup from the offer.
  restore,

  /// The workspace already had data when this version first opened it.
  existing,
}

/// The visual guide: three steps over the real Servers, Clients and
/// Settings pages. It never creates anything itself; it only shows where.
///
/// On a clean first launch it offers itself once. A workspace with data
/// (an earlier install, a received cloud copy, a restored backup) is never
/// interrupted; the guide opens from Settings at any time.
class OnboardingController extends ChangeNotifier {
  OnboardingController({this.settings});

  static const settingKey = 'onboarding';
  static const steps = 3;

  final SettingsStore? settings;
  OnboardingPhase phase = OnboardingPhase.hidden;
  int step = 0;
  bool _offerChecked = false, _disposed = false;

  bool get visible => phase != OnboardingPhase.hidden;
  bool get last => step == steps - 1;

  /// Offers the guide when this device never answered it and the workspace
  /// is [empty]. A workspace with data is remembered as [existing], so a
  /// later empty state (everything deleted) does not offer it either.
  /// Unreadable settings decide nothing.
  Future<void> offerOnFirstLaunch({required bool empty}) async {
    if (_offerChecked) return;
    _offerChecked = true;
    final store = settings;
    if (store == null) return;
    final String? saved;
    try {
      saved = await store.readSetting(settingKey);
    } catch (_) {
      return;
    }
    if (saved != null || _disposed) return;
    if (!empty) return _save(OnboardingOutcome.existing);
    if (phase != OnboardingPhase.hidden) return;
    phase = OnboardingPhase.invite;
    notifyListeners();
  }

  /// Starts the guide at its first step, from the offer or from Settings.
  void start() => show(0);

  void show(int value) {
    if (_disposed) return;
    phase = OnboardingPhase.tour;
    step = value.clamp(0, steps - 1);
    notifyListeners();
  }

  void next() {
    if (phase != OnboardingPhase.tour) return;
    if (last) return close(OnboardingOutcome.done);
    show(step + 1);
  }

  void previous() {
    if (phase == OnboardingPhase.tour && step > 0) show(step - 1);
  }

  /// Hides the guide and remembers [outcome]. Nothing else happens: no
  /// step, form or server operation starts from here.
  void close(OnboardingOutcome outcome) {
    if (_disposed || phase == OnboardingPhase.hidden) return;
    phase = OnboardingPhase.hidden;
    notifyListeners();
    unawaited(_save(outcome));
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
