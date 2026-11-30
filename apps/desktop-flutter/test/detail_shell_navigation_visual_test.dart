import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/desktop_window_frame.dart';
import 'package:webhtv_pc/ui/shell_navigation.dart';
import 'package:webhtv_pc/ui/startup_arguments.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/wallpaper_backdrop.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'site_picker_origin_visual_test.dart'
    show StationFixture, loadStationFonts;
import 'support/test_fonts.dart';
import 'support/widget_settle.dart';

const flowEvidence = '../../.local/detail-dock-evidence/flow';
final flowVod = Vod(
  vodId: 'detail-dock-local',
  vodName: '山海之间',
  vodContent: '一段关于旅途、相遇与归来的故事。本地确定性详情数据，不访问外部内容服务。',
  vodYear: '2026',
  vodArea: '中国大陆',
  vodActor: '林一 / 陈青',
  vodDirector: '周远',
  vodPlayFrom: '本地线路',
  vodPlayUrl:
      r'第1集$http://127.0.0.1:1/local-1.mp4#第2集$http://127.0.0.1:1/local-2.mp4',
);

TmdbService flowPersonService() => TmdbService(
  config: () => const TmdbConfig(apiKey: 'fixture-key'),
  client: MockClient(
    (_) async => http.Response(
      jsonEncode({
        'id': 7,
        'name': '林一',
        'biography': '本地人物资料。演员与创作者，关注人与自然的关系。以细腻而真诚的表演记录旅途中的相逢。',
        'birthday': '1988-06-12',
        'place_of_birth': '中国',
        'known_for_department': 'Acting',
        'combined_credits': {
          'cast': [
            for (var i = 0; i < 6; i++)
              {
                'id': 20 + i,
                'media_type': 'movie',
                'title': ['山海之间', '远方来信', '春日旅程', '晚风', '回家路上', '最后一站'][i],
                'release_date': '202${5 - i}-05-01',
                'character': '主角',
              },
          ],
          'crew': [],
        },
        'images': {'profiles': []},
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    ),
  ),
);

Future<GlobalKey> mountFlowRoot(
  WidgetTester tester,
  AppState state, {
  Brightness brightness = Brightness.dark,
  Size size = const Size(1280, 800),
  bool nonFirst = false,
  ValueNotifier<Brightness>? theme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('window_manager'),
    (call) async => switch (call.method) {
      'isFullScreen' || 'isMaximized' => false,
      _ => null,
    },
  );
  final boundary = GlobalKey();
  final root = AppShell(state: state, startup: const StartupArguments());
  Widget buildApp(Brightness value) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(value),
    builder: (context, child) => RepaintBoundary(
      key: boundary,
      child: WallpaperBackdrop(
        url: state.config?.wallpaper,
        builder: (context, _) =>
            DesktopWindowFrame(child: ShellNavigationHost(child: child!)),
      ),
    ),
    initialRoute: nonFirst ? '/shell' : '/',
    onGenerateInitialRoutes: nonFirst
        ? (_) => [
            MaterialPageRoute<void>(
              settings: const RouteSettings(name: '/startup-history'),
              builder: (_) => const Material(child: Text('Startup history')),
            ),
            MaterialPageRoute<void>(
              settings: const RouteSettings(name: '/shell'),
              builder: (_) => root,
            ),
          ]
        : null,
    onGenerateRoute: nonFirst
        ? (_) => MaterialPageRoute<void>(builder: (_) => root)
        : null,
    home: nonFirst ? null : root,
  );
  await tester.pumpWidget(
    theme == null
        ? buildApp(brightness)
        : ValueListenableBuilder<Brightness>(
            valueListenable: theme,
            builder: (_, value, _) => buildApp(value),
          ),
  );
  await settle(tester);
  return boundary;
}

Future<void> captureFlow(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) async {
  await tester.runAsync(() async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await render.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final file = File('$flowEvidence/$name.png');
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await file.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
      await File('$flowEvidence/$name.txt').writeAsString(
        'Actual AppShell + native pushed route; ${tester.view.physicalSize}; DPR=1; textScale=1.\n'
        '${describeFixtureFonts()}\n'
        'Deterministic seeded source detail / MockClient TMDB person JSON; no external imagery.\n'
        'Flutter widget-test software raster capture, not native GPU evidence.\n',
      );
    } finally {
      image.dispose();
    }
  });
}

