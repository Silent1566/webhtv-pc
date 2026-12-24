/// 详情页评分与外链的两段展示门禁（用户需求 2026-11-11）。
///
/// 锁四件事：
/// 1. 评分只作**静态信息**：中性底色配琥珀星标，不可点击、无外链图标；
/// 2. **有的才显示**：没有分值、或分值不合法时该来源整条不出现，不画占位；
/// 3. 外链沉到页尾，只用站名 + 外链图标的描边按钮，不再重复分值；
/// 4. 两段**共用一次查询**：页面只发一轮请求，换作品才重查。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/detail_ratings.dart';
import 'package:webhtv_pc/core/meta_pipeline.dart';
import 'package:webhtv_pc/core/tmdb_identity.dart';
import 'package:webhtv_pc/services/detail_rating_service.dart';
import 'package:webhtv_pc/state/detail_ratings_state.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/detail_ratings_section.dart';
import 'package:webhtv_pc/ui/theme.dart';

const _request = DetailRatingRequest(
  tmdbId: 1399,
  title: '示例剧集',
  year: 2024,
  mediaType: TmdbMediaType.tv,
  imdbId: 'tt0944947',
  originalTitle: 'Game of Thrones',
  englishTitle: 'Game of Thrones',
);

const _fullValues = DetailRatingValues(
  doubanRating: 9.4,
  imdb: '9.2',
  imdbVotes: '2.4M',
  rottenTomatoes: '89%',
  metacritic: '82/100',
);

class _FakeRatingService implements DetailRatingService {
  _FakeRatingService();

  final DetailRatingValues values = _fullValues;
  int calls = 0;
  String lastMdblistApiKey = '';

