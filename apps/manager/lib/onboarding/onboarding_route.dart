import 'package:tunhub_domain/tunhub_domain.dart';

import 'onboarding_controller.dart';

/// The real controls the guide points at. Each is wrapped in an
/// `AppSpotlightTarget` with this id where it is built.
abstract final class GuideTargets {
  /// A section of the shell's navigation: 0 servers, 1 clients, 2 settings.
  static String destination(int index) => 'onboarding-destination-$index';
  // Account.
  static const sync = 'settings-sync';
  static const signInRow = 'google-drive-sign-in';
  static const signIn = 'google-sign-in';
  static const signInClose = 'google-sign-in-close';
  // Server.
  static const addServer = 'onboarding-add-server';
  static const firstServer = 'onboarding-first-server';

  /// The server page's Back while it leads to the overview, not the list.
  static const serverBack = 'server-back';

  /// The server overview's Back to the list of servers.
  static const serverListBack = 'server-list-back';
  static const host = 'ssh-host';
  static const port = 'ssh-port';
  static const user = 'ssh-user';
  static const auth = 'ssh-auth';
  static const password = 'ssh-password';
  static const key = 'ssh-pick-key';
  static const connect = 'ssh-connect';
  // Connection.
  static const trust = 'ssh-trust';
  static const serverError = 'server-error';
  static const serverConnect = 'server-connect';
  static const privileges = 'server-privileges';
  static const sudo = 'sudo-password';
  static const sudoCheck = 'sudo-check';
  // Protocol.
  static const vless = 'protocol-vless';
  static const install = 'protocol-install';
  static const panelLoginOpen = 'vless-panel-login';
  static const panelUser = 'panel-login-username';
  static const panelPassword = 'panel-login-password';
  static const panelConnect = 'panel-login-connect';
  static const inboundAdd = 'vpn-inbound-add';
  static const inboundTarget = 'vpn-inbound-target';
  static const inboundSave = 'vpn-inbound-save';
  // The REALITY target search, opened from the inbound form.
  static const realityFind = 'vpn-reality-find';
  static const realitySearch = 'reality-search';
  static const realityStart = 'reality-search-start';
  static const realityStop = 'reality-search-stop';

  /// The "How to search" dialog Start opens: its choices and its Start.
  static const realityHow = 'reality-search-how';
  static const realityHowStart = 'reality-search-how-start';

  /// "Use" on the best suitable site found.
  static const realityUse = 'reality-use-first';
  // Publication.
  static const profiles = 'settings-profiles';
  static const settingsBack = 'settings-back';

  /// The Client profiles page's row that opens the publication setup.
  static const publicationSetup = 'publication-setup';
  static const publicationAuthorize = 'publication-authorize';
  static const publicationEnable = 'publication-configure';
  static const publicationClose = 'publication-close';
  // Client.
  static const addClient = 'onboarding-add-client';
  static const firstClient = 'onboarding-first-client';
  static const clientName = 'vpn-user-name';
  static const clientSave = 'vpn-user-save';
  static const clientCard = 'client-card';
  static const qr = 'profile-link-qr';
}

enum GuideKind {
  /// The user presses the highlighted control.
  tap,

  /// The user chooses between the highlighted controls (trust a changed
  /// key or not): none of them is focused in advance.
  decide,

  /// A form field: Enter or Next moves on, focus moves the guide.
  field,

  /// An operation runs: a note without the veil, the app stays usable.
  wait,

  /// The guide does not see where to point: a note without the veil.
  note,

  /// The goal is on screen.
  done,
}

/// The open server as far as the guide is concerned.
typedef GuideServer = ({
  bool saved,
  bool busy,
  bool connected,
  bool error,
  bool challenge,
  bool privileges,
  bool runnerReady,
  bool installing,
  bool panelDetected,

  /// The runner talks to the server (signing in to the panel).
  bool runnerBusy,
  SshAuthMethod auth,

  /// The connection failed where a temporary ban of this device's address
  /// is likely: how long such a ban lasts; null otherwise.
  Duration? possibleBan,
});

/// What the guide reads from the app to choose a step.
class GuideWorld {
  const GuideWorld({
    required this.shows,
    this.destination = 0,
    this.focused,
    this.accountAvailable = false,
    this.signedIn = false,
    this.syncWorking = false,
    this.servers = 0,
    this.server,
    this.protocols = 0,
    this.vpnWorking = false,
    this.publicationAvailable = false,
    this.publicationReady = false,
    this.clients = 0,
    this.filled = _unknown,
    this.countsLoaded = true,
  });

  static bool? _unknown(String id) => null;

  /// Whether a target is on screen now.
  final bool Function(String id) shows;

  /// The shell's destination: 0 servers, 1 clients, 2 settings.
  final int destination;

