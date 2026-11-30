import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:antirkn_manager/onboarding/onboarding_controller.dart';
import 'package:antirkn_manager/onboarding/onboarding_route.dart';
import 'package:flutter_test/flutter_test.dart';

GuideServer _server({
  bool saved = true,
  bool busy = false,
  bool connected = true,
  bool error = false,
  bool challenge = false,
  bool privileges = false,
  bool runnerReady = true,
  bool installing = false,
  bool panelDetected = false,
  bool runnerBusy = false,
  SshAuthMethod auth = SshAuthMethod.password,
}) => (
  saved: saved,
  busy: busy,
  connected: connected,
  error: error,
  challenge: challenge,
  privileges: privileges,
  runnerReady: runnerReady,
  installing: installing,
  panelDetected: panelDetected,
  runnerBusy: runnerBusy,
  auth: auth,
);

GuideStep _step(
  Set<String> shown, {
  GuideProgress? progress,
  int destination = 0,
  Object? focused,
  bool accountAvailable = false,
  bool signedIn = false,
  bool syncWorking = false,
  bool hasServer = false,
  GuideServer? server,
  bool hasProtocols = false,
  bool vpnWorking = false,
  bool publicationAvailable = false,
  bool publicationReady = false,
  bool hasClients = false,
}) => resolveGuideStep(
  GuideWorld(
    shows: shown.contains,
    destination: destination,
    focused: focused,
    accountAvailable: accountAvailable,
    signedIn: signedIn,
    syncWorking: syncWorking,
    hasServer: hasServer,
    server: server,
    hasProtocols: hasProtocols,
    vpnWorking: vpnWorking,
    publicationAvailable: publicationAvailable,
    publicationReady: publicationReady,
    hasClients: hasClients,
  ),
  progress ?? GuideProgress(),
);