  @override
  Future<DetailRatingValues> fetch(
    DetailRatingRequest request, {
    required String omdbApiKey,
    String mdblistApiKey = '',
  }) async {
    calls++;
    lastMdblistApiKey = mdblistApiKey;
    return values;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

DetailRatings _built([DetailRatingValues values = _fullValues]) =>
    DetailRatingRules.build(request: _request, values: values);

class _CountingCancelService implements DetailRatingService {
  _CountingCancelService(this._inner, this._onCancel);

  final _FakeRatingService _inner;
  final void Function() _onCancel;

  @override
  Future<DetailRatingValues> fetch(
    DetailRatingRequest request, {
    required String omdbApiKey,
    String mdblistApiKey = '',
  }) => _inner.fetch(
    request,
    omdbApiKey: omdbApiKey,
    mdblistApiKey: mdblistApiKey,
  );

  @override
  void cancelPending() => _onCancel();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Widget _host(Widget child) => MaterialApp(
  theme: buildAppTheme(Brightness.dark),
  home: Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: SizedBox(width: 900, child: child),
    ),
  ),
);

void main() {
  group('评分标签（简介上方）', () {
    testWidgets('与 TMDB 同款标签，顺序固定且只显示有分值的来源', (tester) async {
      await tester.pumpWidget(
        _host(DetailRatingTags(ratings: _built(), tmdbRating: 8.4)),
      );

      const keys = [
        'tmdb-detail-rating',
        'detail-rating-tag-douban',
        'detail-rating-tag-imdb',
        'detail-rating-tag-rotten',
        'detail-rating-tag-metacritic',
      ];
      for (final key in keys) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }
      expect(find.text('TMDB 8.4'), findsOneWidget);
      expect(find.text('豆瓣 9.4'), findsOneWidget);
      expect(find.text('烂番茄 89%'), findsOneWidget);

      // 顺序按「先换行、再左右」比较：窄窗口下标签会折行，只比 x 会把第二行
      // 的第一个标签判成乱序。
      final positions = [
        for (final key in keys) tester.getTopLeft(find.byKey(ValueKey(key))),
      ];
      for (var i = 1; i < positions.length; i++) {
        final previous = positions[i - 1];
        final current = positions[i];
        expect(
          current.dy > previous.dy ||
              (current.dy == previous.dy && current.dx > previous.dx),
          isTrue,
          reason: '${keys[i - 1]} 必须排在 ${keys[i]} 之前',
        );
      }
    });

    for (final brightness in Brightness.values) {
      testWidgets('score text stays readable over artwork in $brightness', (
        tester,
      ) async {
        final theme = buildAppTheme(brightness);
        final scheme = theme.colorScheme;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: DetailRatingTags(ratings: _built(), tmdbRating: 8.4),
            ),
          ),
        );

        for (final key in ['tmdb-detail-rating', 'detail-rating-tag-imdb']) {
          final chip = find.byKey(ValueKey(key));
          final decoration =
              tester.widget<Container>(chip).decoration! as BoxDecoration;
          final fill = decoration.color!;
          expect(fill, scheme.primaryContainer);
          expect(fill, isNot(scheme.surfaceContainerHighest));
          final label = tester.widget<Text>(
            find.descendant(of: chip, matching: find.byType(Text)),
          );
          final ink = label.style!.color!;
          expect(ink, scheme.onSurface);
          for (final artwork in [Colors.black, Colors.white]) {
            final surface = Color.alphaBlend(fill, artwork).computeLuminance();
            final foreground = ink.computeLuminance();
            final ratio = foreground > surface
                ? (foreground + .05) / (surface + .05)
                : (surface + .05) / (foreground + .05);
            expect(ratio, greaterThanOrEqualTo(4.5), reason: key);
          }
          final star = tester.widget<Icon>(
            find.descendant(of: chip, matching: find.byIcon(Icons.star)),
          );
          expect(star.color, scheme.primary);
        }
      });
    }

    testWidgets('评分标签不可点击，也不带外链图标', (tester) async {
      await tester.pumpWidget(
        _host(DetailRatingTags(ratings: _built(), tmdbRating: 8.4)),
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('detail-rating-tags')),
          matching: find.byType(InkWell),
        ),
        findsNothing,
        reason: '评分是信息，不是入口',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('detail-rating-tags')),
          matching: find.byIcon(Icons.open_in_new),
        ),
        findsNothing,
      );
    });

    testWidgets('没有分值时不占位；分值不合法也不显示', (tester) async {
      await tester.pumpWidget(
        _host(
          DetailRatingTags(
            ratings: _built(const DetailRatingValues(imdb: 'N/A')),
            // TMDB 分缺失（未匹配）时连 TMDB 标签也不该出现。
          ),
        ),
      );
      expect(find.byKey(const ValueKey('detail-rating-tags')), findsNothing);

      await tester.pumpWidget(
        _host(
          DetailRatingTags(
            ratings: _built(
              const DetailRatingValues(doubanRating: 9.4, imdb: '11.2'),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('detail-rating-tag-douban')),
        findsOneWidget,
      );
      // 11.2 超过十分制上界：宁可留空，也不显示一个不可能是真的分数。
      expect(
        find.byKey(const ValueKey('detail-rating-tag-imdb')),
        findsNothing,
      );
    });

    testWidgets('悬停提示带 IMDb 投票数（chip 本身只放分数）', (tester) async {
      await tester.pumpWidget(
        _host(DetailRatingTags(ratings: _built(), tmdbRating: 8.4)),
      );
      final tooltip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.byKey(const ValueKey('detail-rating-tag-imdb')),
          matching: find.byType(Tooltip),
        ),
      );
      expect(tooltip.message, contains('2.4M'));
    });

    testWidgets('支持 MDBList 新增多平台评分标签与投票数提示', (tester) async {
      const values = DetailRatingValues(
        doubanRating: 9.4,
        imdb: '9.2',
        imdbVotes: '2.4M',
        rottenTomatoes: '89%',
        rottenTomatoesVotes: '420',
        rottenTomatoesAudience: '91%',
        rottenTomatoesAudienceVotes: '50K',
        metacritic: '82/100',
        metacriticVotes: '65',
        trakt: '78%',
        traktVotes: '12K',
        letterboxd: '4.1/5',
        letterboxdVotes: '88K',
        myAnimeList: '8.8',
        myAnimeListVotes: '310K',
        rogerEbert: '3.5/4',
        mdblist: '8.6',
      );
      await tester.pumpWidget(
        _host(DetailRatingTags(ratings: _built(values), tmdbRating: 8.4)),
      );

      expect(find.text('爆米花 91%'), findsOneWidget);
      expect(find.text('Trakt 78%'), findsOneWidget);
      expect(find.text('Letterboxd 4.1/5'), findsOneWidget);
      expect(find.text('MAL 8.8'), findsOneWidget);
      expect(find.text('RogerEbert 3.5/4'), findsOneWidget);
      expect(find.text('MDBList 8.6'), findsOneWidget);

      final letterboxdTooltip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.byKey(const ValueKey('detail-rating-tag-letterboxd')),
          matching: find.byType(Tooltip),
        ),
      );
      expect(letterboxdTooltip.message, 'Letterboxd 4.1/5 · 88K 人评分');

      final rogerTooltip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.byKey(const ValueKey('detail-rating-tag-rogerebert')),
          matching: find.byType(Tooltip),
        ),
      );
      expect(rogerTooltip.message, 'RogerEbert 3.5/4');
    });

    testWidgets('拦截超过各平台量程上限与 0/负值/NaN 分值', (tester) async {
      const values = DetailRatingValues(
        imdb: '11.2',
        rottenTomatoes: '101%',
        rottenTomatoesAudience: '0%',
        metacritic: '105/100',
        trakt: '-10%',
        letterboxd: '5.5/5',
        myAnimeList: 'NaN',
        rogerEbert: '4.5/4',
        mdblist: '10.5',
      );
      await tester.pumpWidget(
        _host(DetailRatingTags(ratings: _built(values))),
      );

      expect(find.byKey(const ValueKey('detail-rating-tags')), findsNothing);
      expect(find.byType(TagChip), findsNothing);
    });

    testWidgets('按自定义 sourceOrder 排序并过滤未选来源，支持隐藏 TMDB', (tester) async {
      const values = DetailRatingValues(
        doubanRating: 9.4,
        imdb: '9.2',
        letterboxd: '4.1/5',
        mdblist: '8.6',
      );
      await tester.pumpWidget(
        _host(
          DetailRatingTags(
            ratings: _built(values),
            tmdbRating: 8.4,
            sourceOrder: const [
              RatingSource.mdblist,
              RatingSource.letterboxd,
              RatingSource.tmdb,
              RatingSource.imdb,
            ],
          ),
        ),
      );

      final labels = tester
          .widgetList<TagChip>(find.byType(TagChip))
          .map((chip) => chip.label)
          .toList();
      expect(labels, ['MDBList 8.6', 'Letterboxd 4.1/5', 'TMDB 8.4', 'IMDb 9.2']);
      expect(find.text('豆瓣 9.4'), findsNothing);

      // showTmdbRating=false 时隐藏 TMDB 分。
      await tester.pumpWidget(
        _host(
          DetailRatingTags(
            ratings: _built(values),
            tmdbRating: 8.4,
            showTmdbRating: false,
            sourceOrder: const [
              RatingSource.tmdb,
              RatingSource.letterboxd,
              RatingSource.imdb,
            ],
          ),
        ),
      );
      expect(
        tester.widgetList<TagChip>(find.byType(TagChip)).map((c) => c.label).toList(),
        ['Letterboxd 4.1/5', 'IMDb 9.2'],
      );

      // sourceOrder 为空列表时不渲染任何评分标签。
      await tester.pumpWidget(
        _host(
          DetailRatingTags(
            ratings: _built(values),
            tmdbRating: 8.4,
            sourceOrder: const [],
          ),
        ),
      );
      expect(find.byKey(const ValueKey('detail-rating-tags')), findsNothing);
    });

    testWidgets('MetaFieldMode.priority 仅展示顺序中首个有效评分', (tester) async {
      const values = DetailRatingValues(
        imdb: '9.2',
        letterboxd: '5.5/5',
        mdblist: '8.6',
      );
      await tester.pumpWidget(
        _host(
          DetailRatingTags(
            ratings: _built(values),
            tmdbRating: 8.4,
            mode: MetaFieldMode.priority,
            sourceOrder: const [
              RatingSource.letterboxd,
              RatingSource.mdblist,
              RatingSource.tmdb,
              RatingSource.imdb,
            ],
          ),
        ),
      );

      // Letterboxd 分值超量程被跳过，仅展示顺序中的下一个有效来源 MDBList。
      final labels = tester
          .widgetList<TagChip>(find.byType(TagChip))
          .map((chip) => chip.label)
          .toList();
      expect(labels, ['MDBList 8.6']);
    });
  });

  group('页尾外部链接', () {
    testWidgets('六个静态站点都是描边按钮，只显示站名（含 MDBList）', (tester) async {
      await tester.pumpWidget(
        _host(DetailRatingsSection(request: _request, ratings: _built())),
      );

      expect(
        find.byKey(const ValueKey('detail-ratings-section')),
        findsOneWidget,
      );
      const keys = [
        'detail-ratings-tmdb',
        'detail-ratings-douban',
        'detail-ratings-imdb',
        'detail-ratings-rotten',
        'detail-ratings-metacritic',
        'detail-ratings-mdblist',
      ];
      for (final key in keys) {
        final button = find.byKey(ValueKey(key));
        expect(button, findsOneWidget, reason: key);
        expect(
          find.descendant(of: button, matching: find.byType(OutlinedButton)),
          findsNothing,
          reason: 'key 已落在按钮自身上',
        );
      }
      // 页面里不应再有分值与星标：分值只属于上面的评分标签。
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('detail-ratings-section')),
          matching: find.byIcon(Icons.star),
        ),
        findsNothing,
      );
      expect(find.text('豆瓣 9.4'), findsNothing);
    });

    testWidgets('点哪个按钮就打开哪个站点', (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(
        _host(
          DetailRatingsSection(
            request: _request,
            ratings: _built(),
            onOpen: (url) async {
              opened.add(url);
              return true;
            },
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('detail-ratings-rotten')));
      await tester.pump();
      expect(opened.single, contains('rottentomatoes.com'));

      await tester.tap(find.byKey(const ValueKey('detail-ratings-imdb')));
      await tester.pump();
      expect(opened.last, 'https://www.imdb.com/title/tt0944947');
    });

    testWidgets('打不开时复制链接兜底', (tester) async {
      final copied = <String>[];
      await tester.pumpWidget(
        _host(
          DetailRatingsSection(
            request: _request,
            ratings: _built(),
            onOpen: (url) async => false,
            onCopy: (url) async => copied.add(url),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('detail-ratings-douban')));
      await tester.pumpAndSettle();
      expect(copied.single, contains('search.douban.com'));
    });

    testWidgets('没有任何可打开地址时整块不渲染', (tester) async {
      await tester.pumpWidget(
        _host(
          DetailRatingsSection(
            request: const DetailRatingRequest(title: '只有标题'),
            ratings: DetailRatingRules.build(
              request: const DetailRatingRequest(title: '只有标题'),
              values: _fullValues,
            ),
          ),
        ),
      );
      // 只有豆瓣能按标题搜出地址；TMDB/IMDb/烂番茄/Metacritic 都不可点。
      expect(
        find.byKey(const ValueKey('detail-ratings-douban')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('detail-ratings-tmdb')), findsNothing);
      expect(find.byKey(const ValueKey('detail-ratings-imdb')), findsNothing);
      expect(find.byKey(const ValueKey('detail-ratings-mdblist')), findsNothing);
    });

    testWidgets('扩展外链按钮可打开 MDBList/Trakt/Letterboxd/MAL/RogerEbert 及升级直达链', (
      tester,
    ) async {
      const values = DetailRatingValues(
        rottenTomatoes: '89%',
        rottenTomatoesUrl: 'https://www.rottentomatoes.com/tv/game_of_thrones',
        metacritic: '82/100',
        metacriticUrl: 'https://www.metacritic.com/tv/game-of-thrones',
        trakt: '81%',
        traktUrl: 'https://trakt.tv/shows/game-of-thrones',
        letterboxd: '4.1/5',
        letterboxdUrl: 'https://letterboxd.com/film/example',
        myAnimeList: '8.8',
        myAnimeListUrl: 'https://myanimelist.net/anime/5114',
        rogerEbert: '3.5/4',
        rogerEbertUrl: 'https://www.rogerebert.com/reviews/example',
        mdblist: '8.6',
        mdblistUrl: 'https://mdblist.com/show/game-of-thrones',
      );
      final opened = <String>[];
      await tester.pumpWidget(
        _host(
          DetailRatingsSection(
            request: _request,
            ratings: _built(values),
            onOpen: (url) async {
              opened.add(url);
              return true;
            },
          ),
        ),
      );

      final expectations = <String, String>{
        'detail-ratings-rotten': 'https://www.rottentomatoes.com/tv/game_of_thrones',
        'detail-ratings-metacritic': 'https://www.metacritic.com/tv/game-of-thrones',
        'detail-ratings-trakt': 'https://trakt.tv/shows/game-of-thrones',
        'detail-ratings-letterboxd': 'https://letterboxd.com/film/example',
        'detail-ratings-mal': 'https://myanimelist.net/anime/5114',
        'detail-ratings-rogerebert': 'https://www.rogerebert.com/reviews/example',
        'detail-ratings-mdblist': 'https://mdblist.com/show/game-of-thrones',
      };
      for (final entry in expectations.entries) {
        await tester.tap(find.byKey(ValueKey(entry.key)));
        await tester.pump();
        expect(opened.last, entry.value, reason: entry.key);
      }
    });

    testWidgets('外链优先按 sourceOrder 排序，未在顺序中的可打开站点顺延保留', (tester) async {
      const values = DetailRatingValues(
        traktUrl: 'https://trakt.tv/shows/game-of-thrones',
        letterboxdUrl: 'https://letterboxd.com/film/example',
      );
      await tester.pumpWidget(
        _host(
          DetailRatingsSection(
            request: _request,
            ratings: _built(values),
            sourceOrder: const [
              RatingSource.mdblist,
              RatingSource.letterboxd,
              RatingSource.imdb,
            ],
          ),
        ),
      );

      final buttonKeys = tester
          .widgetList<Widget>(
            find.descendant(
              of: find.byType(DetailRatingsSection),
              matching: find.byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith('detail-ratings-') &&
                    (w.key! as ValueKey<String>).value != 'detail-ratings-section',
              ),
            ),
          )
          .map((w) => (w.key! as ValueKey<String>).value)
          .toList();
      expect(buttonKeys, [
        'detail-ratings-mdblist',
        'detail-ratings-letterboxd',
        'detail-ratings-imdb',
        'detail-ratings-tmdb',
        'detail-ratings-douban',
        'detail-ratings-rotten',
        'detail-ratings-metacritic',
        'detail-ratings-trakt',
      ]);
    });
  });

  group('共用一次查询（页面持有控制器）', () {
    testWidgets('标签与页尾各自渲染，但只发一次请求', (tester) async {
      final service = _FakeRatingService();
      final controller = DetailRatingsController(
        service: service,
        omdbApiKey: () => '',
      );
      controller.begin(_request);
      await controller.load();
      await tester.pumpWidget(
        _host(
          Column(
            children: [
              DetailRatingTags(ratings: controller.ratings, tmdbRating: 8.4),
              DetailRatingsSection(
                request: _request,
                ratings: controller.ratings,
              ),
            ],
          ),
        ),
      );

      expect(service.calls, 1, reason: '同一部作品只查一次');
      expect(find.text('豆瓣 9.4'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('detail-ratings-douban')),
        findsOneWidget,
      );
      controller.dispose();
    });

    testWidgets('换作品（幂等键变化）才重查，同一作品重建不重查', (tester) async {
      final service = _FakeRatingService();
      final controller = DetailRatingsController(
        service: service,
        omdbApiKey: () => '',
      );

      controller.begin(_request);
      expect(controller.requestKey, _request.cacheKey);
      await controller.load();
      expect(service.calls, 1);

      // 同一作品再次 begin（页面重建）不得重发请求，调用方按 requestKey 判断。
      expect(controller.requestKey, _request.cacheKey);

      controller.begin(
        const DetailRatingRequest(
          tmdbId: 1399,
          title: '另一部作品',
          mediaType: TmdbMediaType.tv,
        ),
      );
      await controller.load();
      expect(service.calls, 2);
      controller.dispose();
    });

    testWidgets('页面关闭会取消等待中的请求（不留悬挂 Timer）', (tester) async {
      final service = _FakeRatingService();
      var cancelled = 0;
      final controller = DetailRatingsController(
        service: _CountingCancelService(service, () => cancelled++),
        omdbApiKey: () => '',
      );
      controller.begin(_request);
      controller.dispose();
      expect(cancelled, 1, reason: 'dispose 必须把在途请求收掉');
    });
  });

  group('评分规则（纯逻辑）', () {
    test('TMDB 分带 /10，豆瓣一位小数，烂番茄百分比', () {
      expect(formatRating(RatingSource.tmdb, 8.4), '8.4/10');
      expect(formatRating(RatingSource.douban, 9.42), '9.4');
      expect(formatRating(RatingSource.rottenTomatoes, 8.9), '89%');
      expect(formatRating(RatingSource.metacritic, 8.2), '82/100');
      expect(formatRating(RatingSource.douban, 0), '');
    });

    test('烂番茄检索词优先英文译名，缺年份时补上', () {
      expect(
        westernSearchQuery(
          title: '权力的游戏',
          originalTitle: 'Game of Thrones',
          englishTitle: 'Game of Thrones',
          year: 2011,
        ),
        'Game of Thrones 2011',
      );
      expect(
        westernSearchQuery(title: 'Space Odyssey 1968', year: 1968),
        'Space Odyssey 1968',
      );
      expect(westernSearchQuery(title: '无间道', year: 2002), '无间道 2002');
    });

    test('OMDb 的 N/A 与 Response=false 都算没拿到', () {
      expect(parseOmdbRatings({}).isEmpty, isTrue);
      expect(
        parseOmdbRatings({'Response': 'False', 'Error': 'not found'}).isEmpty,
        isTrue,
      );
      expect(
        parseOmdbRatings({
          'Response': 'true',
          'imdbRating': 'N/A',
          'imdbVotes': 'N/A',
          'Ratings': [
            {'Source': 'Rotten Tomatoes', 'Value': 'N/A'},
          ],
          'Metascore': 'N/A',
        }).isEmpty,
        isTrue,
      );
    });

    test('OMDb 分值归一：Metascore 补 /100，投票数压缩', () {
      final parsed = parseOmdbRatings({
        'Response': 'true',
        'imdbRating': '8.4',
        'imdbVotes': '1,234,567',
        'Ratings': [
          {'Source': 'Rotten Tomatoes', 'Value': '87%'},
        ],
        'Metascore': '78',
      });
      expect(parsed.imdb, '8.4');
      expect(parsed.imdbVotes, '1.2M');
      expect(parsed.rottenTomatoes, '87%');
      expect(parsed.metacritic, '78/100');
    });

    test('外链：没有 id 的站点不构造地址（PC 端不猜 subject id）', () {
      final links = DetailRatingRules.links(
        tmdbId: 0,
        mediaType: TmdbMediaType.movie,
        imdbId: '',
        doubanTitle: '',
        westernQuery: '',
      );
      expect(links, hasLength(RatingSource.values.length));
      expect(links.every((entry) => !entry.canOpen), isTrue);
      expect(DetailRatings(entries: links).isEmpty, isTrue);
    });
  });
}
