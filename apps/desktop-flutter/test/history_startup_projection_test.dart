import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/history_grouping.dart';
import 'package:webhtv_pc/core/startup_probe.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/tmdb_history.dart';
import 'package:webhtv_pc/services/tmdb_season_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/poster_image.dart';

import 'support/detail_test_seams.dart';

const _projection = [
  StartupTask.historyRead,
  StartupTask.historyIndex,
  StartupTask.historyGroup,
];

// 触发首帧补图检查，但不配置任何站源，也不允许真实请求。
class _OfflineService extends Fake implements SiteService {}

// 不 bootstrap，读库入口使用内存 SQLite。投影和渲染走实际历史页。
class _HistoryState extends AppState with ExternalMetaOff {
  _HistoryState(this.database, {required bool repair, this.seasonEpisode = 0})
    : siteService = repair ? _OfflineService() : null,
      super(
        paths: AppPaths.resolve(
          overrides: {
            for (final key in ['config', 'data', 'cache', 'state'])
              key: '${Directory.systemTemp.path}/history-projection/$key',
          },
        ),
        log: MemoryOnlyLogService(),
      );

  @override
  final AppDatabase database;
  @override
  final SiteService? siteService;
  final samples = <({StartupTask task, int us})>[];
  final stages = <StartupTask, int>{};
  final posterLookups = <String>[];
  int seasonEpisode;
  int seasonReads = 0;
  int metadataReads = 0;
  int reads = 0;
  List<HistoryGroup> groups = const [];

  @override
  List<SeasonHistoryCard> seasonHistoryCards() {
    seasonReads++;
    if (seasonEpisode == 0) return const [];
    return projectSeasonHistory([
      TmdbSeasonProgressRecord(
        configId: 1,
        mediaType: 'tv',
        tmdbId: 1,
        seasonNumber: 2,
        episodeNumber: seasonEpisode,
        positionMs: 10000,
        durationMs: 60000,
        sourceFlag: 'test',
        sourceEpisodeName: '季度夹具',
        sourceEpisodeUrl: '',
        sourceHistoryKey: '',
        sourceBindingKey: '',
        updatedAt: 1,
      ),
    ]);
  }

  @override
  ({String title, String? poster, String episodeLabel}) historyCardMetadata(
    PlaybackHistory row,
  ) {
    metadataReads++;
    final data = super.historyCardMetadata(row);
    // 测试中的非空图片只是候选过滤标记，不交给图片加载器。
    return (title: data.title, poster: null, episodeLabel: data.episodeLabel);
  }

  @override
  String? cachedTmdbPosterUrl({
    required String siteKey,
    required String vodId,
  }) {
    posterLookups.add(vodId);
    return null;
  }

  @override
  List<PlaybackHistory> historyLibrary({String? sourceKey}) {
    reads++;
    return database.allHistory(sourceKey: sourceKey ?? '');
  }

  @override
  List<PlaybackHistory> searchHistoryLibrary(
    String keyword, {
    String? sourceKey,
  }) {
    reads++;
    return database.searchAllHistory(keyword, sourceKey: sourceKey ?? '');
  }

  @override
  T measureStartup<T>(StartupTask task, T Function() action) {
    final watch = Stopwatch()..start();
    final result = super.measureStartup(task, action);
    watch.stop();
    expect(result, isNot(isA<Future>()), reason: task.name);
    stages[task] = (stages[task] ?? 0) + 1;
    if (_projection.contains(task)) {
      samples.add((task: task, us: watch.elapsedMicroseconds));
    }
    if (task == StartupTask.historyGroup && result is List<HistoryGroup>) {
      groups = result;
    }
    return result;
  }
}

void _put(AppDatabase db, int i, {String? name, int? updatedAt, String? pic}) {
  final series = i ~/ 10;
  db.upsertHistory(
    siteKey: 'test',
    vodId: 'v$series',
    vodName: name ?? '作品$series',
    vodPic: pic,
    flag: 'test',
    episodeName: '第${i % 10 + 1}集',
    episodeId: 'e$i',
    positionMs: 10000,
    durationMs: 60000,
    updatedAt: updatedAt ?? i + 1,
    tmdbId: series + 1,
    mediaType: 'tv',
  );
}

Future<_HistoryState> _openHistory(
  WidgetTester tester,
  int count, {
  bool repair = true,
  int seasonEpisode = 0,
  bool onlyOldestMissing = false,
}) async {
  final db = AppDatabase.inMemory();
  addTearDown(db.dispose);
  for (var i = 0; i < count; i++) {
    _put(db, i, pic: onlyOldestMissing && i > 0 ? 'fixture' : null);
  }
  final state = _HistoryState(db, repair: repair, seasonEpisode: seasonEpisode);
  addTearDown(state.dispose);
  await tester.binding.setSurfaceSize(const Size(1400, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: HistoryPage(state: state)),
    ),
  );
  return state;
}

// 通过排序键读取次数验证有序输入只需线性检查，避免以墙钟作门槛。
class _Row extends HistoryGroupInput {
  _Row(int i, {required int series, required int time})
    : super(
        id: i,
        sourceKey: '',
        siteKey: 'test',
        vodId: 'v$series',
        vodName: '作品$series',
        flag: 'test',
        episodeName: '',
        episodeId: 'e$i',
        positionMs: 0,
        durationMs: 0,
        updatedAt: time,
        tmdbId: series + 1,
        mediaType: 'tv',
      );

  int timeReads = 0;

  @override
  int get updatedAt {
    timeReads++;
    return super.updatedAt;
  }
}

