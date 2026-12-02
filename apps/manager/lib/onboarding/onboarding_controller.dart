import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

enum OnboardingPhase {
  hidden,

  /// The first-launch offer: start the guide or not now.
  invite,

  /// Steps over the real interface.
  tour,

  /// Interrupted with Back or Escape, or the app restarted while the guide
  /// ran: a small note offers to continue.
  paused,
}

/// The stages of the guide, in order. A stage that this device does not
/// offer (no Google account, no publication) is left out of the run.
enum GuidePhase { account, server, connection, protocol, publication, client }

/// How many servers, protocols and clients there were when a run began. A
/// stage that adds one is done when its count grows, so a run started over
/// on a filled workspace still walks through every stage.
typedef GuideCounts = ({int servers, int protocols, int clients});

/// How the guide was left. Kept on this device only: the `settings` table
/// never enters a backup or the synchronized snapshot.
enum OnboardingOutcome {
  /// Running or paused; after a restart it comes back paused.
  running,

  /// Closed before the end: Settings continue from the same stage.
  closed,

  /// Finished or every stage skipped: Settings start over.
  done,

  /// The workspace already had data when this version first opened it.
  existing,
}

/// The guide's state that outlives one shell: signing in can bring a cloud
/// copy, which reopens the workspace, and the guide continues there.
class GuideProgress {
  OnboardingPhase phase = OnboardingPhase.hidden;

  /// The stage the run is at; null before it reached the first one. Earlier
  /// stages are done or skipped and are not looked at again.
  GuidePhase? stage;

  /// The counts when this run began; null until the guide first reads the
  /// app after a fresh start.
  GuideCounts? base;

  /// The form field the guide points at; focus moves it as well.
  String? field;
}

/// The visual guide. Which step shows is derived from the app's state and
/// the current stage (see `resolveGuideStep`); this keeps the stage, the
/// counts the run began with and the field in a form, and remembers them on
/// this device. It never creates, enters or confirms anything itself.
///
/// On a clean first launch it offers itself once. A workspace with data is
/// never interrupted; the guide opens from Settings at any time: where it
/// was left, or from the start once it was finished.
class OnboardingController extends ChangeNotifier {
  OnboardingController({this.settings, GuideProgress? progress})
    : progress = progress ?? GuideProgress();

  static const settingKey = 'onboarding';

  final SettingsStore? settings;
  final GuideProgress progress;
  bool _offerChecked = false, _disposed = false, _loaded = false;
  bool _starting = false;
  _Record? _record;

  /// Writes go one after another, so a later one is never overwritten.
  Future<void> _writes = Future.value();

  OnboardingPhase get phase => progress.phase;
  bool get visible => phase != OnboardingPhase.hidden;

  /// Offers the guide when this device never answered it and the workspace
  /// is [empty]; a guide the app closed under brings back the paused note.
  /// A workspace with data is remembered as [OnboardingOutcome.existing],
  /// so a later empty state (everything deleted) does not offer it either.
  /// Unreadable settings decide nothing.
  Future<void> offerOnFirstLaunch({required bool empty}) async {
    if (_offerChecked) return;
    _offerChecked = true;
    // Already running: the shell reopened under a running guide.
    if (phase != OnboardingPhase.hidden || settings == null) return;
    if (!await _load() || _disposed || phase != OnboardingPhase.hidden) return;
    final record = _record;
    if (record == null) {
      if (!empty) return _save(OnboardingOutcome.existing);
      return _set(OnboardingPhase.invite);
    }
    if (record.outcome == OnboardingOutcome.running) {
      _restore(record);
      _set(OnboardingPhase.paused);
    }
  }

  /// Starts the guide from the offer or from Settings: an unfinished run
  /// continues at its stage, a finished one starts over.
  Future<void> start() async {
    if (phase == OnboardingPhase.paused) return resume();
    if (phase == OnboardingPhase.tour || _starting) return;
    _starting = true;
    try {
      await _load();
    } finally {
      _starting = false;
    }
    // Meanwhile the guide may have started another way.
    if (_disposed ||
        phase == OnboardingPhase.tour ||
        phase == OnboardingPhase.paused) {
      return;
    }
    final record = _record;
    if (record != null &&
        (record.outcome == OnboardingOutcome.running ||
            record.outcome == OnboardingOutcome.closed) &&
        record.stage != null) {
      _restore(record);
    } else {
      progress
        ..stage = null
        ..base = null;
    }
    progress.field = null;
    _set(OnboardingPhase.tour);
    unawaited(_save(OnboardingOutcome.running));
  }