void main() {
  final phase = Platform.environment['DETAIL_DOCK_CAPTURE_PHASE'];
  if (phase != null && phase != 'after') {
    throw StateError(
      'Before images are immutable pre-adapter evidence; only after capture is allowed.',
    );
  }
  setUpAll(loadStationFonts);
  for (final brightness in Brightness.values) {
    for (final page in ['source', 'person']) {
      testWidgets('actual detail capture $page ${brightness.name}', (
        tester,
      ) async {
        final fixture = (await tester.runAsync(StationFixture.create))!;
        addTearDown(fixture.dispose);
        final boundary = await mountFlowRoot(
          tester,
          fixture.state,
          brightness: brightness,
        );
        final shellElement = tester.element(find.byType(AppShell));
        final navigator = Navigator.of(shellElement);
        navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => page == 'source'
                ? DetailPage(state: fixture.state, vod: flowVod)
                : TmdbPersonPage(
                    service: flowPersonService(),
                    person: const TmdbPerson(personId: 7, name: '林一'),
                  ),
          ),
        );
        await settle(tester);
        if (page == 'source') {
          fixture.state.seedDetailForTest(vod: flowVod);
          await settle(tester);
          expect(find.byType(DetailPage), findsOneWidget);
          expect(find.text('山海之间'), findsWidgets);
        } else {
          expect(find.byType(TmdbPersonPage), findsOneWidget);
          expect(find.textContaining('本地人物资料'), findsOneWidget);
        }
        expect(find.byType(AppBar), findsOneWidget);
        expect(find.byType(ShellHeader), findsNothing);
        expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (phase != null) {
          final dock = find.byKey(const ValueKey('shell-dock'));
          expect(dock, findsOneWidget);
          if (brightness == Brightness.dark) {
            FocusManager.instance.primaryFocus?.unfocus();
            await tester.pump(const Duration(seconds: 3));
            await tester.pump(const Duration(milliseconds: 300));
            expect(
              tester
                  .widget<FadeTransition>(
                    find
                        .ancestor(
                          of: dock,
                          matching: find.byType(FadeTransition),
                        )
                        .first,
                  )
                  .opacity
                  .value,
              0,
            );
            await captureFlow(
              tester,
              boundary,
              'after-$page-dark-hidden-1280x800',
            );
          }
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: const Offset(10, 300));
          await mouse.moveTo(const Offset(640, 799));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            tester
                .widget<FadeTransition>(
                  find
                      .ancestor(of: dock, matching: find.byType(FadeTransition))
                      .first,
                )
                .opacity
                .value,
            1,
          );
          await captureFlow(
            tester,
            boundary,
            '$phase-$page-${brightness.name}-1280x800',
          );
          await mouse.removePointer();
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    }
  }
  testWidgets(
    'compact actual source retains native header and full-height scrolling',
    (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      final boundary = await mountFlowRoot(
        tester,
        fixture.state,
        size: const Size(1024, 640),
      );
      Navigator.of(tester.element(find.byType(AppShell))).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(state: fixture.state, vod: flowVod),
        ),
      );
      await settle(tester);
      fixture.state.seedDetailForTest(vod: flowVod);
      await settle(tester);
      expect(tester.getRect(find.byType(DetailPage)).bottom, 640);
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byType(ShellHeader), findsNothing);
      final scroll = find
          .descendant(
            of: find.byType(DetailPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(scroll, const Offset(0, -4000));
      await settle(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 300));
      await mouse.moveTo(const Offset(512, 639));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('shell-dock')), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (phase == 'after') {
        await captureFlow(
          tester,
          boundary,
          'after-source-dark-compact-tail-1024x640',
        );
      }
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
