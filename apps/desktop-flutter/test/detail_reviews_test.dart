/// 详情页影评（长评）：解析、分页语义、HTML 正文与两个视图状态。
///
/// 这里守的是实测到的几个反直觉事实（2026-12-03，movie 1292052 / tv 35588177）：
/// - 豆瓣长评**返回条数常少于请求条数**，所以 hasMore 不能按「条数 == 页长」判；
/// - 页长超上限时豆瓣返回**空数组 + total=0**，必须能与「确实没有影评」分开；
/// - 列表只给 `abstract`（截断摘要），全文在 `/review/{id}` 的 `content`（HTML）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/external_detail_meta.dart';
import 'package:webhtv_pc/core/meta_source.dart';
import 'package:webhtv_pc/ui/detail_reviews_section.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';

Map<String, Object?> _raw({
  String id = '1000369',
  String title = '十年·肖申克的救赎',
  String abstract_ = '距离斯蒂芬·金和德拉邦特们缔造这部伟大的作品已经有十年了。',
  double rating = 5,
  double max = 5,
  int useful = 18966,
  int replies = 268,
}) => {
  'id': id,
  'title': title,
  'abstract': abstract_,
  'create_time': '2005-05-12 20:44:13',
  'useful_count': useful,
  'comments_count': replies,
  'sharing_url': 'https://m.douban.com/movie/review/1000369/',
  'user': {'name': '水木丁'},
  'rating': {'value': rating, 'max': max},
};

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(1280, 950);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: child,
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('影评解析', () {
    test('字段映射：标题/摘要/作者/评分/有用/回复/链接', () {
      final page = externalReviews(
        [_raw()],
        source: MetaSourceKind.douban,
        total: 15088,
      );
      final review = page.reviews.single;
      expect(review.title, '十年·肖申克的救赎');
      expect(review.abstractText, startsWith('距离斯蒂芬·金'));
      expect(review.author, '水木丁');
      expect(review.votes, 18966);
      expect(review.replies, 268);
      expect(review.url, contains('/movie/review/1000369/'));
      expect(review.ratingHalfStars, 10);
      expect(review.ratingOutOfTen, 10);
    });

    test('标题与摘要都空的条目被跳过，不占位', () {
      final page = externalReviews(
        [_raw(title: '', abstract_: '  '), _raw(id: '2', title: '有标题')],
        source: MetaSourceKind.douban,
        total: 2,
      );
      expect(page.reviews.length, 1);
      expect(page.reviews.single.title, '有标题');
    });

    test('半星步进：3.5/5 → 7 个半星，0 分 → 未评分', () {
      expect(
        externalReviews([_raw(rating: 3.5)], source: MetaSourceKind.douban)
            .reviews
            .single
            .ratingHalfStars,
        7,
      );
      final unrated = externalReviews(
        [_raw(rating: 0)],
        source: MetaSourceKind.douban,
      ).reviews.single;
      expect(unrated.ratingHalfStars, 0);
      expect(halfStarsOf(0, 5), 0);
    });
  });

  group('分页语义', () {
    test('返回条数少于请求条数时仍然还有下一页（按 total 判，不按条数）', () {
      // 实测 count=10 只回 8 条、total=5052：按「条数 == 页长」判会在这里提前收起。
      final page = externalReviews(
        [for (var i = 0; i < 8; i++) _raw(id: '$i')],
        source: MetaSourceKind.douban,
        total: 5052,
      );
      expect(page.reviews.length, 8);
      expect(page.hasMore, isTrue);
      expect(page.nextOffset, 8);
    });

    test('翻到最后一页就收起：nextOffset 追上 total', () {
      final page = externalReviews(
        [for (var i = 0; i < 3; i++) _raw(id: '$i')],
        source: MetaSourceKind.douban,
        offset: 5049,
        total: 5052,
      );
      expect(page.hasMore, isFalse);
      expect(page.nextOffset, 5052);
    });

    test('total=0（接口降级/超页长）时不谎称还有更多', () {
      final page = externalReviews(
        const [],
        source: MetaSourceKind.douban,
        offset: 20,
        total: 0,
      );
      expect(page.isEmpty, isTrue);
      expect(page.hasMore, isFalse);
      expect(page.total, 20);
    });
  });

  group('正文 HTML → 段落', () {
    test('按 <p> 与 <br> 拆段、去标签、解码实体、折叠空白', () {
      // <br> 当一个段落断点而不是空格：正文里的换行多半是诗句/引文的排版意图，
      // 折成空格会丢掉它，折成段落只是多一段间距。
      final paragraphs = externalReviewParagraphs(
        '<div id="content"><p>第一段 &ldquo;引号&rdquo;</p>\n<p>第二段<br/>换行</p><p>   </p></div>',
      );
      expect(paragraphs, ['第一段 “引号”', '第二段', '换行']);
    });

    test('script/style 整段丢弃，图片标签不残留', () {
      final paragraphs = externalReviewParagraphs(
        '<style>p{color:red}</style><p>正文</p><p><img src="x.jpg"></p>',
      );
      expect(paragraphs, ['正文']);
    });

    test('&amp; 最后解码，避免 &amp;lt; 二次解码成 <', () {
      expect(externalReviewParagraphs('<p>&amp;lt;</p>'), ['&lt;']);
    });

    test('空正文返回空列表', () {
      expect(externalReviewParagraphs(''), isEmpty);
      expect(externalReviewParagraphs('   '), isEmpty);
    });
  });

  group('ExternalReviewsSection', () {
    testWidgets('渲染标题、星级、摘要与元信息，并提供阅读全文入口', (tester) async {
      final page = externalReviews(
        [_raw()],
        source: MetaSourceKind.douban,
        total: 15088,
      );
      await _pump(
        tester,
        ExternalReviewsSection(page: page, onOpen: (_) {}, onOpenUrl: (_) {}),
      );
      expect(find.text('十年·肖申克的救赎'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-review-abstract-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-review-rating-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-review-meta-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-review-open-0')), findsOneWidget);
      // 标题里的总数要露出来，用户才知道「加载更多」后面还有多少。
      expect(find.textContaining('15088'), findsWidgets);
    });

    testWidgets('空且未失败时整块不渲染，不留空白带', (tester) async {
      await _pump(
        tester,
        const ExternalReviewsSection(page: ExternalReviewPage()),
      );
      expect(find.byKey(const ValueKey('detail-external-reviews')), findsNothing);
    });

    testWidgets('失败态与「没有影评」分开：给重试而不是写暂无', (tester) async {
      var retried = 0;
      await _pump(
        tester,
        ExternalReviewsSection(
          page: const ExternalReviewPage(),
          failed: true,
          fallbackUrl: 'https://movie.douban.com/subject/1292052/reviews',
          onOpenUrl: (_) {},
          onRetry: () => retried++,
        ),
      );
      expect(find.byKey(const ValueKey('detail-reviews-failed')), findsOneWidget);
      expect(find.textContaining('暂无'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('detail-reviews-retry')));
      expect(retried, 1);
      expect(find.byKey(const ValueKey('detail-reviews-source')), findsOneWidget);
    });

    testWidgets('加载更多只在 hasMore 时出现', (tester) async {
      final more = externalReviews(
        [_raw()],
        source: MetaSourceKind.douban,
        total: 5000,
      );
      await _pump(tester, ExternalReviewsSection(page: more, onLoadMore: () {}));
      expect(find.byKey(const ValueKey('detail-reviews-more')), findsOneWidget);

      final last = externalReviews(
        [_raw()],
        source: MetaSourceKind.douban,
        offset: 4999,
        total: 5000,
      );
      await _pump(tester, ExternalReviewsSection(page: last, onLoadMore: () {}));
      expect(find.byKey(const ValueKey('detail-reviews-more')), findsNothing);
    });
  });

  group('ExternalReviewReader', () {
    ExternalReview sample() => externalReviews(
      [_raw()],
      source: MetaSourceKind.douban,
    ).reviews.single;

    testWidgets('正文加载成功后逐段渲染', (tester) async {
      await _pump(
        tester,
        ExternalReviewReader(
          review: sample(),
          load: () async => const ['第一段', '第二段'],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-review-paragraph-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-review-paragraph-1')), findsOneWidget);
    });

    testWidgets('正文为空时显示加载失败与重试，不显示空白正文', (tester) async {
      var attempts = 0;
      await _pump(
        tester,
        ExternalReviewReader(
          review: sample(),
          load: () async {
            attempts++;
            return const [];
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('detail-review-reader-failed')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('detail-review-reader-retry')));
      await tester.pumpAndSettle();
      expect(attempts, 2);
    });
  });
}