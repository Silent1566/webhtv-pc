import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/media_spec_badges.dart';
import 'package:webhtv_pc/ui/source_swap_sheet.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/detail_test_seams.dart';
import 'support/test_fonts.dart';

void main() {
  late Directory dir;
  late AppState state;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('webhtv-media-spec-detail-');
    state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${dir.path}/config',
          'data': '${dir.path}/data',
          'cache': '${dir.path}/cache',
          'state': '${dir.path}/logs',
        },
      ),
      log: MemoryOnlyLogService(),
    );
    await bootstrapWithoutExternalMeta(state);
  });

  tearDown(() async {
    state.dispose();
    await dir.delete(recursive: true);
  });

  Vod fixture({
    String title = '测试节目',
    String? remarks,
    String line = '线路一',
    String? episodes,
  }) => Vod(
    vodId: 'media-spec',
    vodName: title,
    vodRemarks: remarks,
    vodPlayFrom: line,
    vodPlayUrl: episodes ?? r'第1集$https://play.test/video.mkv',
  );

  Future<void> pump(
    WidgetTester tester,
    Vod vod, {
    String flag = '',
    String episode = '',
    Size size = const Size(1200, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    state.seedDetailForTest(vod: vod);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('media-spec-capture'),
        child: MaterialApp(
          theme: ThemeData(fontFamily: 'FixtureCJK'),
          home: DetailPage(
            state: state,
            vod: vod,
            historyFlag: flag,
            historyEpisodeId: episode,
          ),
        ),
      ),
    );
    await tester.pump();
    state.seedDetailForTest(vod: vod);
    await tester.pumpAndSettle();
    await tester.drag(
      find.byType(CustomScrollView).first,
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
  }

  List<String> labels(WidgetTester tester) => tester
      .widget<MediaSpecBadges>(find.byType(MediaSpecBadges))
      .source
      .map((badge) => badge.label)
      .toList();

  testWidgets(
    'selected source labels are explicitly unverified, never measured',
    (tester) async {
      await pump(
        tester,
        fixture(
          line: '线路一 1080p',
          episodes:
              r'第1集 HDR10$https://play.test/episode.HEVC.FLAC.mkv?title=8K',
          remarks: '720p',
        ),
      );
      expect(find.text('来源标注'), findsOneWidget);
      expect(labels(tester), containsAll(['1080p', 'HDR10', 'HEVC', 'FLAC']));
      expect(labels(tester), isNot(contains('720p')));
      expect(labels(tester), isNot(contains('8K')));
      expect(
        tester.widget<MediaSpecBadges>(find.byType(MediaSpecBadges)).measured,
        isEmpty,
      );
    },
  );

  testWidgets(
    'unknown source and URL host query claims leave no badge section',
    (tester) async {
      await pump(
        tester,
        fixture(
          remarks: '高清 完结',
          episodes: r'第1集$https://HDR10.test/4K/video.mkv?codec=HEVC',
        ),
      );
      expect(find.byType(MediaSpecBadges), findsNothing);
      expect(find.text('来源标注'), findsNothing);
    },
  );

  testWidgets('empty source metadata leaves no badge section', (tester) async {
    await pump(tester, Vod(vodId: 'empty', vodName: '空详情'));
    expect(find.byType(MediaSpecBadges), findsNothing);
  });

  testWidgets(
    'raw source title supplies fallback specs after specific labels and remarks',
    (tester) async {
      await pump(tester, fixture(title: '测试节目 4K HDR'));
      expect(labels(tester), ['4K', 'HDR']);
      state.seedDetailForTest(
        vod: fixture(
          title: '测试节目 4K HDR',
          remarks: '720p',
          episodes: r'第1集 HDR10$https://play.test/video.mkv',
        ),
      );
      await tester.pumpAndSettle();
      expect(labels(tester), ['720p', 'HDR10']);
    },
  );

  testWidgets(
    'external selected line cannot inherit original source title or remarks',
    (tester) async {
      await pump(tester, fixture(title: '测试节目 4K HDR', remarks: 'FLAC'));
      expect(labels(tester), containsAll(['4K', 'HDR', 'FLAC']));
      await tester.tap(find.byKey(const ValueKey('tmdb-line-swap')));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('source-swap-sheet'));
      expect(sheet, findsOneWidget);
      Navigator.of(tester.element(sheet)).pop(<SwapRow>[
        SwapRow(
          candidate: const SwapCandidate(
            siteKey: 'external',
            siteName: '外部源',
            vodId: 'external-vod',
            vodName: '其他节目 8K',
          ),
          stage: SwapStage.ready,
          selected: true,
          lines: [
            VodPlayLine(
              flag: '外部线路',
              episodes: [
                VodEpisode(name: '第1集', url: 'https://play.test/ext1.mkv'),
                VodEpisode(name: '第2集', url: 'https://play.test/ext2.mkv'),
              ],
            ),
          ],
        ),
      ]);
      await tester.pumpAndSettle();
      final selector = tester.widget<TmdbLineSelector>(
        find.byType(TmdbLineSelector),
      );
      expect(selector.selectedFlag, contains('外部线路'));
      expect(find.byType(MediaSpecBadges), findsNothing);
    },
  );

  testWidgets('source remarks provide fallback specs', (tester) async {
    await pump(tester, fixture(remarks: '1080p AAC'));
    expect(labels(tester), containsAll(['1080p', 'AAC']));
  });

  testWidgets('line changes replace badges without mixing other episodes', (
    tester,
  ) async {
    final vod = fixture(
      line: r'线路一$$$线路二$$$线路三',
      episodes: r'第1集 1080p$https://play.test/one.mkv#第2集 HDR10$https://play.test/two.mkv$$$第1集 720p$https://play.test/three.mkv$$$第1集$https://play.test/four.mkv',
    );
    await pump(tester, vod);
    expect(labels(tester), ['1080p']);
    var selector = tester.widget<TmdbLineSelector>(
      find.byType(TmdbLineSelector),
    );
    selector.onChanged!(selector.lines[1]);
    await tester.pump();
    expect(labels(tester), ['720p']);
    selector = tester.widget<TmdbLineSelector>(find.byType(TmdbLineSelector));
    selector.onChanged!(selector.lines[2]);
    await tester.pump();
    expect(find.byType(MediaSpecBadges), findsNothing);
  });

  testWidgets(
    'entry resume episode supplies specs instead of the first episode',
    (tester) async {
      final vod = fixture(
        episodes: r'第1集 1080p$https://play.test/one.mkv#第2集 HDR10$https://play.test/two.mkv',
      );
      await pump(
        tester,
        vod,
        flag: '线路一',
        episode: 'https://play.test/two.mkv',
      );
      expect(labels(tester), ['HDR10']);
    },
  );

  testWidgets('updated selected episode metadata replaces previous badges', (
    tester,
  ) async {
    await pump(
      tester,
      fixture(episodes: r'第1集 1080p$https://play.test/one.mkv'),
    );
    expect(labels(tester), ['1080p']);
    state.seedDetailForTest(
      vod: fixture(episodes: r'第1集 HDR10$https://play.test/two.mkv'),
    );
    await tester.pumpAndSettle();
    expect(labels(tester), ['HDR10']);
  });

  testWidgets(
    'line switch uses the mapped resume episode from the selected line only',
    (tester) async {
      final vod = fixture(
        line: r'线路一$$$线路二',
        episodes: r'第1集 1080p$https://play.test/one.mkv#第2集 HDR10$https://play.test/two.mkv$$$第1集 720p$https://play.test/three.mkv#第2集 HEVC$https://play.test/four.mkv',
      );
      await pump(
        tester,
        vod,
        flag: '线路一',
        episode: 'https://play.test/two.mkv',
      );
      expect(labels(tester), ['HDR10']);
      final selector = tester.widget<TmdbLineSelector>(
        find.byType(TmdbLineSelector),
      );
      selector.onChanged!(selector.lines[1]);
      await tester.pumpAndSettle();
      expect(labels(tester), ['HEVC']);
    },
  );

  for (final width in [1200.0, 640.0]) {
    testWidgets('source badges fit detail at ${width.toInt()} pixels', (
      tester,
    ) async {
      final capture = Platform.environment['MEDIA_SPEC_CAPTURE'] == '1';
      if (capture) await tester.runAsync(loadFixtureFonts);
      await pump(
        tester,
        fixture(
          line: '线路一 4K HDR10',
          episodes: r'第1集 HEVC FLAC 5.1$https://play.test/one.mkv',
        ),
        size: Size(width, 900),
      );
      expect(find.text('来源标注'), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (capture) {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('media-spec-capture')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('/tmp/webhtv-media-spec-detail-after-${width.toInt()}.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    });
  }
}