  /// The target holding keyboard focus.
  final Object? focused;
  final bool accountAvailable, signedIn, syncWorking;

  /// Saved servers (the catalogue and the open draft).
  final int servers;
  final GuideServer? server;

  /// Protocols clients can connect with, and clients not deleted.
  final int protocols, clients;
  final bool vpnWorking;
  final bool publicationAvailable, publicationReady;

  /// Whether a field target on screen holds a value; null when unknown.
  final bool? Function(String id) filled;

  /// Whether [servers], [protocols] and [clients] are read: a list still
  /// loading (a launch, a workspace reopened after signing in) shows none.
  final bool countsLoaded;

  GuideCounts get counts =>
      (servers: servers, protocols: protocols, clients: clients);

  List<GuidePhase> get phases => [
    if (accountAvailable) GuidePhase.account,
    GuidePhase.server,
    GuidePhase.connection,
    GuidePhase.protocol,
    if (publicationAvailable) GuidePhase.publication,
    GuidePhase.client,
  ];
}

class GuideStep {
  const GuideStep(
    this.id,
    this.phase, {
    this.target,
    this.kind = GuideKind.tap,
    this.fields = const [],
    this.destination,
    this.retry = false,
    this.ban,
    this.reachable = const {},
  });

  /// Names the step's text.
  final String id;
  final GuidePhase phase;
  final String? target;
  final GuideKind kind;

  /// The fields of the form a field step belongs to, in order.
  final List<String> fields;

  /// The destination a navigation step asks to open.
  final int? destination;

  /// A field step after a failed connection.
  final bool retry;

  /// The failed connection may be a temporary ban of this device's address
  /// ([GuideServer] `possibleBan`): waiting helps, not the fields.
  final Duration? ban;

  /// Other controls that stay usable under the veil.
  final Set<String> reachable;

  bool get veiled =>
      target != null && kind != GuideKind.wait && kind != GuideKind.note;

  String? get nextField {
    final i = fields.indexOf(target ?? '');
    return i < 0 || i + 1 >= fields.length ? null : fields[i + 1];
  }

  String? get previousField {
    final i = fields.indexOf(target ?? '');
    return i <= 0 ? null : fields[i - 1];
  }
}