  /// Back or Escape: out of the way, with a note to continue.
  void pause() {
    if (phase == OnboardingPhase.tour) _set(OnboardingPhase.paused);
  }

  void resume() {
    if (phase == OnboardingPhase.paused) _set(OnboardingPhase.tour);
  }

  /// The guide reached [stage] on its own (the earlier ones are done) or
  /// read the app's [counts]; null while they are still loading. Read
  /// during a build: it remembers without notifying.
  ///
  /// The counts a run began with only go down: a server, protocol or client
  /// deleted since then lowers them, so the next one added still completes
  /// its stage (RU 2026-12-02: a server saved after the old one was deleted
  /// left the guide asking for a server again).
  void reached(GuidePhase stage, GuideCounts? counts) {
    final old = progress.base;
    final base = old == null || counts == null
        ? old ?? counts
        : (
            servers: math.min(old.servers, counts.servers),
            protocols: math.min(old.protocols, counts.protocols),
            clients: math.min(old.clients, counts.clients),
          );
    if (progress.stage == stage && base == old) return;
    // A new stage starts its forms from their first field.
    if (progress.stage != stage) progress.field = null;
    progress
      ..stage = stage
      ..base = base;
    unawaited(_save(OnboardingOutcome.running));
  }

  /// Leaves [stage] for the next one in [phases]; after the last one the
  /// guide is finished.
  void skipStage(GuidePhase stage, List<GuidePhase> phases) {
    final next = phases.where((p) => p.index > stage.index).firstOrNull;
    if (next == null) return finish();
    progress
      ..stage = next
      ..field = null;
    _changed();
    unawaited(_save(OnboardingOutcome.running));
  }

  void pointAt(String? field) {
    if (progress.field == field) return;
    progress.field = field;
    _changed();
  }

  /// Hides the guide; Settings continue from the same stage. Nothing else
  /// happens: no step, form or server operation starts from here.
  void close() => _hide(OnboardingOutcome.closed);

  /// The goal is reached or every stage was passed by.
  void finish() => _hide(OnboardingOutcome.done);

  void _hide(OnboardingOutcome outcome) {
    if (_disposed || phase == OnboardingPhase.hidden) return;
    progress.field = null;
    _set(OnboardingPhase.hidden);
    unawaited(_save(outcome));
  }

  void _restore(_Record record) {
    progress
      ..stage = record.stage
      ..base = record.base;
  }

  /// Reads the saved record once; false when the settings are unreadable.
  Future<bool> _load() async {
    if (_loaded) return true;
    final store = settings;
    if (store == null) return true;
    try {
      _record = _Record.parse(await store.readSetting(settingKey));
      _loaded = true;
      return true;
    } catch (_) {
      return false;
    }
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
    final record = _record = _Record(
      outcome,
      outcome == OnboardingOutcome.existing ? null : progress.stage,
      outcome == OnboardingOutcome.existing ? null : progress.base,
    );
    _loaded = true;
    final store = settings;
    if (store == null) return;
    final write = _writes.then((_) async {
      try {
        await store.writeSetting(settingKey, record.encode());
      } catch (_) {
        // The offer may come back on the next launch; nothing else depends
        // on it.
      }
    });
    _writes = write;
    await write;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The saved form of a run: how it was left, its stage and its counts.
class _Record {
  const _Record(this.outcome, this.stage, this.base);
  final OnboardingOutcome outcome;
  final GuidePhase? stage;
  final GuideCounts? base;

  /// Null when nothing was saved. A value this version cannot read (an
  /// earlier version's plain outcome) counts as a finished guide.
  static _Record? parse(String? value) {
    if (value == null) return null;
    try {
      final json = jsonDecode(value) as Map<String, Object?>;
      GuidePhase? stage;
      for (final p in GuidePhase.values) {
        if (p.name == json['stage']) stage = p;
      }
      final base = json['base'];
      return _Record(
        OnboardingOutcome.values.byName(json['outcome']! as String),
        stage,
        base is List && base.length == 3 && base.every((n) => n is int)
            ? (
                servers: base[0] as int,
                protocols: base[1] as int,
                clients: base[2] as int,
              )
            : null,
      );
    } catch (_) {
      return const _Record(OnboardingOutcome.done, null, null);
    }
  }

  String encode() => jsonEncode({
    'outcome': outcome.name,
    'stage': ?stage?.name,
    if (base case final b?) 'base': [b.servers, b.protocols, b.clients],
  });
}
