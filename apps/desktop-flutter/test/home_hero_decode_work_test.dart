import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/ui/home_backdrop.dart';
import 'package:webhtv_pc/ui/home_hero.dart';
import 'package:webhtv_pc/ui/theme.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  ImageCache createImageCache() => _CountingCache();
}

// 保留 Flutter 的 pending/live/LRU 行为，只把缓存未命中时的文件读取换成可控帧。
class _CountingCache extends ImageCache {
  late ui.Image frame;
  final pending = <Object, Completer<ImageInfo>>{};
  final resolves = <Object>[];
  final loads = <Object>[];

  @override
  ImageStreamCompleter? putIfAbsent(
    Object key,
    ImageStreamCompleter Function() loader, {
    ImageErrorListener? onError,
  }) {
    resolves.add(key);
    return super.putIfAbsent(key, () {
      loads.add(key);
      return OneFrameImageStreamCompleter(
        pending[key]?.future ?? Future.value(ImageInfo(image: frame.clone())),
      );
    }, onError: onError);
  }
}

Widget _page(
  List<HomeItem> items, {
  bool showBackdrop = true,
  ValueNotifier<String?>? presented,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.dark),
  home: Scaffold(
    body: Stack(
      children: [
        if (showBackdrop)
          HomeBackdrop(
            items: items,
            index: 0,
            onFirstFrame: (item) => presented?.value = item.key,
          ),
        HomeHero(
          items: items,
          presentedItemKey: presented,
          height: 600,
          paintImage: false,
          onPrimary: (_) {},
          onSecondary: (_) {},
        ),
      ],
    ),
  ),
);

void main() {
  final cache = _Binding().imageCache as _CountingCache;
  final files = [
    for (var i = 0; i < 5; i++) FileImage(File('hero-$i.png').absolute),
  ];
  final items = [
    for (var i = 0; i < files.length; i++)
      HomeItem(
        kind: HomeItemKind.recommend,
        key: 'hero-$i',
        title: '推荐$i',
        backdrop: files[i].file.uri.toString(),
      ),
  ];

  Future<void> setupFrame(WidgetTester tester) async {
    cache.clear();
    cache.clearLiveImages();
    cache.frame = (await tester.runAsync(() => createTestImage()))!;
    addTearDown(cache.frame.dispose);
    cache.resolves.clear();
    cache.loads.clear();
    cache.pending.clear();
  }

  for (final leave in [false, true]) {
    testWidgets('首图未呈现时只有当前图加载，邻图不抢解码（提前离开=$leave）', (tester) async {
      await setupFrame(tester);
      final presented = ValueNotifier<String?>(null);
      addTearDown(presented.dispose);
      final gate = cache.pending[files.first] = Completer<ImageInfo>();
      await tester.pumpWidget(_page(items, presented: presented));
      await tester.pump();
      expect(cache.loads, [files.first]);
      expect(presented.value, isNull);
      if (leave) await tester.pumpWidget(const SizedBox.shrink());
      gate.complete(ImageInfo(image: cache.frame.clone()));
      await tester.pump();
      await tester.pump();
      if (leave) {
        expect(cache.loads, [files.first]);
      } else {
        expect(presented.value, items.first.key);
        final targets = [files[0], files[1], files[4], files[2]];
        expect(cache.loads, unorderedEquals(targets));
        expect(cache.resolves, unorderedEquals(targets));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final warm in [false, true]) {
    testWidgets('背景层已经取图时不重复预热当前图，仍预热前后图和本地 +2（热缓存=$warm）', (tester) async {
      await setupFrame(tester);
      if (warm) {
        await tester.pumpWidget(_page(items));
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        cache.resolves.clear();
        cache.loads.clear();
      }

      await tester.pumpWidget(_page(items));
      final targets = [files[0], files[1], files[4], files[2]];
      expect(cache.loads, warm ? isEmpty : unorderedEquals(targets));
      expect(cache.resolves, unorderedEquals(targets));
      await tester.pump();
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('没有背景层时仍立即预热，换图后原 URL 被移除再失效也能重载', (tester) async {
    await setupFrame(tester);
    final original = items.first;
    final other = original.copyWith(backdrop: items[1].backdrop);
    await tester.pumpWidget(_page([original], showBackdrop: false));
    expect(cache.loads, [files.first]);
    await tester.pumpWidget(_page([other], showBackdrop: false));
    expect(cache.loads, [files.first, files[1]]);
    expect(cache.evict(files.first), isTrue);
    await tester.pumpWidget(_page([original], showBackdrop: false));
    expect(cache.loads, [files.first, files[1], files.first]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('纯海报按显示的解码宽度只加载一次，换成同址横图仍加载原图', (tester) async {
    await setupFrame(tester);
    final poster = HomeItem(
      kind: HomeItemKind.recommend,
      key: items.first.key,
      title: items.first.title,
      poster: items.first.backdrop,
    );
    await tester.pumpWidget(_page([poster], showBackdrop: false));
    final displayed = tester.widget<Image>(find.byType(Image)).image;
    expect(displayed, isA<ResizeImage>());
    final key = await displayed.obtainKey(ImageConfiguration.empty);
    expect(cache.loads, [key]);
    await tester.pumpWidget(_page([items.first], showBackdrop: false));
    expect(cache.loads, [key, files.first]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
