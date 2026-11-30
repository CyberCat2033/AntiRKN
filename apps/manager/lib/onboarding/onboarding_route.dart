import 'package:antirkn_domain/antirkn_domain.dart';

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
  static const inboundSave = 'vpn-inbound-save';
  // Publication.
  static const profiles = 'settings-profiles';
  static const settingsBack = 'settings-back';
  static const publicationAuthorize = 'publication-authorize';
  static const publicationEnable = 'publication-configure';
  // Client.
  static const addClient = 'onboarding-add-client';
  static const firstClient = 'onboarding-first-client';
  static const clientName = 'vpn-user-name';
  static const clientSave = 'vpn-user-save';
  static const clientCard = 'client-card';
  static const qr = 'profile-link-qr';
}

enum GuidePhase { account, server, connection, protocol, publication, client }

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
    this.hasServer = false,
    this.server,
    this.hasProtocols = false,
    this.vpnWorking = false,
    this.publicationAvailable = false,
    this.publicationReady = false,
    this.hasClients = false,
  });

  /// Whether a target is on screen now.
  final bool Function(String id) shows;

  /// The shell's destination: 0 servers, 1 clients, 2 settings.
  final int destination;

  /// The target holding keyboard focus.
  final Object? focused;
  final bool accountAvailable, signedIn, syncWorking;

  /// A server is saved (the catalogue or the open draft).
  final bool hasServer;
  final GuideServer? server;
  final bool hasProtocols, vpnWorking;
  final bool publicationAvailable, publicationReady;
  final bool hasClients;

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

