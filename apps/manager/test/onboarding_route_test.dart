import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/onboarding/onboarding_guide.dart';
import 'package:tunhub/onboarding/onboarding_controller.dart';
import 'package:tunhub/onboarding/onboarding_route.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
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
  Duration? possibleBan,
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
  possibleBan: possibleBan,
);

GuideStep _step(
  Set<String> shown, {
  GuideProgress? progress,
  int destination = 0,
  Object? focused,
  bool accountAvailable = false,
  bool signedIn = false,
  bool syncWorking = false,
  int servers = 0,
  GuideServer? server,
  int protocols = 0,
  bool vpnWorking = false,
  bool publicationAvailable = false,
  bool publicationReady = false,
  int clients = 0,
  bool? Function(String id)? filled,
}) => resolveGuideStep(
  GuideWorld(
    shows: shown.contains,
    destination: destination,
    focused: focused,
    accountAvailable: accountAvailable,
    signedIn: signedIn,
    syncWorking: syncWorking,
    servers: servers,
    server: server,
    protocols: protocols,
    vpnWorking: vpnWorking,
    publicationAvailable: publicationAvailable,
    publicationReady: publicationReady,
    clients: clients,
    filled: filled ?? (_) => null,
  ),
  // A first run: it began on an empty workspace.
  progress ?? (GuideProgress()..base = _empty),
);

