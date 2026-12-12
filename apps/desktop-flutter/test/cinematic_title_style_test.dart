library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/core/tmdb_detail_model.dart';
import 'package:webhtv_pc/ui/common.dart';
import 'package:webhtv_pc/ui/home_hero.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tmdb_detail_view.dart';

import 'support/test_fonts.dart';

const _fixtureCjk = 'CinematicTitleFixtureCJK';
const _title = '山海之间：The Last Frontier';
const _longTitle = '山海之间与星辰相遇：The Last Frontier Beyond the Horizon';
const _originalTitle = 'The Longest Season';
final _captureKey = GlobalKey();
late String _imageFixture;

double _contrastRatio(Color first, Color second) {
  final firstLuminance = first.computeLuminance();
  final secondLuminance = second.computeLuminance();
  final lighter = firstLuminance > secondLuminance
      ? firstLuminance
      : secondLuminance;
  final darker = firstLuminance < secondLuminance
      ? firstLuminance
      : secondLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}

Future<void> _loadTitleFonts() async {
  expectFontsAvailableOrSkip();
  await loadFixtureFonts(cjkFamily: _fixtureCjk);
  final font = await File('assets/fonts/ma-shan-zheng/MaShanZheng-Regular.ttf')
      .readAsBytes();
  final loader = FontLoader('MaShanZheng')
    ..addFont(Future.value(ByteData.sublistView(font)));
  await loader.load();

  final directory = Directory('../../.local/cinematic-titles/title-scenes');
  directory.createSync(recursive: true);
  final image = File('${directory.path}/fixture.png');
  image.writeAsBytesSync(_onePixelPng, flush: true);
  _imageFixture = image.uri.toString();
}

const _onePixelPng = <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  6,
  0,
  0,
  0,
  31,
  21,
  196,
  137,
  0,
  0,
  0,
  11,
  73,
  68,
  65,
  84,
  120,
  156,
  99,
  248,
  15,
  0,
  1,
  1,
  1,
  0,
  0,
  93,
  212,
  163,
  187,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
];

ThemeData _theme(Brightness brightness) {
  final base = buildAppTheme(brightness);
  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: _fixtureCjk),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: _fixtureCjk),
    filledButtonTheme: FilledButtonThemeData(
      style: base.filledButtonTheme.style?.copyWith(
        textStyle: WidgetStatePropertyAll(
          base.filledButtonTheme.style?.textStyle
              ?.resolve({})
              ?.copyWith(fontFamily: _fixtureCjk),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: base.outlinedButtonTheme.style?.copyWith(
        textStyle: WidgetStatePropertyAll(
          base.outlinedButtonTheme.style?.textStyle
              ?.resolve({})
              ?.copyWith(fontFamily: _fixtureCjk),
        ),
      ),
    ),
  );
}

HomeItem _homeItem({
  String title = _title,
  String subtitle = '2026 · 8.2',
  String overview = '这是一段仍使用正文默认字体的简介。',
  String? poster,
  String? backdrop,
}) => HomeItem(
  kind: HomeItemKind.recommend,
  key: title,
  title: title,
  subtitle: subtitle,
  overview: overview,
  reason: '为你推荐',
  tags: const ['剧情', '中国'],
  poster: poster,
  backdrop: backdrop,
);

TmdbDetailData _detail({
  String title = '漫长的季节：The Longest Season',
  bool artwork = false,
}) => TmdbDetailData(
  title: title,
  originalTitle: _originalTitle,
  overview: '这是一段仍使用正文默认字体的简介。',
  posterUrl: artwork ? _imageFixture : null,
  backdropUrls: artwork ? [_imageFixture] : const [],
  releaseDate: '2024-03-01',
  rating: 8.2,
);

Future<void> _pump(
  WidgetTester tester, {
  required Brightness brightness,
  required double textScale,
  required Widget child,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme(brightness),
      themeAnimationDuration: Duration.zero,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(body: child),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(
    Theme.of(tester.element(find.byType(Scaffold))).brightness,
    brightness,
  );
}

Future<void> _capture(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_captureKey),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final stage = Platform.environment['CINEMATIC_TITLES_STAGE'] ?? 'capture';
    final directory = Directory(
      '../../.local/cinematic-titles/title-scenes/$stage',
    );
    directory.createSync(recursive: true);
    File('${directory.path}/$name')
        .writeAsBytesSync(data!.buffer.asUint8List(), flush: true);
  });
}

Future<void> _pumpHome(
  WidgetTester tester, {
  required Brightness brightness,
  required double textScale,
  required double heroHeight,
  required HomeItem item,
  GlobalKey? captureKey,
}) async => _pump(
  tester,
  brightness: brightness,
  textScale: textScale,
  child: RepaintBoundary(
    key: captureKey,
    child: HomeHero(
      items: [item],
      height: heroHeight,
      onPrimary: (_) {},
      onSecondary: (_) {},
    ),
  ),
);

