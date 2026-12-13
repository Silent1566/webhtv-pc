import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/home_feed.dart';
import 'package:webhtv_pc/ui/home_hero.dart';
import 'package:webhtv_pc/ui/home_backdrop.dart';
import 'package:webhtv_pc/ui/theme.dart';

void main() {
  testWidgets('共用背景图的不同作品仍各自从首帧开始计时', (tester) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const Color(0xff456789), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = (await tester.runAsync(() => picture.toImage(1280, 720)))!;
    picture.dispose();
    const url = 'https://frame.invalid/shared.png';
    final stream = OneFrameImageStreamCompleter(
      Future.value(ImageInfo(image: image)),
    );
    final handle = stream.keepAlive();
    PaintingBinding.instance.imageCache.putIfAbsent(
      const NetworkImage(url),
      () => stream,
    );
    final selected = ValueNotifier(0);
    final presented = ValueNotifier<String?>(null);
    final indices = <int>[];
    final items = [
      for (var i = 0; i < 3; i++)
        HomeItem(
          kind: HomeItemKind.recommend,
          key: 'shared-$i',
          title: '共图推荐$i',
          backdrop: url,
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: Stack(
            children: [
              ValueListenableBuilder<int>(
                valueListenable: selected,
                builder: (_, index, _) => HomeBackdrop(
                  items: items,
                  index: index,
                  onFirstFrame: (item) => presented.value = item.key,
                ),
              ),
              HomeHero(
                items: items,
                height: 600,
                paintImage: false,
                presentedItemKey: presented,
                onPrimary: (_) {},
                onSecondary: (_) {},
                onIndexChanged: (i) {
                  indices.add(i);
                  selected.value = i;
                },
              ),
            ],
          ),
        ),
      ),
    );
    try {
      await tester.pump();
      await tester.pump();
      expect(presented.value, 'shared-0');
      await tester.pump(homeHeroInterval);
      await tester.pump();
      await tester.pump();
      expect(indices, [1]);
      expect(presented.value, 'shared-1');
      await tester.pump(homeHeroInterval);
      await tester.pump();
      await tester.pump();
      expect(indices, [1, 2]);
      expect(presented.value, 'shared-2');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      handle.dispose();
      selected.dispose();
      presented.dispose();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
  });
  testWidgets('图片首帧慢到达时每张仍有完整停留时间，不追赶计时跳张', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const Color(0xff345678), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = (await tester.runAsync(() => picture.toImage(1280, 720)))!;
    picture.dispose();
    final frames = List.generate(3, (_) => Completer<ImageInfo>());
    final handles = <ImageStreamCompleterHandle>[];
    final items = [
      for (var i = 0; i < 3; i++)
        HomeItem(
          kind: HomeItemKind.recommend,
          key: 'frame-$i',
          title: '推荐$i',
          backdrop: 'https://frame.invalid/$i.png',
        ),
    ];
    for (var i = 0; i < items.length; i++) {
      final stream = OneFrameImageStreamCompleter(frames[i].future);
      handles.add(stream.keepAlive());
      PaintingBinding.instance.imageCache.putIfAbsent(
        NetworkImage(items[i].backdrop!),
        () => stream,
      );
    }
    final indices = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: HomeHero(
            items: items,
            height: 600,
            onPrimary: (_) {},
            onSecondary: (_) {},
            onIndexChanged: indices.add,
          ),
        ),
      ),
    );
    try {
      await tester.pump(const Duration(seconds: 10));
      expect(indices, isEmpty, reason: '首帧未画出时不能先消耗8秒停留时间');
      frames[0].complete(ImageInfo(image: image.clone()));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 7));
      expect(indices, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(indices, [1]);
      await tester.pump(const Duration(seconds: 10));
      expect(indices, [1], reason: '第二张仍在等图片时不能切到第三张');
      frames[1].complete(ImageInfo(image: image.clone()));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 7));
      expect(indices, [1]);
      await tester.pump(const Duration(seconds: 1));
      expect(indices, [1, 2]);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      for (final f in frames) {
        if (!f.isCompleted) f.complete(ImageInfo(image: image.clone()));
      }
      await tester.pump();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      for (final handle in handles) {
        handle.dispose();
      }
      image.dispose();
    }
  });
}