const GuideCounts _empty = (servers: 0, protocols: 0, clients: 0);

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
      final skipped = GuideProgress()
        ..base = _empty
        ..stage = GuidePhase.server;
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

    test('servers brought by the account pass the server stage', () {
      expect(
        _step(
          {GuideTargets.firstServer},
          accountAvailable: true,
          signedIn: true,
          servers: 1,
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
      final step = _step({}, servers: 1, server: _server(busy: true));
      expect(step.kind, GuideKind.wait);
      expect(step.veiled, isFalse);
    });

    test('a failed connection points back at the secret in the form', () {
      final form = _step(
        {GuideTargets.host, GuideTargets.password, GuideTargets.connect},
        servers: 1,
        server: _server(connected: false, error: true),
      );
      expect(form.target, GuideTargets.password);
      expect(form.retry, isTrue);
      expect(form.ban, isNull);
      final overview = _step(
        {GuideTargets.serverError},
        servers: 1,
        server: _server(connected: false, error: true),
      );
      expect(overview.target, GuideTargets.serverError);
    });

    test('a possible ban of this device rides on the field step', () {
      const ban = Duration(minutes: 30);
      final form = _step(
        {GuideTargets.host, GuideTargets.password, GuideTargets.connect},
        servers: 1,
        server: _server(connected: false, error: true, possibleBan: ban),
      );
      expect(form.target, GuideTargets.password);
      expect(form.retry, isTrue);
      expect(form.ban, ban);
      // Without an error (not connected yet) there is nothing to hint at.
      final idle = _step(
        {GuideTargets.host, GuideTargets.password, GuideTargets.connect},
        servers: 1,
        server: _server(connected: false, possibleBan: ban),
      );
      expect(idle.ban, isNull);
    });

    testWidgets('the card says a ban may hold the connection, not the '
        'field', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      String message(Duration? ban) {
        final progress = GuideProgress()
          ..phase = OnboardingPhase.tour
          ..base = _empty;
        final controller = OnboardingController(progress: progress);
        final spotlight = AppSpotlightController();
        addTearDown(controller.dispose);
        addTearDown(spotlight.dispose);
        final guide = OnboardingGuide(
          controller: controller,
          spotlight: spotlight,
          world: () => GuideWorld(
            shows: {
              GuideTargets.host,
              GuideTargets.password,
              GuideTargets.connect,
            }.contains,
            servers: 1,
            server: _server(connected: false, error: true, possibleBan: ban),
          ),
        );
        return (guide.request(context)!.card as AppCoachCard).message;
      }

      final l = AppLocalizations.of(context);
      expect(message(null), startsWith(l.onboardingRetryHint));
      final banned = message(const Duration(minutes: 30));
      expect(banned, startsWith(l.sshPossiblyBanned(30)));
      expect(banned, isNot(contains(l.onboardingRetryHint)));
    });

    test('host key, sudo and the runner come in that order', () {
      final trust = _step(
        {GuideTargets.trust},
        servers: 1,
        server: _server(connected: false, challenge: true),
      );
      expect(trust.target, GuideTargets.trust);
      expect(trust.kind, GuideKind.decide, reason: 'Accept is not focused');
      expect(trust.veiled, isTrue);
      final sudo = _step(
        {GuideTargets.sudo, GuideTargets.sudoCheck},
        servers: 1,
        server: _server(privileges: true),
      );
      expect(sudo.target, GuideTargets.sudo);
      expect(sudo.nextField, GuideTargets.sudoCheck);
      expect(
        _step(
          {GuideTargets.privileges},
          servers: 1,
          server: _server(privileges: true),
        ).target,
        GuideTargets.privileges,
      );
      expect(
        _step({}, servers: 1, server: _server(runnerReady: false)).id,
        'preparing',
      );
    });

    test('server page steps lead there from elsewhere', () {
      final offline = _server(connected: false);
      final fromClients = _step(
        {...nav},
        servers: 1,
        server: offline,
        destination: 1,
      );
      expect(fromClients.id, 'navigate');
      expect(fromClients.target, GuideTargets.destination(0));
      expect(fromClients.phase, GuidePhase.connection);
      final fromPage = _step(
        {...nav, GuideTargets.serverBack},
        servers: 1,
        server: offline,
      );
      expect(fromPage.id, 'serverBack');
      expect(fromPage.target, GuideTargets.serverBack);
      expect(
        _step(
          {...nav, GuideTargets.serverBack},
          servers: 1,
          server: _server(panelDetected: true),
        ).id,
        'serverBack',
      );
      expect(
        _step({...nav}, servers: 1, server: offline).kind,
        GuideKind.note,
        reason: 'no way to the overview in sight',
      );
    });

    test('a saved server that is closed is opened first', () {
      expect(
        _step({GuideTargets.firstServer}, servers: 1).target,
        GuideTargets.firstServer,
      );
    });
  });

  group('protocol', () {
    test('install, wait, sign in to the panel, add and save', () {
      final s = _server();
      expect(
        _step({GuideTargets.vless}, servers: 1, server: s).id,
        'installVless',
      );
      expect(
        _step(
          {GuideTargets.vless, GuideTargets.install},
          servers: 1,
          server: s,
        ).target,
        GuideTargets.install,
      );
      expect(
        _step(
          {GuideTargets.vless},
          servers: 1,
          server: _server(installing: true),
        ).kind,
        GuideKind.wait,
      );
      final ready = _server(panelDetected: true);
      expect(
        _step({GuideTargets.vless}, servers: 1, server: ready).id,
        'openVless',
      );
      expect(
        _step(
          {GuideTargets.panelLoginOpen, GuideTargets.inboundAdd},
          servers: 1,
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
        servers: 1,
        server: ready,
      );
      expect(user.target, GuideTargets.panelUser);
      expect(user.kind, GuideKind.field);
      expect(user.nextField, GuideTargets.panelPassword);
      final connect = _step(
        {GuideTargets.inboundAdd, ...panel},
        servers: 1,
        server: ready,
        focused: GuideTargets.panelConnect,
      );
      expect(connect.kind, GuideKind.tap);
      expect(connect.previousField, GuideTargets.panelPassword);
      expect(
        _step(
          {GuideTargets.inboundAdd, ...panel},
          servers: 1,
          server: _server(panelDetected: true, runnerBusy: true),
        ).kind,
        GuideKind.wait,
        reason: 'the fields are disabled while signing in',
      );
      expect(
        _step({GuideTargets.inboundAdd}, servers: 1, server: ready).target,
        GuideTargets.inboundAdd,
      );
      expect(
        _step(
          {GuideTargets.inboundAdd, GuideTargets.inboundSave},
          servers: 1,
          server: ready,
        ).target,
        GuideTargets.inboundSave,
      );
      expect(
        _step(
          {GuideTargets.inboundAdd},
          servers: 1,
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
          servers: 1,
          protocols: 1,
          publicationAvailable: true,
        ).destination,
        2,
      );
      expect(
        _step(
          {GuideTargets.profiles},
          destination: 2,
          servers: 1,
          protocols: 1,
          publicationAvailable: true,
        ).target,
        GuideTargets.profiles,
      );
      expect(
        _step(
          {GuideTargets.publicationAuthorize},
          destination: 2,
          servers: 1,
          protocols: 1,
          publicationAvailable: true,
        ).target,
        GuideTargets.publicationAuthorize,
      );
      expect(
        _step(
          {GuideTargets.publicationEnable},
          destination: 2,
          servers: 1,
          protocols: 1,
          publicationAvailable: true,
        ).target,
        GuideTargets.publicationEnable,
      );
    });

    test('a client from the form to the QR code', () {
      final clients = _step({...nav}, servers: 1, protocols: 1);
      expect(clients.destination, 1);
      expect(clients.target, GuideTargets.destination(1));
      expect(
        _step(
          {GuideTargets.addClient},
          destination: 1,
          servers: 1,
          protocols: 1,
        ).target,
        GuideTargets.addClient,
      );
      final name = _step(
        {GuideTargets.clientName, GuideTargets.clientSave},
        destination: 1,
        servers: 1,
        protocols: 1,
      );
      expect(name.target, GuideTargets.clientName);
      expect(name.nextField, GuideTargets.clientSave);
      expect(
        _step(
          {GuideTargets.firstClient},
          destination: 1,
          servers: 1,
          protocols: 1,
          clients: 1,
        ).target,
        GuideTargets.firstClient,
      );
      final card = _step(
        {GuideTargets.clientCard},
        destination: 1,
        servers: 1,
        protocols: 1,
        clients: 1,
      );
      expect(card.id, 'publishing');
      final qr = _step(
        {GuideTargets.clientCard, GuideTargets.qr},
        destination: 1,
        servers: 1,
        protocols: 1,
        clients: 1,
      );
      expect(qr.target, GuideTargets.qr);
      expect(qr.kind, GuideKind.done);
    });

    test('the publication row on Client profiles opens its setup', () {
      // Without the row the guide sent the user back and forth between the
      // menu and this page.
      expect(
        _step(
          {GuideTargets.settingsBack, GuideTargets.publicationSetup},
          destination: 2,
          servers: 1,
          protocols: 1,
          publicationAvailable: true,
        ).target,
        GuideTargets.publicationSetup,
      );
      final close = _step(
        {GuideTargets.publicationClose, ...nav},
        destination: 2,
        servers: 1,
        protocols: 1,
        publicationAvailable: true,
        publicationReady: true,
      );
      expect(close.id, 'publicationClose');
      expect(close.phase, GuidePhase.publication);
      expect(
        _step(
          {...nav},
          destination: 2,
          servers: 1,
          protocols: 1,
          publicationAvailable: true,
          publicationReady: true,
        ).phase,
        GuidePhase.client,
      );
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

  group('stages', () {
    test('a run started over walks through every stage again', () {
      // Everything exists already; the run began with these counts.
      final again = GuideProgress()
        ..base = (servers: 1, protocols: 1, clients: 1);
      final add = _step(
        {GuideTargets.addServer, GuideTargets.firstServer},
        servers: 1,
        protocols: 1,
        clients: 1,
        server: _server(),
        progress: again,
      );
      expect(add.id, 'addServer');
      expect(add.phase, GuidePhase.server);
      // One more server ends the stage.
      expect(
        _step(
          {},
          servers: 2,
          protocols: 1,
          clients: 1,
          server: _server(busy: true),
          progress: again,
        ).phase,
        GuidePhase.connection,
      );
    });

    test('a server stage started over on an open server leads to the list', () {
      final again = GuideProgress()
        ..base = (servers: 1, protocols: 0, clients: 0);
      final back = _step(
        {...nav, GuideTargets.serverListBack},
        servers: 1,
        server: _server(),
        progress: again,
      );
      expect(back.id, 'serverListBack');
      expect(back.target, GuideTargets.serverListBack);
    });

    test('the stage cursor skips the earlier stages', () {
      final atClient = GuideProgress()
        ..base = _empty
        ..stage = GuidePhase.client;
      final step = _step({...nav}, progress: atClient);
      expect(step.phase, GuidePhase.client);
      expect(step.destination, 1);
    });

    test('a later stage needs the open server and leads back to it', () {
      final atProtocol = GuideProgress()
        ..base = _empty
        ..stage = GuidePhase.protocol;
      final open = _step(
        {GuideTargets.firstServer},
        servers: 1,
        progress: atProtocol,
      );
      expect(open.id, 'openServer');
      expect(open.phase, GuidePhase.protocol);
    });
  });

  group('inbound form', () {
    final ready = _server(panelDetected: true);
    const form = {
      GuideTargets.inboundTarget,
      GuideTargets.realityFind,
      GuideTargets.inboundSave,
    };

    test('an empty REALITY target points at the search', () {
      final find = _step(
        form,
        servers: 1,
        server: ready,
        filled: (id) => id == GuideTargets.inboundTarget ? false : null,
      );
      expect(find.id, 'inboundFind');
      expect(find.target, GuideTargets.realityFind);
      expect(find.reachable, {GuideTargets.inboundTarget});
    });

    test('typing in the field follows it; a filled target goes to Save', () {
      final typing = _step(
        form,
        servers: 1,
        server: ready,
        focused: GuideTargets.inboundTarget,
        filled: (_) => false,
      );
      expect(typing.target, GuideTargets.inboundTarget);
      expect(typing.kind, GuideKind.field);
      expect(typing.nextField, GuideTargets.inboundSave);
      // Find stays usable while the field holds focus.
      expect(typing.reachable, {GuideTargets.realityFind});
      final save = _step(form, servers: 1, server: ready, filled: (_) => true);
      expect(save.target, GuideTargets.inboundSave);
      expect(save.kind, GuideKind.tap);
      // TLS has no target field.
      expect(
        _step({GuideTargets.inboundSave}, servers: 1, server: ready).target,
        GuideTargets.inboundSave,
      );
    });

    test('the search: start, wait, use the best site', () {
      // The How to search dialog hides the page under it.
      final how = _step(
        {GuideTargets.realityHow, GuideTargets.realityHowStart},
        servers: 1,
        server: ready,
      );
      expect(how.id, 'realityHow');
      expect(how.target, GuideTargets.realityHowStart);
      expect(how.reachable, {GuideTargets.realityHow});
      expect(how.veiled, isTrue);
      expect(
        _step(
          {GuideTargets.realitySearch, GuideTargets.realityStart},
          servers: 1,
          server: ready,
        ).target,
        GuideTargets.realityStart,
      );
      final searching = _step(
        {
          GuideTargets.realitySearch,
          GuideTargets.realityStop,
          GuideTargets.realityUse,
        },
        servers: 1,
        server: ready,
      );
      expect(searching.id, 'realitySearching');
      expect(searching.kind, GuideKind.wait);
      expect(
        _step({GuideTargets.realitySearch}, servers: 1, server: ready).kind,
        GuideKind.wait,
      );
      expect(
        _step(
          {
            GuideTargets.realitySearch,
            GuideTargets.realityStart,
            GuideTargets.realityUse,
          },
          servers: 1,
          server: ready,
        ).target,
        GuideTargets.realityUse,
      );
    });
  });

  group('controller', () {
    Map<String, Object?> saved(_Settings settings) =>
        jsonDecode(settings.values[OnboardingController.settingKey]!)
            as Map<String, Object?>;

    test(
      'pause, resume, skip a stage and finish keep the local mark',
      () async {
        final settings = _Settings();
        final c = OnboardingController(settings: settings);
        addTearDown(c.dispose);
        await c.offerOnFirstLaunch(empty: true);
        expect(c.phase, OnboardingPhase.invite);
        await c.start();
        expect(c.phase, OnboardingPhase.tour);
        c.reached(GuidePhase.account, _empty);
        const phases = [
          GuidePhase.account,
          GuidePhase.server,
          GuidePhase.connection,
          GuidePhase.protocol,
          GuidePhase.client,
        ];
        c.skipStage(GuidePhase.account, phases);
        expect(c.progress.stage, GuidePhase.server);
        c.skipStage(GuidePhase.protocol, phases);
        expect(c.progress.stage, GuidePhase.client, reason: 'publication off');
        c.pause();
        expect(c.phase, OnboardingPhase.paused);
        c.resume();
        expect(c.phase, OnboardingPhase.tour);
        await Future<void>.delayed(Duration.zero);
        expect(saved(settings), {
          'outcome': 'running',
          'stage': 'client',
          'base': [0, 0, 0],
        });
        // Skipping the last stage finishes the guide.
        c.skipStage(GuidePhase.client, phases);
        expect(c.phase, OnboardingPhase.hidden);
        await Future<void>.delayed(Duration.zero);
        expect(saved(settings)['outcome'], 'done');
        // A finished guide starts over.
        await c.start();
        expect(c.progress.stage, isNull);
        expect(c.progress.base, isNull);
      },
    );

    test('a closed guide continues from its stage', () async {
      final settings = _Settings();
      final c = OnboardingController(settings: settings);
      addTearDown(c.dispose);
      await c.start();
      c.reached(GuidePhase.protocol, (servers: 1, protocols: 0, clients: 0));
      c.close();
      await Future<void>.delayed(Duration.zero);
      expect(saved(settings)['outcome'], 'closed');
      final next = OnboardingController(settings: settings);
      addTearDown(next.dispose);
      await next.offerOnFirstLaunch(empty: false);
      expect(next.phase, OnboardingPhase.hidden, reason: 'closed: not offered');
      await next.start();
      expect(next.progress.stage, GuidePhase.protocol);
      expect(next.progress.base, (servers: 1, protocols: 0, clients: 0));
    });

    test('the counts a run began with are read once loaded and only go '
        'down', () async {
      final settings = _Settings();
      final c = OnboardingController(settings: settings);
      addTearDown(c.dispose);
      await c.start();
      // Still loading: the stage is kept, the counts are not.
      c.reached(GuidePhase.server, null);
      expect(c.progress.stage, GuidePhase.server);
      expect(c.progress.base, isNull);
      c.reached(GuidePhase.server, (servers: 2, protocols: 3, clients: 4));
      expect(c.progress.base, (servers: 2, protocols: 3, clients: 4));
      // Added ones do not raise them.
      c.reached(GuidePhase.server, (servers: 3, protocols: 4, clients: 5));
      expect(c.progress.base, (servers: 2, protocols: 3, clients: 4));
      // Deleted ones lower them, so the next one added counts.
      c.reached(GuidePhase.server, (servers: 0, protocols: 3, clients: 1));
      expect(c.progress.base, (servers: 0, protocols: 3, clients: 1));
      await Future<void>.delayed(Duration.zero);
      expect(saved(settings)['base'], [0, 3, 1]);
    });

    test('a guide the app closed under comes back paused', () async {
      final settings = _Settings();
      final c = OnboardingController(settings: settings);
      await c.start();
      c.reached(GuidePhase.server, _empty);
      await Future<void>.delayed(Duration.zero);
      c.dispose();
      final next = OnboardingController(settings: settings);
      addTearDown(next.dispose);
      await next.offerOnFirstLaunch(empty: false);
      expect(next.phase, OnboardingPhase.paused);
      expect(next.progress.stage, GuidePhase.server);
      await next.start();
      expect(next.phase, OnboardingPhase.tour);
    });

    test('an earlier version\'s mark counts as a finished guide', () async {
      final settings = _Settings()
        ..values[OnboardingController.settingKey] = 'skipped';
      final c = OnboardingController(settings: settings);
      addTearDown(c.dispose);
      await c.offerOnFirstLaunch(empty: true);
      expect(c.phase, OnboardingPhase.hidden);
      await c.start();
      expect(c.progress.stage, isNull);
    });

    test('progress shared with a new shell keeps a running guide', () async {
      final progress = GuideProgress();
      final first = OnboardingController(progress: progress);
      await first.start();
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
      expect(saved(settings), {'outcome': 'existing'});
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