/// The step the app is at now: the first stage from the current one that
/// is not done yet, and within it the step the state calls for. Waits,
/// errors and the user's own detours all lead back here: the step follows
/// the state, not a counter. Stages before the current one are done or
/// skipped and are not looked at again.
GuideStep resolveGuideStep(GuideWorld w, GuideProgress p) {
  bool shows(String id) => w.shows(id);
  final base = p.base ?? w.counts;

  /// Into section [destination] and back to its first page; a note only
  /// when the guide sees no way there.
  GuideStep navigate(int destination, GuidePhase phase, String note) {
    final section = GuideTargets.destination(destination);
    if (w.destination != destination) {
      return shows(section)
          ? GuideStep(
              'navigate',
              phase,
              target: section,
              destination: destination,
            )
          : GuideStep(note, phase, kind: GuideKind.note);
    }
    final (back, id) = switch (destination) {
      0 when shows(GuideTargets.serverListBack) => (
        GuideTargets.serverListBack,
        'serverListBack',
      ),
      0 => (GuideTargets.serverBack, 'serverBack'),
      2 => (GuideTargets.settingsBack, 'settingsBack'),
      _ => (null, ''),
    };
    return back != null && shows(back)
        ? GuideStep(id, phase, target: back)
        : GuideStep(note, phase, kind: GuideKind.note);
  }

  /// A control on the open server's overview.
  GuideStep tap(
    String id,
    GuidePhase phase,
    String target, {
    GuideKind kind = GuideKind.tap,
  }) => shows(target)
      ? GuideStep(id, phase, target: target, kind: kind)
      : navigate(0, phase, id);

  GuideStep form(
    GuidePhase phase,
    List<String> fields, {
    required String start,
    bool retry = false,
    Duration? ban,
    Set<String> reachable = const {},
  }) {
    final focused = w.focused;
    final field = fields.contains(focused)
        ? focused! as String
        : fields.contains(p.field)
        ? p.field!
        : start;
    return GuideStep(
      field,
      phase,
      target: field,
      kind: field == fields.last ? GuideKind.tap : GuideKind.field,
      fields: fields,
      retry: retry,
      ban: retry ? ban : null,
      reachable: reachable,
    );
  }

  final s = w.server;
  final secret = switch (s?.auth ?? SshAuthMethod.password) {
    SshAuthMethod.password => GuideTargets.password,
    SshAuthMethod.privateKey => GuideTargets.key,
    SshAuthMethod.agent => null,
  };
  final serverFields = [
    GuideTargets.host,
    GuideTargets.port,
    GuideTargets.user,
    GuideTargets.auth,
    ?secret,
    GuideTargets.connect,
  ];

  // Account: a returning user's data comes from the cloud.
  GuideStep? account() {
    const phase = GuidePhase.account;
    if (!w.signedIn) {
      if (shows(GuideTargets.signIn)) {
        return const GuideStep(
          'accountSignIn',
          phase,
          target: GuideTargets.signIn,
        );
      }
      if (shows(GuideTargets.signInRow)) {
        return const GuideStep(
          'accountRow',
          phase,
          target: GuideTargets.signInRow,
        );
      }
      if (shows(GuideTargets.sync)) {
        return const GuideStep('accountSync', phase, target: GuideTargets.sync);
      }
      return navigate(2, phase, 'accountNote');
    }
    if (shows(GuideTargets.signInClose)) {
      return const GuideStep(
        'accountClose',
        phase,
        target: GuideTargets.signInClose,
      );
    }
    if (w.syncWorking) {
      return const GuideStep('accountWait', phase, kind: GuideKind.wait);
    }
    return null;
  }

  // Server: the form, field by field, until one more server is saved.
  GuideStep? server() {
    const phase = GuidePhase.server;
    if (w.servers > base.servers) return null;
    if (shows(GuideTargets.host)) {
      return form(phase, serverFields, start: GuideTargets.host);
    }
    if (shows(GuideTargets.addServer)) {
      return const GuideStep(
        'addServer',
        phase,
        target: GuideTargets.addServer,
      );
    }
    return navigate(0, phase, 'serverNote');
  }

  /// The open server, connected with its runner ready; null when it is.
  /// Later stages need it too and lead back here under their own name.
  GuideStep? connect(GuidePhase phase) {
    if (s == null || !s.saved) {
      if (shows(GuideTargets.firstServer)) {
        return GuideStep('openServer', phase, target: GuideTargets.firstServer);
      }
      return navigate(0, phase, 'serverNote');
    }
    if (s.challenge) {
      return tap('trust', phase, GuideTargets.trust, kind: GuideKind.decide);
    }
    if (s.busy) return GuideStep('connecting', phase, kind: GuideKind.wait);
    if (!s.connected) {
      // The connection settings are open: fix them there.
      if (shows(GuideTargets.host)) {
        return form(
          phase,
          serverFields,
          start: secret ?? GuideTargets.host,
          retry: s.error,
          ban: s.possibleBan,
        );
      }
      if (s.error && shows(GuideTargets.serverError)) {
        return GuideStep(
          'serverError',
          phase,
          target: GuideTargets.serverError,
        );
      }
      return tap('reconnect', phase, GuideTargets.serverConnect);
    }
    if (s.privileges) {
      if (shows(GuideTargets.sudo)) {
        return form(phase, const [
          GuideTargets.sudo,
          GuideTargets.sudoCheck,
        ], start: GuideTargets.sudo);
      }
      return tap('privileges', phase, GuideTargets.privileges);
    }
    if (!s.runnerReady) {
      return GuideStep('preparing', phase, kind: GuideKind.wait);
    }
    return null;
  }

  // Protocol: one more inbound, saved and applied.
  GuideStep? protocol() {
    const phase = GuidePhase.protocol;
    if (w.protocols > base.protocols) {
      return w.vpnWorking
          ? const GuideStep('applying', phase, kind: GuideKind.wait)
          : null;
    }
    if (connect(phase) case final step?) return step;
    final s = w.server!;
    // The REALITY target search, above the inbound form; its "How to
    // search" dialog above both.
    if (shows(GuideTargets.realityHowStart)) {
      return const GuideStep(
        'realityHow',
        phase,
        target: GuideTargets.realityHowStart,
        reachable: {GuideTargets.realityHow},
      );
    }
    if (shows(GuideTargets.realityStop)) {
      return const GuideStep('realitySearching', phase, kind: GuideKind.wait);
    }
    if (shows(GuideTargets.realityUse)) {
      return const GuideStep(
        'realityUse',
        phase,
        target: GuideTargets.realityUse,
      );
    }
    if (shows(GuideTargets.realityStart)) {
      return const GuideStep(
        'realityStart',
        phase,
        target: GuideTargets.realityStart,
      );
    }
    if (shows(GuideTargets.realitySearch)) {
      return const GuideStep('realitySearching', phase, kind: GuideKind.wait);
    }
    if (shows(GuideTargets.install)) {
      return const GuideStep('install', phase, target: GuideTargets.install);
    }
    if (s.installing) {
      return const GuideStep('installing', phase, kind: GuideKind.wait);
    }
    if (shows(GuideTargets.panelUser)) {
      // The fields are disabled while the sign-in runs.
      if (s.runnerBusy) {
        return const GuideStep('panelSigningIn', phase, kind: GuideKind.wait);
      }
      return form(phase, const [
        GuideTargets.panelUser,
        GuideTargets.panelPassword,
        GuideTargets.panelConnect,
      ], start: GuideTargets.panelUser);
    }
    if (shows(GuideTargets.inboundSave)) {
      // REALITY needs a target before the inbound can be saved: the search
      // finds and checks one; it can be typed as well.
      final target = shows(GuideTargets.inboundTarget);
      final find = target && shows(GuideTargets.realityFind);
      final empty = target && w.filled(GuideTargets.inboundTarget) == false;
      if (empty && find && w.focused != GuideTargets.inboundTarget) {
        return const GuideStep(
          'inboundFind',
          phase,
          target: GuideTargets.realityFind,
          reachable: {GuideTargets.inboundTarget},
        );
      }
      // Typing in the field, Find stays at hand.
      return form(
        phase,
        [if (target) GuideTargets.inboundTarget, GuideTargets.inboundSave],
        start: empty ? GuideTargets.inboundTarget : GuideTargets.inboundSave,
        reachable: {if (find) GuideTargets.realityFind},
      );
    }
    if (w.vpnWorking) {
      return const GuideStep('applying', phase, kind: GuideKind.wait);
    }
    if (shows(GuideTargets.panelLoginOpen)) {
      return const GuideStep(
        'panelLoginOpen',
        phase,
        target: GuideTargets.panelLoginOpen,
      );
    }
    if (shows(GuideTargets.inboundAdd)) {
      return const GuideStep(
        'inboundAdd',
        phase,
        target: GuideTargets.inboundAdd,
      );
    }
    return tap(
      s.panelDetected ? 'openVless' : 'installVless',
      phase,
      GuideTargets.vless,
    );
  }

  // Publication: the QR code is the link to the client's profile on Drive.
  GuideStep? publication() {
    const phase = GuidePhase.publication;
    if (w.publicationReady) {
      return shows(GuideTargets.publicationClose)
          ? const GuideStep(
              'publicationClose',
              phase,
              target: GuideTargets.publicationClose,
            )
          : null;
    }
    if (shows(GuideTargets.publicationEnable)) {
      return const GuideStep(
        'publicationEnable',
        phase,
        target: GuideTargets.publicationEnable,
      );
    }
    if (shows(GuideTargets.publicationAuthorize)) {
      return const GuideStep(
        'publicationAuthorize',
        phase,
        target: GuideTargets.publicationAuthorize,
      );
    }
    if (shows(GuideTargets.publicationSetup)) {
      return const GuideStep(
        'publicationSetup',
        phase,
        target: GuideTargets.publicationSetup,
      );
    }
    if (shows(GuideTargets.profiles)) {
      return const GuideStep(
        'publicationOpen',
        phase,
        target: GuideTargets.profiles,
      );
    }
    return navigate(2, phase, 'publicationNote');
  }

  // Client: one more client, then its QR code. The last stage never ends
  // by itself: the user closes it at the goal.
  GuideStep client() {
    const phase = GuidePhase.client;
    if (w.clients <= base.clients) {
      if (shows(GuideTargets.clientName)) {
        return form(phase, const [
          GuideTargets.clientName,
          GuideTargets.clientSave,
        ], start: GuideTargets.clientName);
      }
      if (shows(GuideTargets.addClient)) {
        return const GuideStep(
          'addClient',
          phase,
          target: GuideTargets.addClient,
        );
      }
      return navigate(1, phase, 'clientNote');
    }
    if (shows(GuideTargets.qr)) {
      return const GuideStep(
        'qr',
        phase,
        target: GuideTargets.qr,
        kind: GuideKind.done,
      );
    }
    if (shows(GuideTargets.clientCard)) {
      return const GuideStep(
        'publishing',
        phase,
        target: GuideTargets.clientCard,
        kind: GuideKind.done,
      );
    }
    if (shows(GuideTargets.firstClient)) {
      return const GuideStep(
        'openClient',
        phase,
        target: GuideTargets.firstClient,
      );
    }
    return navigate(1, phase, 'clientNote');
  }

  final current = p.stage?.index ?? 0;
  for (final stage in w.phases) {
    if (stage.index < current) continue;
    final step = switch (stage) {
      GuidePhase.account => account(),
      GuidePhase.server => server(),
      // A protocol added meanwhile (brought by the account) needs no
      // connection for the stages after it.
      GuidePhase.connection =>
        w.protocols > base.protocols ? null : connect(stage),
      GuidePhase.protocol => protocol(),
      GuidePhase.publication => publication(),
      GuidePhase.client => client(),
    };
    if (step != null) return step;
  }
  return client();
}