Future<void> _pumpDetail(
  WidgetTester tester, {
  required Brightness brightness,
  required double textScale,
  required bool artwork,
  String title = '漫长的季节：The Longest Season',
  GlobalKey? captureKey,
}) async => _pump(
  tester,
  brightness: brightness,
  textScale: textScale,
  child: RepaintBoundary(
    key: captureKey,
    child: ColoredBox(
      color: _theme(brightness).colorScheme.surface,
      child: TmdbDetailHeader(
        data: _detail(title: title, artwork: artwork),
        height: 800,
        paintImage: false,
        compactWithoutArtwork: !artwork,
        heroOverview: '这是一段仍使用正文默认字体的简介。',
      ),
    ),
  ),
);

void main() {
  setUpAll(_loadTitleFonts);

  testWidgets('Ma Shan Zheng is scoped to both title widgets only', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await _pumpHome(
      tester,
      brightness: Brightness.dark,
      textScale: 1,
      heroHeight: 650,
      item: _homeItem(),
    );
    final heroTitle = tester.widget<Text>(find.text(_title));
    expect(heroTitle.style?.fontFamily, 'MaShanZheng');
    expect(heroTitle.style?.fontWeight, FontWeight.w400);
    expect(heroTitle.style?.fontSize, inInclusiveRange(44, 52));
    expect(heroTitle.maxLines, 2);
    expect(heroTitle.overflow, TextOverflow.ellipsis);
    expect(heroTitle.semanticsLabel, _title);
    final year = tester.widget<TagChip>(
      find.ancestor(of: find.text('2026'), matching: find.byType(TagChip)),
    );
    expect(year.label, '2026');
    expect(year.emphasized, isFalse);
    final rating = tester.widget<TagChip>(
      find.ancestor(of: find.text('评分 8.2'), matching: find.byType(TagChip)),
    );
    expect(rating.label, '评分 8.2');
    expect(rating.icon, Icons.star);
    expect(rating.emphasized, isTrue);
    final metadataRow = find.byKey(const ValueKey('home-hero-metadata-row'));
    final ratingRow = find.byKey(const ValueKey('home-hero-rating-row'));
    expect(metadataRow, findsOneWidget);
    expect(ratingRow, findsOneWidget);
    expect(
      find.ancestor(of: find.text('2026'), matching: metadataRow),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('剧情'), matching: metadataRow),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('评分 8.2'), matching: ratingRow),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('评分 8.2'), matching: metadataRow),
      findsNothing,
    );

    await _pumpDetail(
      tester,
      brightness: Brightness.dark,
      textScale: 1,
      artwork: false,
    );
    final detailTitle = tester.widget<Text>(
      find.byKey(const ValueKey('tmdb-detail-title')),
    );
    expect(detailTitle.data, '漫长的季节：The Longest Season');
    expect(detailTitle.style?.fontFamily, 'MaShanZheng');
    expect(detailTitle.style?.fontWeight, FontWeight.w400);
    expect(detailTitle.style?.fontSize, inInclusiveRange(34, 42));
    expect(detailTitle.maxLines, 2);
    expect(detailTitle.overflow, TextOverflow.ellipsis);
    expect(detailTitle.semanticsLabel, '漫长的季节：The Longest Season');

    final original = tester.widget<Text>(find.text(_originalTitle));
    expect(original.style?.fontFamily, _fixtureCjk);
    expect(original.style?.fontSize, lessThan(20));
    final overview = tester.widget<Text>(
      find.byKey(const ValueKey('tmdb-detail-hero-overview')),
    );
    expect(overview.style?.fontFamily, _fixtureCjk);
    expect(overview.style?.fontSize, lessThan(20));
  });

  testWidgets(
    'homepage synopsis uses readable type and a responsive line budget',
    (tester) async {
      const synopsis =
          '阿卫是街上倒夜香的低贱少女，人人皆可践踏欺凌，只因一张酷似侯府千金的面容，意外成为公府世子陆湛的冲喜新娘。阿卫竭心勤勉，一心惜儿上位，然而满城权贵与宫廷斗争仍然接踵而来。她在家族纷争中挣扎求生，也渐渐发现自己背负着一段尘封的秘密。';

      for (final size in [
        const Size(1280, 650),
        const Size(760, 650),
        const Size(480, 650),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        await _pumpHome(
          tester,
          brightness: Brightness.dark,
          textScale: 1.15,
          heroHeight: 650,
          item: _homeItem(overview: synopsis),
        );

        final overview = tester.widget<Text>(
          find.byKey(const ValueKey('home-hero-overview')),
        );
        expect(overview.data, synopsis);
        expect(overview.style?.fontSize, 16);
        expect(overview.style?.height, 1.5);
        expect(overview.maxLines, size.width >= 900 ? 3 : 2);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('home-hero-primary')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home-hero-secondary')),
          findsOneWidget,
        );
      }

      tester.view.physicalSize = const Size(1280, 650);
      await _pumpHome(
        tester,
        brightness: Brightness.dark,
        textScale: 1,
        heroHeight: 650,
        item: _homeItem(subtitle: '继续观看 · 第08集 · 剩 12 分钟'),
      );
      expect(find.text('继续观看 · 第08集 · 剩 12 分钟'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-hero-year')), findsNothing);
      expect(find.byKey(const ValueKey('home-hero-rating')), findsNothing);
      addTearDown(tester.view.reset);
    },
  );

  testWidgets('title tint harmonizes ink with the theme primary', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    for (final brightness in [Brightness.dark, Brightness.light]) {
      await _pumpHome(
        tester,
        brightness: brightness,
        textScale: 1,
        heroHeight: 650,
        item: _homeItem(),
      );
      final heroFinder = find.text(_title);
      final heroTitle = tester.widget<Text>(heroFinder);
      final heroColors = Theme.of(tester.element(heroFinder)).colorScheme;
      expect(
        heroTitle.style?.color,
        Color.lerp(heroColors.onSurface, heroColors.primary, 0.42),
      );
      expect(
        _contrastRatio(heroTitle.style!.color!, heroColors.surface),
        greaterThanOrEqualTo(4.5),
      );

      await _pumpDetail(
        tester,
        brightness: brightness,
        textScale: 1,
        artwork: false,
      );
      final detailFinder = find.byKey(const ValueKey('tmdb-detail-title'));
      final detailTitle = tester.widget<Text>(detailFinder);
      final detailColors = Theme.of(tester.element(detailFinder)).colorScheme;
      expect(
        detailTitle.style?.color,
        Color.lerp(detailColors.onSurface, detailColors.primary, 0.42),
      );
      expect(
        _contrastRatio(detailTitle.style!.color!, detailColors.surface),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  testWidgets('captures cinematic title scenes in fixed-size themes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const synopsis =
        '阿卫是街上倒夜香的低贱少女，人人皆可践踏欺凌，只因一张酷似侯府千金的面容，意外成为公府世子陆湛的冲喜新娘。她努力在宫廷权贵的争斗中求生，也渐渐发现自己背负着一段尘封的秘密。';
    await _pumpHome(
      tester,
      brightness: Brightness.dark,
      textScale: 1,
      heroHeight: 650,
      item: _homeItem(overview: synopsis),
      captureKey: _captureKey,
    );
    await _capture(tester, 'home-information-dark-1280x650.png');
    for (final brightness in [Brightness.dark, Brightness.light]) {
      await _pumpDetail(
        tester,
        brightness: brightness,
        textScale: 1,
        artwork: false,
        captureKey: _captureKey,
      );
      final name = brightness == Brightness.dark ? 'dark' : 'light';
      await _capture(tester, 'detail-noart-$name-1280x800.png');
    }
  });

  testWidgets(
    'long titles remain bounded across width, scale and artwork modes',
    (tester) async {
      for (final width in [1280.0, 800.0]) {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        for (final brightness in [Brightness.dark, Brightness.light]) {
          for (final textScale in [1.0, 1.5]) {
            for (final mode in ['poster', 'backdrop', 'noart']) {
              await _pumpHome(
                tester,
                brightness: brightness,
                textScale: textScale,
                heroHeight: 700,
                item: _homeItem(
                  title: _longTitle,
                  poster: mode == 'poster' ? _imageFixture : null,
                  backdrop: mode == 'backdrop' ? _imageFixture : null,
                ),
              );
              expect(
                tester.takeException(),
                isNull,
                reason: 'home $width $brightness $textScale $mode',
              );
              final title = tester.widget<Text>(find.text(_longTitle));
              expect(title.maxLines, 2);
              expect(title.overflow, TextOverflow.ellipsis);
              expect(title.semanticsLabel, _longTitle);
              expect(title.style?.fontSize, inInclusiveRange(44, 52));

              await _pumpDetail(
                tester,
                brightness: brightness,
                textScale: textScale,
                artwork: mode != 'noart',
                title: _longTitle,
              );
              expect(
                tester.takeException(),
                isNull,
                reason: 'detail $width $brightness $textScale $mode',
              );
              final detailTitle = tester.widget<Text>(
                find.byKey(const ValueKey('tmdb-detail-title')),
              );
              expect(detailTitle.maxLines, 2);
              expect(detailTitle.overflow, TextOverflow.ellipsis);
              expect(detailTitle.semanticsLabel, _longTitle);
              expect(detailTitle.style?.fontSize, inInclusiveRange(34, 42));
            }
          }
        }
      }
    },
  );
}