/// The step the app is at now. Waits, errors and the user's own detours
/// all lead back here: the step follows the state, not a counter.
GuideStep resolveGuideStep(GuideWorld w, GuideProgress p) {
  bool shows(String id) => w.shows(id);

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
    );
  }

  // Account: a returning user's data comes from the cloud.
  if (w.accountAvailable && !w.hasServer) {
    if (!w.signedIn && !p.accountSkipped) {
      if (shows(GuideTargets.signIn)) {
        return const GuideStep(
          'accountSignIn',
          GuidePhase.account,
          target: GuideTargets.signIn,
        );
      }
      if (shows(GuideTargets.signInRow)) {
        return const GuideStep(
          'accountRow',
          GuidePhase.account,
          target: GuideTargets.signInRow,
        );
      }
      if (shows(GuideTargets.sync)) {
        return const GuideStep(
          'accountSync',
          GuidePhase.account,
          target: GuideTargets.sync,
        );
      }
      return navigate(2, GuidePhase.account, 'accountNote');
    }
    if (w.signedIn && shows(GuideTargets.signInClose)) {
      return const GuideStep(
        'accountClose',
        GuidePhase.account,
        target: GuideTargets.signInClose,
      );
    }
    if (w.signedIn && w.syncWorking) {
      return const GuideStep(
        'accountWait',
        GuidePhase.account,
        kind: GuideKind.wait,
      );
    }
  }

  // Server: the form, field by field.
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
  if (!w.hasServer) {
    if (shows(GuideTargets.host)) {
      return form(GuidePhase.server, serverFields, start: GuideTargets.host);
    }
    if (shows(GuideTargets.addServer)) {
      return const GuideStep(
        'addServer',
        GuidePhase.server,
        target: GuideTargets.addServer,
      );
    }
    return navigate(0, GuidePhase.server, 'serverNote');
  }

  // Connection and protocol need the server open.
  if (!w.hasProtocols) {
    if (s == null || !s.saved) {
      if (shows(GuideTargets.firstServer)) {
        return const GuideStep(
          'openServer',
          GuidePhase.connection,
          target: GuideTargets.firstServer,
        );
      }
      return navigate(0, GuidePhase.connection, 'serverNote');
    }
    if (s.challenge) {
      return tap(
        'trust',
        GuidePhase.connection,
        GuideTargets.trust,
        kind: GuideKind.decide,
      );
    }
    if (s.busy) {
      return const GuideStep(
        'connecting',
        GuidePhase.connection,
        kind: GuideKind.wait,
      );
    }
    if (!s.connected) {
      // The connection settings are open: fix them there.
      if (shows(GuideTargets.host)) {
        return form(
          GuidePhase.connection,
          serverFields,
          start: secret ?? GuideTargets.host,
          retry: s.error,
        );
      }
      if (s.error && shows(GuideTargets.serverError)) {
        return const GuideStep(
          'serverError',
          GuidePhase.connection,
          target: GuideTargets.serverError,
        );
      }
      return tap(
        'reconnect',
        GuidePhase.connection,
        GuideTargets.serverConnect,
      );
    }
    if (s.privileges) {
      if (shows(GuideTargets.sudo)) {
        return form(GuidePhase.connection, const [
          GuideTargets.sudo,
          GuideTargets.sudoCheck,
        ], start: GuideTargets.sudo);
      }
      return tap('privileges', GuidePhase.connection, GuideTargets.privileges);
    }
    if (!s.runnerReady) {
      return const GuideStep(
        'preparing',
        GuidePhase.connection,
        kind: GuideKind.wait,
      );
    }
    if (shows(GuideTargets.install)) {
      return const GuideStep(
        'install',
        GuidePhase.protocol,
        target: GuideTargets.install,
      );
    }
    if (s.installing) {
      return const GuideStep(
        'installing',
        GuidePhase.protocol,
        kind: GuideKind.wait,
      );
    }
    if (shows(GuideTargets.panelUser)) {
      // The fields are disabled while the sign-in runs.
      if (s.runnerBusy) {
        return const GuideStep(
          'panelSigningIn',
          GuidePhase.protocol,
          kind: GuideKind.wait,
        );
      }
      return form(GuidePhase.protocol, const [
        GuideTargets.panelUser,
        GuideTargets.panelPassword,
        GuideTargets.panelConnect,
      ], start: GuideTargets.panelUser);
    }
    if (shows(GuideTargets.inboundSave)) {
      return const GuideStep(
        'inboundSave',
        GuidePhase.protocol,
        target: GuideTargets.inboundSave,
      );
    }
    if (w.vpnWorking) {
      return const GuideStep(
        'applying',
        GuidePhase.protocol,
        kind: GuideKind.wait,
      );
    }
    if (shows(GuideTargets.panelLoginOpen)) {
      return const GuideStep(
        'panelLoginOpen',
        GuidePhase.protocol,
        target: GuideTargets.panelLoginOpen,
      );
    }
    if (shows(GuideTargets.inboundAdd)) {
      return const GuideStep(
        'inboundAdd',
        GuidePhase.protocol,
        target: GuideTargets.inboundAdd,
      );
    }
    return tap(
      s.panelDetected ? 'openVless' : 'installVless',
      GuidePhase.protocol,
      GuideTargets.vless,
    );
  }
  // The new inbound is being applied: clients wait for it.
  if (w.vpnWorking && !w.hasClients) {
    return const GuideStep(
      'applying',
      GuidePhase.protocol,
      kind: GuideKind.wait,
    );
  }

  // Publication: the QR code is the link to the client's profile on Drive.
  if (w.publicationAvailable && !w.publicationReady) {
    if (shows(GuideTargets.publicationEnable)) {
      return const GuideStep(
        'publicationEnable',
        GuidePhase.publication,
        target: GuideTargets.publicationEnable,
      );
    }
    if (shows(GuideTargets.publicationAuthorize)) {
      return const GuideStep(
        'publicationAuthorize',
        GuidePhase.publication,
        target: GuideTargets.publicationAuthorize,
      );
    }
    if (shows(GuideTargets.profiles)) {
      return const GuideStep(
        'publicationOpen',
        GuidePhase.publication,
        target: GuideTargets.profiles,
      );
    }
    return navigate(2, GuidePhase.publication, 'publicationNote');
  }

  // Client.
  if (!w.hasClients) {
    if (shows(GuideTargets.clientName)) {
      return form(GuidePhase.client, const [
        GuideTargets.clientName,
        GuideTargets.clientSave,
      ], start: GuideTargets.clientName);
    }
    if (shows(GuideTargets.addClient)) {
      return const GuideStep(
        'addClient',
        GuidePhase.client,
        target: GuideTargets.addClient,
      );
    }
    return navigate(1, GuidePhase.client, 'clientNote');
  }
  if (shows(GuideTargets.qr)) {
    return const GuideStep(
      'qr',
      GuidePhase.client,
      target: GuideTargets.qr,
      kind: GuideKind.done,
    );
  }
  if (shows(GuideTargets.clientCard)) {
    return const GuideStep(
      'publishing',
      GuidePhase.client,
      target: GuideTargets.clientCard,
      kind: GuideKind.done,
    );
  }
  if (shows(GuideTargets.firstClient)) {
    return const GuideStep(
      'openClient',
      GuidePhase.client,
      target: GuideTargets.firstClient,
    );
  }
  return navigate(1, GuidePhase.client, 'clientNote');
}
