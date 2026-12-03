import 'dart:io';
import 'dart:ui' as ui;
import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:tunhub/l10n/app_localizations.dart';
import 'package:tunhub/network/network_controller.dart';
import 'package:tunhub/network/sample_inventory_reader.dart';
import 'package:tunhub/vpn/inbounds_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [390.0, 1200.0]) {
    testWidgets('inbound choices preserve manual IP and draft at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final network = NetworkController(reader: const SampleInventoryReader());
      addTearDown(network.dispose);
      final evidence = Platform.environment['TUNHUB_UI_EVIDENCE'];
      if (evidence != null) {
        await tester.runAsync(() async {
          for (final font in [
            ('Roboto', '/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf'),
            (
              'MaterialIcons',
              '/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
            ),
          ]) {
            await (FontLoader(font.$1)..addFont(
                  File(font.$2).readAsBytes().then(ByteData.sublistView),
                ))
                .load();
          }
        });
      }
      final boundary = GlobalKey();
      Future<void> capture(String name) async {
        if (evidence == null) return;
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(evidence).create(recursive: true);
          await File(
            '$evidence/inbound-$name-${width.toInt()}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      final baseTheme = AppTheme.create(Brightness.dark);
      final theme = evidence == null
          ? baseTheme
          : baseTheme.copyWith(
              textTheme: baseTheme.textTheme.apply(fontFamily: 'Roboto'),
              inputDecorationTheme: baseTheme.inputDecorationTheme.copyWith(
                labelStyle: baseTheme.inputDecorationTheme.labelStyle?.copyWith(
                  fontFamily: 'Roboto',
                ),
              ),
              filledButtonTheme: FilledButtonThemeData(
                style: baseTheme.filledButtonTheme.style!.copyWith(
                  textStyle: WidgetStatePropertyAll(
                    baseTheme.textTheme.labelLarge!.copyWith(
                      fontFamily: 'Roboto',
                    ),
                  ),
                ),
              ),
              textButtonTheme: TextButtonThemeData(
                style: baseTheme.textButtonTheme.style!.copyWith(
                  textStyle: WidgetStatePropertyAll(
                    baseTheme.textTheme.labelLarge!.copyWith(
                      fontFamily: 'Roboto',
                    ),
                  ),
                ),
              ),
              outlinedButtonTheme: OutlinedButtonThemeData(
                style: baseTheme.outlinedButtonTheme.style!.copyWith(
                  textStyle: WidgetStatePropertyAll(
                    baseTheme.textTheme.labelLarge!.copyWith(
                      fontFamily: 'Roboto',
                    ),
                  ),
                ),
              ),
              listTileTheme: baseTheme.listTileTheme.copyWith(
                titleTextStyle: baseTheme.listTileTheme.titleTextStyle!
                    .copyWith(fontFamily: 'Roboto'),
                subtitleTextStyle: baseTheme.listTileTheme.subtitleTextStyle!
                    .copyWith(fontFamily: 'Roboto'),
              ),
            );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              RepaintBoundary(key: boundary, child: child!),
          home: Scaffold(
            body: InboundForm(
              serverId: 'fixture',
              network: network,
              motion: MotionPreference.off,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final name = find.byKey(const ValueKey('vpn-inbound-name'));
      final listen = find.byKey(const ValueKey('vpn-inbound-listen'));
      await tester.enterText(name, 'Personal connection');
      await tester.enterText(listen, '2001:db8::99');
      // Inventory arriving after the form opens must not replace manual input.
      await tester.runAsync(network.load);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(listen).controller!.text, '2001:db8::99');
      expect(find.text('Clear selection'), findsNothing);
      expect(
        find.byKey(const ValueKey('inbound-connection-address')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('vpn-inbound-endpoint')), findsNothing);
      expect(
        find.byKey(const ValueKey('vpn-inbound-externalPort')),
        findsNothing,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('transport-xhttp')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transport-xhttp')));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await capture('transport');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('transport-xhttp')), findsOneWidget);
      expect(tester.widget<TextField>(listen).controller!.text, '2001:db8::99');
      await tester.ensureVisible(find.byKey(const ValueKey('transport-xhttp')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('transport-xhttp')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('XHTTP').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('security-reality')), findsOneWidget);
      expect(
        tester.widget<TextField>(name).controller!.text,
        'Personal connection',
      );
      expect(tester.widget<TextField>(listen).controller!.text, '2001:db8::99');
      await capture('form');
      await tester.tap(find.byKey(const ValueKey('pick-listener')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('address-options-listener')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(listen).controller!.text, '2001:db8::99');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a new inbound takes 443 or 8443, whichever is free there', (
    tester,
  ) async {
    final network = NetworkController(reader: const SampleInventoryReader());
    addTearDown(network.dispose);
    late AppLocalizations l;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            l = AppLocalizations.of(context);
            return Scaffold(
              body: InboundForm(
                serverId: 'server-1',
                network: network,
                motion: MotionPreference.off,
                heldPorts: const [
                  (address: '0.0.0.0', port: 443),
                  (address: '203.0.113.5', port: 8443),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final port = find.byKey(const ValueKey('vpn-inbound-port'));
    final listen = find.byKey(const ValueKey('vpn-inbound-listen'));
    String text() => tester.widget<TextField>(port).controller!.text;
    // Both preferred ports are taken on the wildcard: the person chooses.
    expect(text(), '');
    expect(find.text(l.vpnPreferredPortsBusy), findsOneWidget);
    await tester.enterText(listen, '2001:db8::5');
    await tester.pumpAndSettle();
    expect(text(), '443');
    expect(find.text(l.vpnPreferredPortsBusy), findsNothing);
    await tester.enterText(listen, '203.0.113.6');
    await tester.pumpAndSettle();
    expect(text(), '8443');
    expect(find.text(l.vpnPortTaken), findsNothing);
    // A typed port stays when the address changes and shows if it is taken.
    await tester.enterText(port, '443');
    await tester.pumpAndSettle();
    expect(find.text(l.vpnPortTaken), findsOneWidget);
    await tester.enterText(listen, '2001:db8::5');
    await tester.pumpAndSettle();
    expect(text(), '443');
    expect(find.text(l.vpnPortTaken), findsNothing);
  });

  testWidgets('a new inbound listens on the first public IPv4', (tester) async {
    final network = NetworkController(reader: const SampleInventoryReader());
    addTearDown(network.dispose);
    Future<TextEditingController> open({VlessInbound? inbound}) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: InboundForm(
              key: UniqueKey(),
              serverId: 'sample-vps',
              network: network,
              motion: MotionPreference.off,
              inbound: inbound,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester
          .widget<TextField>(find.byKey(const ValueKey('vpn-inbound-listen')))
          .controller!;
    }

    // 0.0.0.0 only until the inventory names the server's public IPv4.
    final listen = await open();
    expect(listen.text, '0.0.0.0');
    await tester.runAsync(network.load);
    await tester.pumpAndSettle();
    expect(listen.text, '93.184.215.14');
    // The person's choice is kept when the inventory refreshes.
    await tester.enterText(
      find.byKey(const ValueKey('vpn-inbound-listen')),
      '0.0.0.0',
    );
    network.accept(network.inventory!);
    await tester.pumpAndSettle();
    expect(listen.text, '0.0.0.0');
    expect((await open()).text, '93.184.215.14');
    // A saved inbound keeps its own address.
    final saved = VlessInbound(
      serverId: 'sample-vps',
      spec: {
        ...VlessInbound.defaults(),
        'endpoint': 'vpn.example',
        'target': 'example.com:443',
        'sni': 'example.com',
      },
    );
    expect((await open(inbound: saved)).text, '0.0.0.0');
  });

  testWidgets('an existing inbound keeps its port', (tester) async {
    final network = NetworkController(reader: const SampleInventoryReader());
    addTearDown(network.dispose);
    final spec = {
      ...VlessInbound.defaults(),
      'port': 2053,
      'endpoint': 'vpn.example',
      'externalPort': 2053,
      'target': 'example.com:443',
      'sni': 'example.com',
    };
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: InboundForm(
            serverId: 'server-1',
            network: network,
            motion: MotionPreference.off,
            inbound: VlessInbound(serverId: 'server-1', spec: spec),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('vpn-inbound-listen')),
      '203.0.113.6',
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('vpn-inbound-port')))
          .controller!
          .text,
      '2053',
    );
  });

  testWidgets(
    'saving inbound derives endpoint and externalPort automatically',
    (tester) async {
      final network = NetworkController(reader: const SampleInventoryReader());
      addTearDown(network.dispose);
      VlessInbound? saved;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  saved = await showDialog<VlessInbound>(
                    context: context,
                    builder: (context) => InboundForm(
                      serverId: 'server-1',
                      network: network,
                      motion: MotionPreference.off,
                      defaultEndpoint: '198.51.100.10',
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('inbound-connection-address')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('vpn-inbound-endpoint')), findsNothing);
      expect(
        find.byKey(const ValueKey('vpn-inbound-externalPort')),
        findsNothing,
      );

      final portField = find.byKey(const ValueKey('vpn-inbound-port'));
      await tester.enterText(portField, '8443');
      final listenField = find.byKey(const ValueKey('vpn-inbound-listen'));
      await tester.enterText(listenField, '203.0.113.5');
      final targetField = find.byKey(const ValueKey('vpn-inbound-target'));
      await tester.enterText(targetField, 'example.com:443');
      final sniField = find.byKey(const ValueKey('vpn-inbound-sni'));
      await tester.enterText(sniField, 'example.com');

      final saveButton = find.byKey(const ValueKey('vpn-inbound-save'));
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.spec['port'], 8443);
      expect(saved!.spec['externalPort'], 8443);
      expect(saved!.spec['listen'], '203.0.113.5');
      expect(saved!.spec['endpoint'], '203.0.113.5');
    },
  );

  testWidgets(
    'saving inbound with wildcard listen falls back to defaultEndpoint',
    (tester) async {
      final network = NetworkController(reader: const SampleInventoryReader());
      addTearDown(network.dispose);
      VlessInbound? saved;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  saved = await showDialog<VlessInbound>(
                    context: context,
                    builder: (context) => InboundForm(
                      serverId: 'server-1',
                      network: network,
                      motion: MotionPreference.off,
                      defaultEndpoint: '198.51.100.10',
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final portField = find.byKey(const ValueKey('vpn-inbound-port'));
      await tester.enterText(portField, '443');
      final listenField = find.byKey(const ValueKey('vpn-inbound-listen'));
      await tester.enterText(listenField, '0.0.0.0');
      final targetField = find.byKey(const ValueKey('vpn-inbound-target'));
      await tester.enterText(targetField, 'example.com:443');
      final sniField = find.byKey(const ValueKey('vpn-inbound-sni'));
      await tester.enterText(sniField, 'example.com');

      final saveButton = find.byKey(const ValueKey('vpn-inbound-save'));
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.spec['port'], 443);
      expect(saved!.spec['externalPort'], 443);
      expect(saved!.spec['listen'], '0.0.0.0');
      expect(saved!.spec['endpoint'], '198.51.100.10');
    },
  );
}
