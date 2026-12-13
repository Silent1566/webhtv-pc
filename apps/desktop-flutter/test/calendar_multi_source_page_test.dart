import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/following.dart';
import 'package:webhtv_pc/core/following_calendar.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_media.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/calendar_discovery_service.dart';
import 'package:webhtv_pc/services/following_air_time_service.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/following_calendar_page.dart';
import 'package:webhtv_pc/ui/search_page.dart';
import 'package:webhtv_pc/ui/theme.dart';

DateTime _today() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}

void main() {
  group('追剧日历多源升级（UI 与交互）', () {
    late Directory temp;
    late AppPaths paths;
    late AppState state;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('webhtv-cal-multi');
      paths = AppPaths.resolve(
        overrides: {
          'config': '${temp.path}${Platform.pathSeparator}config',
          'data': '${temp.path}${Platform.pathSeparator}data',
          'cache': '${temp.path}${Platform.pathSeparator}cache',
          'state': '${temp.path}${Platform.pathSeparator}logs',
        },
      );
      state = AppState(paths: paths, log: LogService());
      await state.bootstrap();
    });

    tearDown(() {
      state.dispose();
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    Future<void> pumpCalendar(
      WidgetTester tester, {
      AppState? customState,
      Size size = const Size(1280, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: Scaffold(
            body: FollowingCalendarView(state: customState ?? state),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('本地无追更时切到 Bangumi 仍显示日历与放送条目，点击搜站源、长按弹详情，且重进保持数据源', (tester) async {
      final today = _today();
      var bangumiCalls = 0;
      state.attachCalendarDiscoveryService(
        CalendarDiscoveryService(
          tmdbConfig: () => state.tmdbConfig,
          traktClientId: () => state.calendarTraktClientId,
          fetchTmdbWeek: (_, _) async => const [],
          fetchBangumiWeek: (_) async {
            bangumiCalls++;
            return [
              CalendarDiscoveryEntry(
                identityKey: 'bangumi:subject:101',
                title: '葬送的芙莉莲',
                originalTitle: 'Sousou no Frieren',
                subtitle: '★ 9.1',
                year: '2026',
                overview: '勇者一行打倒魔王后的漫长旅途。',
                date: today,
                provider: CalendarDiscoveryProvider.bangumi,
                weekly: true,
              ),
            ];
          },
          fetchTraktWeek: (_, _) async => const [],
        ),
      );

      await pumpCalendar(tester);
      expect(find.byKey(const ValueKey('calendar-following-empty')), findsOneWidget);
      expect(bangumiCalls, 0);

      // 切到 Bangumi：即使本地追更为空，仍渲染网格与条目
      await tester.tap(find.byKey(const ValueKey('calendar-feed-bangumi')));
      await tester.pumpAndSettle();
      expect(bangumiCalls, 1);
      expect(state.calendarFeedSource, CalendarFeedSource.bangumi);
      expect(find.byKey(const ValueKey('calendar-grid')), findsOneWidget);
      expect(find.text('葬送的芙莉莲'), findsOneWidget);
      expect(find.text('每周放送'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar-provider-bangumi:subject:101-每周放送')),
        findsOneWidget,
      );

      // 长按弹出详情弹窗，展示原名、年份与简介
      final entryFinder = find.byKey(
        const ValueKey('calendar-entry-bangumi:subject:101-每周放送'),
      );
      await tester.longPress(entryFinder);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('calendar-discovery-detail-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('原名：Sousou no Frieren'), findsOneWidget);
      expect(find.textContaining('年份：2026'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('calendar-discovery-detail-dialog')),
          matching: find.text('勇者一行打倒魔王后的漫长旅途。'),
        ),
        findsOneWidget,
      );

      // 弹窗内点击「站内搜索」进入 SearchRoutePage
      await tester.tap(
        find.byKey(const ValueKey('calendar-discovery-detail-search')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SearchRoutePage), findsOneWidget);

      // 持久化验证：重新 bootstrap AppState 后仍记住 Bangumi
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final reloaded = AppState(paths: paths, log: LogService());
        try {
          await reloaded.bootstrap();
          expect(reloaded.calendarFeedSource, CalendarFeedSource.bangumi);
        } finally {
          reloaded.dispose();
        }
      });
    });

    for (final provider in CalendarDiscoveryProvider.values) {
      testWidgets('${provider.label} 长按详情按钮打开影片详情而非搜索或播放', (tester) async {
        await tester.runAsync(() => state.setExternalMetaEnabled(false));
        final isBangumi = provider == CalendarDiscoveryProvider.bangumi;
        final entry = CalendarDiscoveryEntry(
          identityKey: isBangumi ? 'bangumi:subject:101' : 'tmdb:tv:125988',
          title: isBangumi ? '葬送的芙莉莲' : 'Silo',
          originalTitle: isBangumi ? 'Sousou no Frieren' : 'Silo',
          overview: '来自日历数据源的完整作品简介。',
          year: '2026',
          date: _today(),
          provider: provider,
          weekly: isBangumi,
          tmdbId: isBangumi ? null : 125988,
        );
        state.attachCalendarDiscoveryService(
          CalendarDiscoveryService(
            tmdbConfig: () => const TmdbConfig(apiKey: 'fixture-key'),
            traktClientId: () => 'fixture-client-id',
            fetchTmdbWeek: (_, _) async => [entry],
            fetchBangumiWeek: (_) async => [entry],
            fetchTraktWeek: (_, _) async => [entry],
          ),
        );
        await tester.runAsync(() => state.setCalendarFeedSource(
          CalendarFeedSource.fromName(provider.name),
        ));
        await pumpCalendar(tester);
        await tester.pumpAndSettle();
        final entryFinder = find.byWidgetPredicate(
          (widget) => widget is InkWell &&
              '${widget.key}'.contains('calendar-entry-${entry.identityKey}-'),
        );
        await tester.longPress(entryFinder);
        await tester.pumpAndSettle();
        final dialog = find.byKey(
          const ValueKey('calendar-discovery-detail-dialog'),
        );
        expect(dialog, findsOneWidget);
        expect(find.descendant(of: dialog, matching: find.text('站内搜索')), findsOneWidget);
        final detailsButton = find.descendant(
          of: dialog,
          matching: find.widgetWithText(OutlinedButton, '详情'),
        );
        expect(detailsButton, findsOneWidget);
        await tester.tap(detailsButton);
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        expect(find.byType(SearchRoutePage), findsNothing);
        final pageFinder = find.byType(DetailPage);
        expect(pageFinder, findsOneWidget);
        final page = tester.widget<DetailPage>(pageFinder);
        expect(page.vod.vodName, entry.title);
        expect(page.vod.vodContent, '来自日历数据源的完整作品简介。');
        expect(page.vod.vodYear, '2026');
        expect(page.vod.vodId, isEmpty);
        expect(page.vod.extra['tmdb_id'], isBangumi ? null : 125988);
        expect(state.followings, isEmpty);
        expect(state.database!.allHistory(), isEmpty);
        Navigator.of(tester.element(pageFinder)).pop();
        await tester.pumpAndSettle();
        expect(find.byType(FollowingCalendarView), findsOneWidget);
        expect(state.calendarFeedSource.name, provider.name);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Trakt 未配置时弹出 Client ID 弹窗，保存后拉取并展示季集卡片', (tester) async {
      final today = _today();
      var traktCalls = 0;
      state.attachCalendarDiscoveryService(
        CalendarDiscoveryService(
          tmdbConfig: () => state.tmdbConfig,
          traktClientId: () => state.calendarTraktClientId,
          fetchTmdbWeek: (_, _) async => const [],
          fetchBangumiWeek: (_) async => const [],
          fetchTraktWeek: (_, clientId) async {
            traktCalls++;
            expect(clientId, 'my-trakt-id');
            return [
              CalendarDiscoveryEntry(
                identityKey: 'tmdb:tv:125988',
                title: 'Silo',
                subtitle: 'The Harmonium',
                seasonNumber: 2,
                episodeNumber: 4,
                date: today,
                provider: CalendarDiscoveryProvider.trakt,
                tmdbId: 125988,
              ),
            ];
          },
        ),
      );

      await pumpCalendar(tester);
      await tester.tap(find.byKey(const ValueKey('calendar-feed-trakt')));
      await tester.pumpAndSettle();

      // 未配置 Client ID 自动弹出输入弹窗且未发网络请求
      expect(traktCalls, 0);
      expect(
        find.byKey(const ValueKey('calendar-trakt-client-id-input')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('calendar-trakt-client-id-input')),
        'my-trakt-id',
      );
      await tester.tap(
        find.byKey(const ValueKey('calendar-trakt-client-id-save')),
      );
      await tester.pumpAndSettle();

      expect(traktCalls, 1);
      expect(state.calendarTraktClientId, 'my-trakt-id');
      expect(find.text('Silo'), findsOneWidget);
      expect(find.text('S02E04'), findsOneWidget);
      expect(find.text('The Harmonium'), findsOneWidget);

      // 刷新按钮绕过缓存重新拉取
      await tester.tap(find.byKey(const ValueKey('calendar-refresh-button')));
      await tester.pumpAndSettle();
      expect(traktCalls, 2);
    });

    testWidgets('TMDB 未配置时展示配置提示与快捷按钮；全部源同日去重保留本地追更', (tester) async {
      final today = _today();
      final item = state.followFromDetail(
        site: Site(
          key: 's',
          name: '甲站',
          type: 4,
          api: 'http://127.0.0.1:1/vod',
        ),
        vod: Vod(vodId: 'v1', vodName: '怪奇物语'),
        flag: '线路一',
        sourceFlag: '线路一',
        releasedEpisode: 6,
      )!;
      state.database!.upsertFollowing(
        item.copyWith(
          latestReleasedEpisode: 6,
          seasonReleasedEpisodes: 6,
          watchedEpisode: 3,
          status: FollowingStatus.returning,
        ),
      );
      state.attachFollowingAirTimeService(
        FollowingAirTimeService(
          isConfigured: () => true,
          resolveTmdbId: (_) async => 66732,
          fetchEpisodes: (_, _) async => [
            TmdbEpisode(
              number: 6,
              date:
                  '${today.year}-${today.month.toString().padLeft(2, '0')}-'
                  '${today.day.toString().padLeft(2, '0')}',
            ),
          ],
        ),
      );
      state.attachCalendarDiscoveryService(
        CalendarDiscoveryService(
          tmdbConfig: () => const TmdbConfig(),
          traktClientId: () => '',
          fetchTmdbWeek: (_, _) async => const [],
          fetchBangumiWeek: (_) async => [
            CalendarDiscoveryEntry(
              identityKey: 'tmdb:tv:66732',
              title: 'Stranger Things',
              date: today,
              provider: CalendarDiscoveryProvider.bangumi,
              tmdbId: 66732,
            ),
            CalendarDiscoveryEntry(
              identityKey: 'bangumi:subject:303',
              title: '迷宫饭',
              date: today,
              provider: CalendarDiscoveryProvider.bangumi,
              weekly: true,
            ),
          ],
          fetchTraktWeek: (_, _) async => const [],
        ),
      );

      await pumpCalendar(tester);
      await tester.pumpAndSettle();

      // 切到 TMDB（未配置 Key）展示配置提示与按钮
      await tester.tap(find.byKey(const ValueKey('calendar-feed-tmdb')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-config-tmdb')), findsOneWidget);

      // 切到全部源：保留本地追更「怪奇物语」，去重同 TMDB ID 发现项，并合入「迷宫饭」
      await tester.tap(find.byKey(const ValueKey('calendar-feed-all')));
      await tester.pumpAndSettle();
      expect(find.text('怪奇物语'), findsOneWidget);
      expect(find.text('Stranger Things'), findsNothing);
      expect(find.text('迷宫饭'), findsOneWidget);
    });

    testWidgets('空范围展示最近排期并支持一键跳转，且切源竞态不覆盖新源数据', (tester) async {
      final today = _today();
      final otherMonth = DateTime(today.year, today.month - 1, 15);
      final slowTmdb = Completer<List<CalendarDiscoveryEntry>>();
      state.attachCalendarDiscoveryService(
        CalendarDiscoveryService(
          tmdbConfig: () => const TmdbConfig(apiKey: 'demo-key'),
          traktClientId: () => '',
          fetchTmdbWeek: (_, _) => slowTmdb.future,
          fetchBangumiWeek: (_) async => [
            CalendarDiscoveryEntry(
              identityKey: 'bangumi:subject:404',
              title: '上月排期番',
              date: otherMonth,
              provider: CalendarDiscoveryProvider.bangumi,
              weekly: true,
            ),
          ],
          fetchTraktWeek: (_, _) async => const [],
        ),
      );

      await pumpCalendar(tester);
      // 先点 TMDB（慢请求挂起），立刻切到 Bangumi
      await tester.tap(find.byKey(const ValueKey('calendar-feed-tmdb')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('calendar-feed-bangumi')));
      await tester.pumpAndSettle();

      // 旧的 TMDB 迟到返回不得覆盖当前 Bangumi 数据
      slowTmdb.complete([
        CalendarDiscoveryEntry(
          identityKey: 'tmdb:tv:999',
          title: '迟到旧源剧',
          date: today,
          provider: CalendarDiscoveryProvider.tmdb,
          tmdbId: 999,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('迟到旧源剧'), findsNothing);

      // 当前月无 Bangumi 条目，显示最近排期按钮并点击直接跳转
      final jumpBtn = find.byKey(const ValueKey('calendar-jump-nearest'));
      expect(jumpBtn, findsOneWidget);
      await tester.tap(jumpBtn);
      await tester.pumpAndSettle();
      expect(find.text('上月排期番'), findsOneWidget);
    });

    testWidgets(
      '多源日历渲染视觉验收截图（深浅双主题）',
      (tester) async {
        const fontPaths = [
          '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
          '/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc',
          '/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc',
          '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
        ];
        await tester.runAsync(() async {
          for (final path in fontPaths) {
            final f = File(path);
            if (!f.existsSync()) continue;
            final bytes = await f.readAsBytes();
            for (final family in const [
              'Noto Sans CJK SC',
              'Microsoft YaHei UI',
              'Roboto',
            ]) {
              final loader = FontLoader(family)
                ..addFont(Future.value(ByteData.sublistView(bytes)));
              await loader.load();
            }
            break;
          }
          final materialFont = File(
            '../../.tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
          );
          if (materialFont.existsSync()) {
            final loader = FontLoader('MaterialIcons')
              ..addFont(Future.value(
                ByteData.sublistView(await materialFont.readAsBytes()),
              ));
            await loader.load();
          }
        });

        final today = _today();
        final tomorrow = DateTime(today.year, today.month, today.day + 1);
        final item = state.followFromDetail(
          site: Site(
            key: 's',
            name: '甲站',
            type: 4,
            api: 'http://127.0.0.1:1/vod',
          ),
          vod: Vod(vodId: 'v1', vodName: '凡人修仙传'),
          flag: '线路一',
          sourceFlag: '线路一',
          releasedEpisode: 120,
        )!;
        state.database!.upsertFollowing(
          item.copyWith(
            latestReleasedEpisode: 120,
            seasonReleasedEpisodes: 120,
            watchedEpisode: 118,
            status: FollowingStatus.returning,
          ),
        );
        String iso(DateTime d) =>
            '${d.year}-${d.month.toString().padLeft(2, '0')}-'
            '${d.day.toString().padLeft(2, '0')}';
        state.attachFollowingAirTimeService(
          FollowingAirTimeService(
            isConfigured: () => true,
            resolveTmdbId: (_) async => 10001,
            fetchEpisodes: (_, _) async => [
              for (var ep = 1; ep <= 120; ep++)
                TmdbEpisode(
                  number: ep,
                  title: ep == 120 ? '初入乱星海' : '',
                  date: ep == 120 ? iso(today) : '2026-01-01',
                ),
            ],
          ),
        );
        state.attachCalendarDiscoveryService(
          CalendarDiscoveryService(
            tmdbConfig: () => const TmdbConfig(apiKey: 'demo'),
            traktClientId: () => 'demo-trakt',
            fetchTmdbWeek: (_, _) async => [
              CalendarDiscoveryEntry(
                identityKey: 'tmdb:tv:901',
                title: 'Severance',
                subtitle: '★ 8.7',
                year: '2025',
                overview: '卢蒙工业员工接受记忆分离手术后的悬疑故事。',
                date: today,
                provider: CalendarDiscoveryProvider.tmdb,
                tmdbId: 901,
              ),
            ],
            fetchBangumiWeek: (_) async => [
              CalendarDiscoveryEntry(
                identityKey: 'bangumi:subject:101',
                title: '葬送的芙莉莲',
                subtitle: '★ 9.1',
                year: '2026',
                overview: '魔王被打倒之后，魔法使芙莉莲踏上了解人类之旅。',
                date: today,
                provider: CalendarDiscoveryProvider.bangumi,
                weekly: true,
              ),
            ],
            fetchTraktWeek: (_, _) async => [
              CalendarDiscoveryEntry(
                identityKey: 'tmdb:tv:125988',
                title: 'Silo',
                subtitle: 'The Harmonium',
                seasonNumber: 2,
                episodeNumber: 4,
                year: '2024',
                overview: '末日地堡居民追寻真相的科幻悬疑剧。',
                date: tomorrow,
                provider: CalendarDiscoveryProvider.trakt,
                tmdbId: 125988,
              ),
            ],
          ),
        );

        const size = Size(1280, 800);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final outDir = Directory(
          Platform.environment['CALENDAR_CAPTURE_DIR'] ??
              '../../.local/calendar-multi-source',
        );
        outDir.createSync(recursive: true);

        for (final brightness in [Brightness.dark, Brightness.light]) {
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundaryKey,
              child: MaterialApp(
                theme: buildAppTheme(brightness),
                builder: (context, child) => ColoredBox(
                  color: Theme.of(context).colorScheme.surface,
                  child: child!,
                ),
                home: Scaffold(body: FollowingCalendarView(state: state)),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('calendar-feed-all')));
          await tester.pumpAndSettle();
          for (final scenario in ['all', 'dialog']) {
            if (scenario == 'dialog') {
              await tester.longPress(
                find.byKey(const ValueKey(
                  'calendar-entry-bangumi:subject:101-每周放送',
                )),
              );
              await tester.pumpAndSettle();
              expect(
                find.widgetWithText(OutlinedButton, '详情'),
                findsOneWidget,
              );
            }
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(boundaryKey),
            );
            await tester.runAsync(() async {
              final img = await boundary.toImage(pixelRatio: 1);
              try {
                final png = await img.toByteData(format: ui.ImageByteFormat.png);
                final file = File(
                  '${outDir.path}/calendar-multi-$scenario-${brightness.name}.png',
                );
                await file.writeAsBytes(
                  png!.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
                );
              } finally {
                img.dispose();
              }
            });
            if (scenario == 'dialog') {
              await tester.tap(find.widgetWithText(TextButton, '关闭'));
              await tester.pumpAndSettle();
            }
          }
        }
      },
      skip: Platform.environment['CALENDAR_CAPTURE'] != '1',
    );
  });
}