void main() {
  testWidgets('季度进度每次构建只读一次，刷新后立即更新', (tester) async {
    final state = await _openHistory(tester, 0, seasonEpisode: 3);
    expect(find.textContaining('第 2 季 · 第 3 集'), findsOneWidget);
    expect(state.seasonReads, 1);
    expect(state.stages[StartupTask.historySeasonCards], 1);

    state.seasonEpisode = 4;
    state.historyMetadataRevision.value++;
    await tester.pump();
    expect(find.textContaining('第 2 季 · 第 4 集'), findsOneWidget);
    expect(state.seasonReads, 2);
    expect(state.stages[StartupTask.historySeasonCards], 2);
    expect(state.stages[StartupTask.historyPosterScan], 1);
  });

  for (final count in [0, 100, 1000]) {
    for (final repair in [false, true]) {
      testWidgets('历史 $count 条，补图=$repair：同步计数、有限去重候选', (tester) async {
        final state = await _openHistory(tester, count, repair: repair);
        await tester.pump();
        final candidates = repair ? (count ~/ 10).clamp(0, 12) : 0;
        final visible = find.byType(PosterImage).evaluate().length;
        debugPrint('history rows=$count repair=$repair visible=$visible '
            'metadata=${state.metadataReads} posters=${state.posterLookups.length}');
        expect(state.reads, 1);
        expect(state.seasonReads, 1);
        expect(state.stages[StartupTask.historySeasonCards], 1);
        expect(state.stages[StartupTask.historyPosterScan] ?? 0, repair ? 1 : 0);
        expect(state.stages[StartupTask.historyCaptionMeasure] ?? 0, count == 0 ? 0 : 1);
        expect(state.stages[StartupTask.historyMetadata] ?? 0, state.metadataReads);
        expect(state.metadataReads, visible + candidates);
        expect(state.posterLookups, List.generate(candidates,
            (i) => 'v${count ~/ 10 - 1 - i}'));
        expect(state.groups, hasLength(count ~/ 10));
      });
    }
  }

  testWidgets('有图的前 999 条不占用补图名额，仍能找到末条候选', (tester) async {
    final state = await _openHistory(tester, 1000, onlyOldestMissing: true);
    await tester.pump();
    expect(state.posterLookups, ['v0']);
    expect(state.reads, 1);
    expect(state.stages[StartupTask.historyPosterScan], 1);
  });

  for (final count in [0, 100, 1000]) {
    testWidgets('历史页 $count 条：三段各一次，完整分组按最近观看在前', (tester) async {
      final state = await _openHistory(tester, count);
      expect(state.reads, 1, reason: '首帧补图不应再次读取完整历史');
      expect(state.samples.map((s) => s.task), _projection);
      debugPrint(
        'history rows=$count us=${state.samples.map((s) => '${s.task.name}:${s.us}').join(' ')}',
      );
      expect(state.groups, hasLength(count ~/ 10));
      expect(
        state.groups.expand((g) => g.members).map((m) => m.episodeId),
        List.generate(count, (i) => 'e${count - i - 1}'),
      );
      final grid = find.byKey(const ValueKey('history-grid'));
      if (count == 0) {
        expect(grid, findsNothing);
        expect(find.text('暂无播放记录'), findsOneWidget);
      } else {
        expect(
          tester.widget<GridView>(grid).childrenDelegate.estimatedChildCount,
          count ~/ 10,
        );
        expect(find.text('作品${count ~/ 10 - 1}'), findsOneWidget);
      }
    });
  }

  testWidgets('搜索、同一条记录修改和清空搜索立即重算，不截断到 100 条', (tester) async {
    final state = await _openHistory(tester, 1000);
    final field = find.byType(TextField);
    state.samples.clear();
    await tester.enterText(field, '作品1');
    await tester.pump();
    expect(state.samples.map((s) => s.task), _projection);
    expect(state.groups.expand((g) => g.members), hasLength(110));
    expect(state.groups.first.representative.episodeId, 'e199');

    state.samples.clear();
    _put(state.database, 10, name: '作品1已修改', updatedAt: 2000);
    state.historyMetadataRevision.value++;
    await tester.pump();
    expect(state.samples.map((s) => s.task), _projection);
    expect(state.groups.first.representative.episodeId, 'e10');
    expect(find.text('作品1已修改'), findsOneWidget);

    state.samples.clear();
    await tester.enterText(field, '');
    await tester.pump();
    expect(state.samples.map((s) => s.task), _projection);
    expect(state.reads, 4);
    expect(state.groups.expand((g) => g.members), hasLength(1000));
    expect(find.text('作品1已修改'), findsOneWidget);
  });

  for (final groupCount in [1, 1000]) {
    test('1000 条严格降序历史分成 $groupCount 组时无需重复排序', () {
      final rows = List.generate(
        1000,
        (i) => _Row(i, series: i % groupCount, time: 1000 - i),
      );
      final groups = groupHistory(rows, mode: 'tmdb');
      expect(groups, hasLength(groupCount));
      expect(groups.expand((g) => g.members), orderedEquals(rows));
      final reads = rows.fold<int>(0, (n, row) => n + row.timeReads);
      debugPrint('history groups=$groupCount timeReads=$reads');
      expect(reads, lessThanOrEqualTo(rows.length * 2));
    });

    for (final order in ['乱序', '降序含并列']) {
      test('$order 仍沿用原排序（最多 $groupCount 组）', () {
        final rows = List.generate(
          64,
          (i) => _Row(
            i,
            series: i % groupCount,
            time: order == '乱序' ? i % 4 : 64 - i ~/ 8,
          ),
        );
        final expected = rows.toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        final groups = groupHistory(rows, mode: 'tmdb');
        expect(groups.expand((g) => g.members), orderedEquals(expected));
        expect(rows.map((r) => r.id), List.generate(64, (i) => i));
      });
    }
  }
}