void main() {
  final nav = [for (var i = 0; i < 3; i++) GuideTargets.destination(i)];

  group('account', () {
    test('leads to the sign-in and lets the user go on without it', () {
      expect(
        _step({...nav}, accountAvailable: true).destination,
        2,
        reason: 'from another section: open Settings',
      );
      expect(
        _step(
          {...nav, GuideTargets.sync},
          accountAvailable: true,
          destination: 2,
        ).target,
        GuideTargets.sync,
      );
      expect(
        _step({GuideTargets.signInRow}, accountAvailable: true).target,
        GuideTargets.signInRow,
      );
      expect(
        _step({
          GuideTargets.signInRow,
          GuideTargets.signIn,
        }, accountAvailable: true).target,
        GuideTargets.signIn,
      );
      expect(
        _step(
          {GuideTargets.signIn, GuideTargets.signInClose},
          accountAvailable: true,
          signedIn: true,
        ).id,
        'accountClose',
      );
      expect(
        _step(
          {},
          accountAvailable: true,
          signedIn: true,
          syncWorking: true,
        ).kind,
        GuideKind.wait,
      );
      final skipped = GuideProgress()..accountSkipped = true;
      expect(
        _step(
          {GuideTargets.addServer},
          accountAvailable: true,
          progress: skipped,
        ).id,
        'addServer',
      );
    });

    test('leads back from another settings page', () {
      final back = _step(
        {...nav, GuideTargets.settingsBack},
        accountAvailable: true,
        destination: 2,
      );
      expect(back.id, 'settingsBack');
      expect(back.target, GuideTargets.settingsBack);
      expect(back.phase, GuidePhase.account);
    });

    test('is not asked for when data is already here', () {
      expect(
        _step(
          {GuideTargets.firstServer},
          accountAvailable: true,
          hasServer: true,
        ).id,
        'openServer',
      );
    });
  });

  group('server form', () {
    final form = {
      GuideTargets.host,
      GuideTargets.port,
      GuideTargets.user,
      GuideTargets.auth,
      GuideTargets.password,
      GuideTargets.connect,
    };

    test('starts at the address and follows focus', () {
      final first = _step(form);
      expect(first.target, GuideTargets.host);
      expect(first.kind, GuideKind.field);
      expect(first.nextField, GuideTargets.port);
      expect(first.previousField, isNull);
      final focused = _step(form, focused: GuideTargets.user);
      expect(focused.target, GuideTargets.user);
      expect(focused.previousField, GuideTargets.port);
      final pointed = _step(
        form,
        progress: GuideProgress()..field = GuideTargets.auth,
      );
      expect(pointed.target, GuideTargets.auth);
      expect(pointed.nextField, GuideTargets.password);
    });

    test('ends with the connect button, a press rather than Next', () {
      final last = _step(form, focused: GuideTargets.connect);
      expect(last.kind, GuideKind.tap);
      expect(last.nextField, isNull);
      expect(last.fields, contains(GuideTargets.password));
    });

    test('asks for the key file or nothing, as the method needs', () {
      final key = _step(
        form,
        server: _server(saved: false, auth: SshAuthMethod.privateKey),
      );
      expect(key.fields, contains(GuideTargets.key));
      expect(key.fields, isNot(contains(GuideTargets.password)));
      final agent = _step(
        form,
        server: _server(saved: false, auth: SshAuthMethod.agent),
      );
      expect(agent.fields.last, GuideTargets.connect);
      expect(agent.fields, isNot(contains(GuideTargets.password)));
    });

    test('points at Add server or the Servers section first', () {
      expect(_step({GuideTargets.addServer}).target, GuideTargets.addServer);
      final navigate = _step({...nav}, destination: 2);
      expect(navigate.target, GuideTargets.destination(0));
      expect(navigate.destination, 0);
      expect(_step({}).kind, GuideKind.note);
    });
  });

  group('connection', () {
    test('waits while connecting, without the veil', () {
      final step = _step({}, hasServer: true, server: _server(busy: true));
      expect(step.kind, GuideKind.wait);
      expect(step.veiled, isFalse);
    });

    test('a failed connection points back at the secret in the form', () {
      final form = _step(
        {GuideTargets.host, GuideTargets.password, GuideTargets.connect},
        hasServer: true,
        server: _server(connected: false, error: true),
      );
      expect(form.target, GuideTargets.password);
      expect(form.retry, isTrue);
      final overview = _step(
        {GuideTargets.serverError},
        hasServer: true,
        server: _server(connected: false, error: true),
      );
      expect(overview.target, GuideTargets.serverError);
    });

    test('host key, sudo and the runner come in that order', () {
      final trust = _step(
        {GuideTargets.trust},
        hasServer: true,
        server: _server(connected: false, challenge: true),
      );
      expect(trust.target, GuideTargets.trust);
      expect(trust.kind, GuideKind.decide, reason: 'Accept is not focused');
      expect(trust.veiled, isTrue);
      final sudo = _step(
        {GuideTargets.sudo, GuideTargets.sudoCheck},
        hasServer: true,
        server: _server(privileges: true),
      );
      expect(sudo.target, GuideTargets.sudo);
      expect(sudo.nextField, GuideTargets.sudoCheck);
      expect(
        _step(
          {GuideTargets.privileges},
          hasServer: true,
          server: _server(privileges: true),
        ).target,
        GuideTargets.privileges,
      );
      expect(
        _step({}, hasServer: true, server: _server(runnerReady: false)).id,
        'preparing',
      );
    });

    test('server page steps lead there from elsewhere', () {
      final offline = _server(connected: false);
      final fromClients = _step(
        {...nav},
        hasServer: true,
        server: offline,
        destination: 1,
      );
      expect(fromClients.id, 'navigate');
      expect(fromClients.target, GuideTargets.destination(0));
      expect(fromClients.phase, GuidePhase.connection);
      final fromPage = _step(
        {...nav, GuideTargets.serverBack},
        hasServer: true,
        server: offline,
      );
      expect(fromPage.id, 'serverBack');
      expect(fromPage.target, GuideTargets.serverBack);
      expect(
        _step(
          {...nav, GuideTargets.serverBack},
          hasServer: true,
          server: _server(panelDetected: true),
        ).id,
        'serverBack',
      );
      expect(
        _step({...nav}, hasServer: true, server: offline).kind,
        GuideKind.note,
        reason: 'no way to the overview in sight',
      );
    });

    test('a saved server that is closed is opened first', () {
      expect(
        _step({GuideTargets.firstServer}, hasServer: true).target,
        GuideTargets.firstServer,
      );
    });
  });

  group('protocol', () {
    test('install, wait, sign in to the panel, add and save', () {
      final s = _server();
      expect(
        _step({GuideTargets.vless}, hasServer: true, server: s).id,
        'installVless',
      );
      expect(
        _step(
          {GuideTargets.vless, GuideTargets.install},
          hasServer: true,
          server: s,
        ).target,
        GuideTargets.install,
      );
      expect(
        _step(
          {GuideTargets.vless},
          hasServer: true,
          server: _server(installing: true),
        ).kind,
        GuideKind.wait,
      );
      final ready = _server(panelDetected: true);
      expect(
        _step({GuideTargets.vless}, hasServer: true, server: ready).id,
        'openVless',
      );
      expect(
        _step(
          {GuideTargets.panelLoginOpen, GuideTargets.inboundAdd},
          hasServer: true,
          server: ready,
        ).target,
        GuideTargets.panelLoginOpen,
      );
      const panel = {
        GuideTargets.panelUser,
        GuideTargets.panelPassword,
        GuideTargets.panelConnect,
      };
      final user = _step(
        {GuideTargets.inboundAdd, ...panel},
        hasServer: true,
        server: ready,
      );
      expect(user.target, GuideTargets.panelUser);
      expect(user.kind, GuideKind.field);
      expect(user.nextField, GuideTargets.panelPassword);
      final connect = _step(
        {GuideTargets.inboundAdd, ...panel},
        hasServer: true,
        server: ready,
        focused: GuideTargets.panelConnect,
      );
      expect(connect.kind, GuideKind.tap);
      expect(connect.previousField, GuideTargets.panelPassword);
      expect(
        _step(
          {GuideTargets.inboundAdd, ...panel},
          hasServer: true,
          server: _server(panelDetected: true, runnerBusy: true),
        ).kind,
        GuideKind.wait,
        reason: 'the fields are disabled while signing in',
      );
      expect(
        _step({GuideTargets.inboundAdd}, hasServer: true, server: ready).target,
        GuideTargets.inboundAdd,
      );
      expect(
        _step(
          {GuideTargets.inboundAdd, GuideTargets.inboundSave},
          hasServer: true,
          server: ready,
        ).target,
        GuideTargets.inboundSave,
      );
      expect(
        _step(
          {GuideTargets.inboundAdd},
          hasServer: true,
          server: ready,
          vpnWorking: true,
        ).kind,
        GuideKind.wait,
      );
    });
  });

  group('publication and client', () {
    test('publication comes before the client when it is available', () {
      expect(
        _step(
          {...nav},
          hasServer: true,
          hasProtocols: true,
          publicationAvailable: true,
        ).destination,
        2,
      );
      expect(
        _step(
          {GuideTargets.profiles},
          destination: 2,
          hasServer: true,
          hasProtocols: true,
          publicationAvailable: true,
        ).target,
        GuideTargets.profiles,
      );
      expect(
        _step(
          {GuideTargets.publicationAuthorize},
          destination: 2,
          hasServer: true,
          hasProtocols: true,
          publicationAvailable: true,
        ).target,
        GuideTargets.publicationAuthorize,
      );
      expect(
        _step(
          {GuideTargets.publicationEnable},
          destination: 2,
          hasServer: true,
          hasProtocols: true,
          publicationAvailable: true,
        ).target,
        GuideTargets.publicationEnable,
      );
    });

    test('a client from the form to the QR code', () {
      final clients = _step({...nav}, hasServer: true, hasProtocols: true);
      expect(clients.destination, 1);
      expect(clients.target, GuideTargets.destination(1));
      expect(
        _step(
          {GuideTargets.addClient},
          destination: 1,
          hasServer: true,
          hasProtocols: true,
        ).target,
        GuideTargets.addClient,
      );
      final name = _step(
        {GuideTargets.clientName, GuideTargets.clientSave},
        destination: 1,
        hasServer: true,
        hasProtocols: true,
      );
      expect(name.target, GuideTargets.clientName);
      expect(name.nextField, GuideTargets.clientSave);
      expect(
        _step(
          {GuideTargets.firstClient},
          destination: 1,
          hasServer: true,
          hasProtocols: true,
          hasClients: true,
        ).target,
        GuideTargets.firstClient,
      );
      final card = _step(
        {GuideTargets.clientCard},
        destination: 1,
        hasServer: true,
        hasProtocols: true,
        hasClients: true,
      );
      expect(card.id, 'publishing');
      final qr = _step(
        {GuideTargets.clientCard, GuideTargets.qr},
        destination: 1,
        hasServer: true,
        hasProtocols: true,
        hasClients: true,
      );
      expect(qr.target, GuideTargets.qr);
      expect(qr.kind, GuideKind.done);
    });

    test('phases list only what this device offers', () {
      expect(
        const GuideWorld(shows: _none).phases,
        isNot(contains(GuidePhase.account)),
      );
      expect(
        const GuideWorld(
          shows: _none,
          accountAvailable: true,
          publicationAvailable: true,
        ).phases,
        GuidePhase.values,
      );
    });
  });

  group('controller', () {
    test('pause, resume, skip account and close keep the local mark', () async {
      final settings = _Settings();
      final c = OnboardingController(settings: settings);
      addTearDown(c.dispose);
      await c.offerOnFirstLaunch(empty: true);
      expect(c.phase, OnboardingPhase.invite);
      c.start();
      expect(c.phase, OnboardingPhase.tour);
      c.skipAccount();
      expect(c.progress.accountSkipped, isTrue);
      c.pause();
      expect(c.phase, OnboardingPhase.paused);
      c.resume();
      expect(c.phase, OnboardingPhase.tour);
      c.close(OnboardingOutcome.done);
      await Future<void>.delayed(Duration.zero);
      expect(settings.values[OnboardingController.settingKey], 'done');
      // A new start forgets the skipped account.
      c.start();
      expect(c.progress.accountSkipped, isFalse);
    });

    test('progress shared with a new shell keeps a running guide', () async {
      final progress = GuideProgress();
      final first = OnboardingController(progress: progress)..start();
      first.dispose();
      final second = OnboardingController(
        settings: _Settings(),
        progress: progress,
      );
      addTearDown(second.dispose);
      await second.offerOnFirstLaunch(empty: false);
      expect(second.phase, OnboardingPhase.tour);
    });

    test('an existing workspace is remembered, not offered', () async {
      final settings = _Settings();
      final c = OnboardingController(settings: settings);
      addTearDown(c.dispose);
      await c.offerOnFirstLaunch(empty: false);
      expect(c.phase, OnboardingPhase.hidden);
      expect(settings.values[OnboardingController.settingKey], 'existing');
    });
  });
}

bool _none(String _) => false;

class _Settings implements SettingsStore {
  final values = <String, String>{};
  @override
  Future<String?> readSetting(String key) async => values[key];
  @override
  Future<void> writeSetting(String key, String value) async =>
      values[key] = value;
}
