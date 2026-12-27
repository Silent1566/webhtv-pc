import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:canvas_danmaku/scroll_danmaku_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';
import 'package:webhtv_pc/ui/danmaku_engine_view.dart';
import 'package:webhtv_pc/ui/danmaku_rich_preview.dart';
import 'package:webhtv_pc/ui/danmaku_rich_tracks.dart';

import 'support/test_fonts.dart';

const boundary = ValueKey('rich-viewport');
const rich = DanmakuStyle(
  richStyleEnabled: true,
  richStyleRatio: 100,
  richStyleStrength: DanmakuRichStrength.still,
  opacity: 1,
  scrollDurationMs: 4000,
  areaRatio: 1,
);
const cyan = DanmakuItem(timeMs: 0, text: '前方高能', color: 0xff55eef9);
const pink = DanmakuItem(timeMs: 0, text: '太甜了\u200a♡528', color: 0xffff55aa);

Future<void> show(
  WidgetTester tester,
  List<DanmakuItem> items, {
  List<DanmakuItem> live = const [],
  DanmakuStyle style = rich,
  double rate = 1,
  bool playing = true,
  bool held = false,
  int position = 0,
  int? seek,
  bool reduce = false,
  double width = 640,
}) async {
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(disableAnimations: reduce),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: boundary,
            child: SizedBox(
              width: width,
              height: 360,
              child: DanmakuEngineView(
                items: items,
                liveItems: live,
                style: style,
                rate: rate,
                fontFamily: 'FixtureCJK',
                playing: playing,
                held: held,
                position: Duration(milliseconds: position),
                seek: seek == null
                    ? null
                    : (revision: 1, target: Duration(milliseconds: seek)),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<ByteData> _capture(WidgetTester tester, {String? name}) async {
  final target = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(boundary),
  );
  return (await tester.runAsync(() async {
    final image = await target.toImage();
    try {
      if (name != null) {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final path = File('../../.tools/danmaku-rich-$name.png');
        await path.parent.create(recursive: true);
        await path.writeAsBytes(bytes!.buffer.asUint8List());
      }
      return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      image.dispose();
    }
  }))!;
}

Future<({int left, int bottom, int pixels, int white})> frame(
  WidgetTester tester, {
  String? name,
}) async {
  final data = await _capture(tester, name: name);
  var left = 640, bottom = 0, pixels = 0, white = 0;
  for (var i = 0; i < data.lengthInBytes; i += 4) {
    if (data.getUint8(i + 3) < 64) continue;
    final x = (i ~/ 4) % 640;
    if (x < left) left = x;
    bottom = i ~/ (640 * 4);
    pixels++;
    if (data.getUint8(i) > 235 &&
        data.getUint8(i + 1) > 235 &&
        data.getUint8(i + 2) > 235) {
      white++;
    }
  }
  return (left: left, bottom: bottom, pixels: pixels, white: white);
}

void main() {
  setUpAll(() => loadFixtureFonts());

  testWidgets('从未启动引擎时卸载也不应创建时钟', (tester) async {
    await show(tester, const [], style: rich.copyWith(enabled: false));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续慢帧只降级动效，减少动画时静止，微动限一条且增强和幻彩限两条', (tester) async {
    const items = [cyan, cyan, cyan];
    for (final strength in DanmakuRichStrength.values.skip(1)) {
      final style = rich.copyWith(richStyleStrength: strength);
      await show(tester, items, style: style);
      await tester.pump(const Duration(milliseconds: 1200));
      final moving = await _capture(tester, name: strength.name);
      await show(tester, items, style: style, reduce: true);
      final still = await _capture(tester);
      final changed = <int>{};
      for (var i = 0; i < still.lengthInBytes; i += 4) {
        if (moving.getUint32(i) != still.getUint32(i)) {
          changed.add((i / (640 * 4 * 40.5)).floor());
        }
      }
      expect(
        changed,
        strength == DanmakuRichStrength.local ? {0} : {0, 1},
        reason: strength.name,
      );
      await show(tester, items, style: style);
      await tester.pump(const Duration(milliseconds: 33));
      await tester.pump(const Duration(milliseconds: 33));
      final slow = await _capture(tester);
      await show(tester, items, style: style, held: true);
      final held = await _capture(tester);
      await show(tester, items, style: style, reduce: true);
      final frozen = await _capture(tester);
      int digest(ByteData data) => Object.hashAll(data.buffer.asUint32List());
      expect(digest(slow), digest(frozen));
      expect(digest(slow), digest(held));
      expect(digest(slow), isNot(digest(still)));
      await show(tester, const []);
    }
  });

  testWidgets('窗口收窄为零时关闭特效，恢复后正常投放普通滚动', (tester) async {
    const items = [DanmakuItem(timeMs: 1000, text: '恢复')];
    final plain = rich.copyWith(richStyleEnabled: false);
    await show(tester, items);
    await show(tester, items, width: 0);
    await show(tester, items, width: 0, style: plain);
    await show(tester, items, style: plain);
    await show(tester, items, style: plain, position: 1000);
    await tester.pump(const Duration(seconds: 2));
    expect((await frame(tester)).pixels, greaterThan(0));
  });

  testWidgets('预览使用真实绘制，动态效果可关闭，带框比例独立于强度', (tester) async {
    Future<void> preview(DanmakuStyle style, {bool reduce = false}) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: RepaintBoundary(
                key: boundary,
                child: SizedBox(
                  width: 640,
                  child: DanmakuRichPreview(
                    style: style,
                    fontFamily: 'FixtureCJK',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    await preview(rich);
    final still = await frame(tester);
    expect(still.white, greaterThan(50));
    expect(tester.binding.hasScheduledFrame, isFalse);
    final moving = rich.copyWith(
      richStyleStrength: DanmakuRichStrength.prism,
      prismRandom: true,
      prismEffectMask: 7,
    );
    await preview(moving);
    expect(tester.binding.hasScheduledFrame, isTrue);
    final a = await frame(tester);
    await tester.pump(const Duration(milliseconds: 2100));
    expect(await frame(tester), isNot(a));
    await preview(moving, reduce: true);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    final frozen = await frame(tester);
    expect(frozen.white, greaterThan(50));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(await frame(tester), frozen);
    await preview(rich.copyWith(richStyleRatio: 0));
    expect((await frame(tester)).white, lessThan(still.white));
    await preview(
      rich.copyWith(
        richStyleRatio: 0,
        richStyleStrength: DanmakuRichStrength.local,
      ),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('仅改变透明度或速度不会让在途条目跳到刚空出的轨道', (tester) async {
    const items = [
      cyan,
      DanmakuItem(timeMs: 500, text: '后发的短句', color: 0xff7733aa),
    ];
    await show(tester, items);
    await tester.pump(const Duration(milliseconds: 500));
    await show(tester, items, position: 500);
    await tester.pump(const Duration(milliseconds: 3550));
    final bottom = (await frame(tester)).bottom;
    expect(bottom, greaterThan(41));
    await show(
      tester,
      items,
      position: 500,
      playing: false,
      style: rich.copyWith(opacity: .9, scrollDurationMs: 8000),
    );
    expect((await frame(tester)).bottom, closeTo(bottom, 1));
  });

  testWidgets('开关切换在途弹幕不重发，框和徽标替换原始标记，关闭还原', (tester) async {
    const items = [
      cyan,
      pink,
      DanmakuItem(timeMs: 0, text: '精彩\u200a🔥3.9k'),
      DanmakuItem(timeMs: 0, text: '一起看星空', color: 0xff9d59df),
      DanmakuItem(timeMs: 0, text: '普通弹幕'),
    ];
    final plain = rich.copyWith(richStyleEnabled: false);
    await show(tester, items, style: plain);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 2));
    final before = await frame(tester, name: 'plain');
    await show(tester, items);
    final styled = await frame(tester, name: 'on');
    expect(styled.pixels, greaterThan(before.pixels * 1.4));
    expect(styled.bottom, greaterThan(before.bottom));
    final engine = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<ScrollDanmakuPainter>()
        .single;
    expect(engine.danmakuItems, isEmpty);
    await show(tester, items, style: plain);
    expect(engine.danmakuItems, hasLength(items.length));
    expect(
      engine.danmakuItems.map((entry) => entry.yPosition).toSet(),
      hasLength(items.length),
    );
    expect((await frame(tester)).left, closeTo(before.left, 2));
  });

  testWidgets('滚动和动效共用暂停、卡顿、倍速时钟，seek 不补发旧帧', (tester) async {
    const items = [cyan];
    await show(tester, items);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 1));
    final start = await frame(tester);
    expect(start.white, greaterThan(50));
    await show(tester, items, playing: false);
    await tester.pump(const Duration(seconds: 3));
    expect(await frame(tester), start);
    await show(tester, items, held: true);
    await tester.pump(const Duration(seconds: 1));
    expect(await frame(tester), start);
    await show(tester, items, rate: 2);
    await tester.pump(const Duration(milliseconds: 500));
    final fast = await frame(tester);
    expect(start.left - fast.left, closeTo(640 - start.left, 4));
    await show(tester, items, seek: 5000, position: 5000);
    expect((await frame(tester)).pixels, 0);
  });

  testWidgets('直播与点播共享行数和同屏上限；窗口裁剪后同一条不重复投放', (tester) async {
    const items = [pink];
    for (final style in [
      rich.copyWith(maxTracks: 1),
      rich.copyWith(maxOnScreen: 1),
    ]) {
      await show(tester, items, live: [cyan], style: style);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(seconds: 1));
      final single = await frame(tester);
      expect(single.pixels, greaterThan(3500));
      expect(single.bottom, lessThan(42));
      await show(tester, items, style: style);
      await show(tester, items, live: [cyan], style: style);
      expect(await frame(tester), single);
      await show(tester, const []);
      expect((await frame(tester)).pixels, 0);
    }
  });

  testWidgets('暂停修改行距并开启特效，只保留一个通道，关掉滚动立即清屏', (tester) async {
    const items = [cyan];
    final plain = rich.copyWith(richStyleEnabled: false);
    await show(tester, items, style: plain);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(seconds: 2));
    await show(tester, items, style: plain, playing: false);
    await show(
      tester,
      items,
      style: rich.copyWith(lineSpacing: 1.7),
      playing: false,
    );
    final paint = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter);
    expect(paint.whereType<RichDanmakuPainter>().single.tracks.length, 1);
    expect(
      paint.whereType<ScrollDanmakuPainter>().single.danmakuItems,
      isEmpty,
    );
    await show(
      tester,
      items,
      style: rich.copyWith(showScroll: false),
      playing: false,
    );
    expect((await frame(tester)).pixels, 0);
  });

  testWidgets('拒绝比前条长且会追尾的弹幕，短弹幕可以安全复用同一行', (tester) async {
    const items = [
      cyan,
      DanmakuItem(timeMs: 1000, text: '这条很长的弹幕会在完全离开画面之前追上前面的弹幕'),
      DanmakuItem(timeMs: 1000, text: '好'),
    ];
    final style = rich.copyWith(maxTracks: 1);
    await show(tester, items, style: style);
    await tester.pump(const Duration(seconds: 1));
    await show(tester, items, style: style, position: 1000);
    final paint = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter);
    expect(paint.whereType<RichDanmakuPainter>().single.tracks.items, [
      cyan,
      items.last,
    ]);
    await tester.pump(const Duration(seconds: 4));
    expect((await frame(tester)).pixels, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
