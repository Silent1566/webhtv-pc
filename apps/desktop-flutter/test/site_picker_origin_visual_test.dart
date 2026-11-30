import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/spider_router.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';
import 'support/widget_settle.dart';

const stationViewport = Size(1280, 900);
const stationBarrier = Color(0x310A1820);
final stationButton = find.widgetWithText(TextButton, '站点：甲[影视]');
final stationDialog = find.byType(SitePickerDialog);

class StationFixture {
  StationFixture(this.temp, this.state);

  final Directory temp;
  final StationFixtureState state;
  final boundary = GlobalKey();

  static Future<StationFixture> create({
    bool empty = false,
    bool bridge = false,
  }) async {
    final temp = await Directory.systemTemp.createTemp('station-origin-');
    final paths = AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/config',
        'data': '${temp.path}/data',
        'cache': '${temp.path}/cache',
        'state': '${temp.path}/state',
      },
    );
    final state = StationFixtureState(paths: paths);
    await state.bootstrap();
    await File('${paths.configDir}/usage-boundary-accepted')
        .writeAsString('station-origin fixture');
    if (!empty) {
      final id = state.database!.saveConfig(
        name: '本地演示',
        origin: 'https://fixture.test/stations.json',
        json: {
          'sites': [
            {
              'key': 'alpha',
              'name': '甲[影视]',
              'type': 0,
              'api': 'https://fixture.test/alpha',
              'searchable': 1,
            },
            {
              'key': 'beta',
              'name': '乙[动画]',
              'type': 0,
              'api': 'https://fixture.test/beta',
              'searchable': 1,
            },
            for (var i = 2; i < 18; i++)
              {
                'key': 'station-$i',
                'name': '本地站点 $i[影视]',
                'type': 0,
                'api': 'https://fixture.test/station-$i',
                'searchable': 1,
              },
          ],
        },
        siteCount: 18,
        makeActive: false,
        sourceKey: bridge ? 'bridge|fixture-device|vod' : '',
        bridgeDevice: bridge ? 'fixture-device' : '',
        bridgeInterfaceKey: bridge ? 'vod' : '',
      );
      expect(await state.activateConfigRecord(id), isTrue);
    }
    return StationFixture(temp, state);
  }

  Future<void> mount(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    Size size = stationViewport,
    bool nested = false,
    double textScale = 1,
    bool reducedMotion = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(brightness);
    final shell = AppShell(state: state, startup: const StartupArguments());
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: nested ? buildAppTheme(Brightness.dark) : theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: reducedMotion,
            ),
            child: child!,
          ),
          home: nested
              ? Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => Theme(
                      data: theme,
                      child: DialogTheme(
                        data: theme.dialogTheme.copyWith(
                          barrierColor: stationBarrier,
                        ),
                        child: shell,
                      ),
                    ),
                  ),
                )
              : shell,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> dispose() async {
    state.dispose();
    await temp.delete(recursive: true);
  }

  Future<void> capture(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        final file = File('../../.local/atrium-evidence/station/$name.png');
        await file.parent.create(recursive: true);
        await file.create(exclusive: true);
        await file.writeAsBytes(Uint8List.sublistView(bytes));
      } finally {
        image.dispose();
      }
    });
  }
}

class StationFixtureState extends AppState {
  StationFixtureState({required super.paths})
    : super(
        log: MemoryOnlyLogService(),
        httpClient: MockClient((_) async => http.Response('{"list":[]}', 200)),
      );

  bool betaUnavailable = false;
  Completer<void>? homeGate;

  @override
  List<SiteListItem> get siteItems => [
    for (final item in super.siteItems)
      if (betaUnavailable && item.site.key == 'beta')
        SiteListItem(
          site: item.site,
          availability: const SiteAvailability(
            available: false,
            runtimeName: 'fixture',
            reason: '运行时未安装',
          ),
        )
      else
        item,
  ];

  @override
  bool get externalMetaEnabled => false;
  @override
  Future<void> loadHome(Site site) async => homeGate?.future;
  @override
  Future<void> startupConfigRefresh() async {}
  @override
  Future<void> maybeAutoCheckForUpdates() async {}
}

Future<void> loadStationFonts() async {
  expectFontsAvailableOrSkip();
  await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
  final cjk = ByteData.sublistView(
    await firstExisting(cjkFontCandidates())!.readAsBytes(),
  );
  // The test engine does not resolve the desktop system fallback chain.
  await (FontLoader('Roboto')..addFont(Future.value(cjk))).load();
}

void main() {
  final phase = Platform.environment['ATRIUM_STATION_CAPTURE_PHASE'];
  setUpAll(loadStationFonts);

  for (final brightness in Brightness.values) {
    testWidgets('compact station render ${brightness.name}', (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      await fixture.mount(
        tester,
        brightness: brightness,
        size: const Size(600, 420),
        textScale: 1.4,
      );
      await tester.tap(stationButton);
      await settle(tester);
      expect(tester.takeException(), isNull);
      if (phase == 'after') {
        await fixture.capture(tester, '${brightness.name}-compact-after');
      }
    });

    testWidgets('actual shell station render ${brightness.name}', (
      tester,
    ) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      await fixture.mount(tester, brightness: brightness);
      expect(stationButton, findsOneWidget);
      if (phase != null) {
        expect(phase, anyOf('before', 'after'));
        await fixture.capture(tester, '${brightness.name}-shell-$phase');
      }
      await tester.tap(stationButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      if (phase != null) {
        await fixture.capture(tester, '${brightness.name}-enter80-$phase');
      }
      await settle(tester);
      expect(stationDialog, findsOneWidget);
      expect(
        tester.widget<SitePickerDialog>(stationDialog).selectedKey,
        'alpha',
      );
      expect(tester.takeException(), isNull);
      if (phase != null) {
        await fixture.capture(tester, '${brightness.name}-dialog-$phase');
      }
    });
  }
}
