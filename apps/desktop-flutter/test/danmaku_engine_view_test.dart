import 'package:canvas_danmaku/canvas_danmaku.dart' as engine;
import 'package:canvas_danmaku/scroll_danmaku_painter.dart';
import 'package:canvas_danmaku/special_danmaku_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';
import 'package:webhtv_pc/ui/danmaku_engine_view.dart';

void main() {
  realEngineContractTests();
  DanmakuItem item(
    int timeMs,
    String text, {
    DanmakuType type = DanmakuType.scroll,
  }) => DanmakuItem(timeMs: timeMs, text: text, type: type);

  group('投放游标', () {
    test('按播放位置投放，每条只投一次', () {
      final cursor = DanmakuEmitCursor(
        items: [item(3000, 'c'), item(1000, 'a'), item(2000, 'b')],
      );
      expect(cursor.advanceTo(500).map((e) => e.text), isEmpty);
      expect(cursor.advanceTo(1000).map((e) => e.text), ['a']);
      expect(cursor.advanceTo(1200).map((e) => e.text), isEmpty);
      expect(cursor.advanceTo(2500).map((e) => e.text), ['b']);
      expect(cursor.advanceTo(3000).map((e) => e.text), ['c']);
      expect(cursor.pendingCount, 0);
    });

    test('明显倒退（拖动）重新定位，不补发中间那段', () {
      final cursor = DanmakuEmitCursor(
        items: [
          item(1000, 'a'),
          item(2000, 'b'),
          item(3000, 'c'),
          item(4000, 'd'),
        ],
      );
      expect(cursor.advanceTo(3500).map((e) => e.text), ['a', 'b', 'c']);
      expect(cursor.advanceTo(500).map((e) => e.text), isEmpty);
      expect(cursor.advanceTo(2500).map((e) => e.text), ['a', 'b']);
    });

    test('小幅位置抖动不触发重新定位', () {
      final cursor = DanmakuEmitCursor(
        items: [item(1000, 'a'), item(2000, 'b')],
      );
      expect(cursor.advanceTo(1600).map((e) => e.text), ['a']);
      expect(cursor.advanceTo(1400).map((e) => e.text), isEmpty);
      expect(cursor.advanceTo(2000).map((e) => e.text), ['b']);
    });

    test('换集：reset 到当前位置，不补发之前的弹幕', () {
      final cursor = DanmakuEmitCursor(items: [item(1000, 'a')]);
      expect(cursor.advanceTo(5000).map((e) => e.text), ['a']);
      cursor.reset([item(1000, 'x'), item(4000, 'y')], positionMs: 3000);
      expect(cursor.advanceTo(3100).map((e) => e.text), isEmpty);
      expect(cursor.advanceTo(4100).map((e) => e.text), ['y']);
    });
  });

  group('选项映射', () {
    test('字号、透明度、区域、时长、隐藏开关逐一对应', () {
      const style = DanmakuStyle(
        opacity: 0.8,
        textScale: 1.0,
        areaRatio: 0.5,
        strokeWidth: 1.2,
        scrollDurationMs: 20000,
        fixedDurationMs: 4000,
        showTop: false,
      );
      final option = danmakuOptionFor(style);
      expect(option.fontSize, 25);
      expect(option.opacity, 0.8);
      expect(option.area, 0.5);
      expect(option.strokeWidth, 1.2);
      expect(option.duration, 20);
      expect(option.staticDuration, 4);
      expect(option.hideTop, isTrue);
      expect(option.hideBottom, isFalse);
    });

    test('字重必须是 FontWeight.values 的下标，而不是 CSS 字重', () {
      final option = danmakuOptionFor(const DanmakuStyle());
      // 传 400 会让引擎在 generateParagraph 里 RangeError（真机上表现是「一条都不出」）。
      expect(option.fontWeight, 3, reason: '3 = FontWeight.w400');
      expect(option.fontWeight, lessThan(FontWeight.values.length));
      expect(FontWeight.values[option.fontWeight], FontWeight.w400);
    });

    test('maps Android typography, layout and special visibility', () {
      const style = DanmakuStyle(
        textBold: true,
        lineSpacing: 1.6,
        massiveMode: true,
        safeArea: false,
        showReverse: false,
        showSpecial: false,
      );
      final option = danmakuOptionFor(style, fontFamily: 'Demo');
      expect(FontWeight.values[option.fontWeight], FontWeight.w700);
      expect(option.fontFamily, 'Demo');
      expect(option.lineHeight, 1.6);
      expect(option.massiveMode, isTrue);
      expect(option.safeArea, isFalse);
      expect(option.hideSpecial, isTrue);
    });

    test('maps original, white and colorful content', () {
      const source = DanmakuItem(timeMs: 0, text: 'red', color: 0xffff0000);
      final original = danmakuContentFor(source);
      expect(original.color, const Color(0xffff0000));
      expect(original.isColorful, isFalse);
      final white = danmakuContentFor(
        source,
        colorMode: DanmakuColorMode.white,
      );
      expect(white.color, Colors.white);
      expect(white.isColorful, isFalse);
      final colorful = danmakuContentFor(
        source,
        colorMode: DanmakuColorMode.colorful,
      );
      expect(colorful.color, original.color);
      expect(colorful.isColorful, isTrue);
    });

    test('倍速按比例缩短滚动时长，非法倍速按 1x', () {
      expect(danmakuOptionFor(const DanmakuStyle(), rate: 2).duration, 10);
      expect(danmakuOptionFor(const DanmakuStyle(), rate: 0).duration, 20);
    });
  });

  group('类型映射', () {
    test('常规三种类型与引擎对应，反向和定位走动画通道', () {
      expect(
        danmakuItemTypeFor(DanmakuType.scroll),
        engine.DanmakuItemType.scroll,
      );
      expect(
        danmakuItemTypeFor(DanmakuType.reverse),
        engine.DanmakuItemType.special,
      );
      expect(
        danmakuItemTypeFor(DanmakuType.special),
        engine.DanmakuItemType.special,
      );
      expect(danmakuItemTypeFor(DanmakuType.top), engine.DanmakuItemType.top);
      expect(
        danmakuItemTypeFor(DanmakuType.bottom),
        engine.DanmakuItemType.bottom,
      );
    });
  });
}

DanmakuItem item(int timeMs, String text) =>
    DanmakuItem(timeMs: timeMs, text: text);

Future<void> show(
  WidgetTester tester, {
  required List<DanmakuItem> items,
  int positionMs = 0,
  DanmakuStyle style = const DanmakuStyle(),
  bool playing = true,
  bool held = false,
  bool seeking = false,
  ({int revision, Duration target})? seek,
  double rate = 1,
  List<DanmakuItem> live = const [],
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: SizedBox.expand(
        child: DanmakuEngineView(
          items: items,
          position: Duration(milliseconds: positionMs),
          style: style,
          playing: playing,
          held: held,
          seeking: seeking,
          seek: seek,
          rate: rate,
          liveItems: live,
        ),
      ),
    ),
  );
  await tester.pump();
}

ScrollDanmakuPainter painter(WidgetTester tester) => tester
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((widget) => widget.painter)
    .whereType<ScrollDanmakuPainter>()
    .single;

List<String> texts(WidgetTester tester) =>
    painter(tester).danmakuItems.map((entry) => entry.content.text).toList();

List<engine.SpecialDanmakuContentItem> effects(WidgetTester tester) => tester
    .widgetList<CustomPaint>(find.byType(CustomPaint))
    .map((widget) => widget.painter)
    .whereType<SpecialDanmakuPainter>()
    .single
    .danmakuItems
    .where((entry) => !entry.expired)
    .map((entry) => entry.content as engine.SpecialDanmakuContentItem)
    .toList();

void realEngineContractTests() {
  testWidgets('reverse can remain enabled when scroll is off', (tester) async {
    await show(
      tester,
      items: [
        const DanmakuItem(
          timeMs: 0,
          text: 'reverse',
          type: DanmakuType.reverse,
        ),
        item(0, 'scroll'),
      ],
      style: const DanmakuStyle(showScroll: false, showSpecial: false),
    );
    expect(texts(tester), isEmpty);
    final reverse = effects(tester).single;
    expect(reverse.text, 'reverse');
    expect(reverse.translateXTween.begin, isNegative);
    expect(reverse.translateXTween.end, 1);
    expect(reverse.duration, 20000);
  });

  testWidgets('高级弹幕按源坐标、透明度、旋转和播放速度投放', (tester) async {
    final entry = parseDanmakuTextLine(
      '[0,7,36,16711680][336,219,"0-1",4,"move",30,0,0.8,0.6,2000,500,1]',
    )!;
    await show(
      tester,
      items: [entry],
      rate: 2,
      style: const DanmakuStyle(textScale: 1.5, showReverse: false),
    );
    final effect = effects(tester).single;
    expect(effect.extra, same(entry));
    expect(effect.text, 'move');
    expect(effect.fontSize, 54);
    expect(effect.color, const Color(0xffff0000));
    expect(effect.duration, 2000);
    expect(effect.translationDuration, 1000);
    expect(effect.translationStartDelay, 250);
    expect(effect.translateXTween.begin, 0.5);
    expect(effect.translateXTween.end, 0.8);
    expect(effect.translateYTween.begin, 0.5);
    expect(effect.translateYTween.end, 0.6);
    expect(effect.alphaTween!.transform(0.5), 0.5);
    expect(effect.rotateZ, closeTo(0.5236, 0.001));
    expect(texts(tester), isEmpty);
  });

  testWidgets('反向与高级弹幕独立开关、共享同屏额度，切集不残留', (tester) async {
    final items = [
      parseDanmakuTextLine('[0,6,25,1]left')!,
      parseDanmakuTextLine('[1,7,25,1][0.2,0.2,"1-1",4,"here"]')!,
      item(1100, 'overflow'),
    ];
    const style = DanmakuStyle(maxOnScreen: 2);
    await show(tester, items: items, style: style);
    await show(tester, items: items, positionMs: 1100, style: style);
    expect(effects(tester).map((entry) => entry.text), ['left', 'here']);
    expect(texts(tester), isEmpty);
    await show(
      tester,
      items: items,
      positionMs: 1100,
      style: style.copyWith(showReverse: false),
    );
    expect(effects(tester).single.text, 'here');
    await show(tester, items: [item(0, 'new')]);
    expect(effects(tester), isEmpty);
    expect(texts(tester), ['new']);
  });

  testWidgets('暂停冻结动画，拖动清除旧条目且恢复时只投目标', (tester) async {
    final items = [
      parseDanmakuTextLine('[0,6,25,1]reverse')!,
      parseDanmakuTextLine('[0.1,7,25,1][0.2,0.2,"1-0",2,"old"]')!,
      parseDanmakuTextLine('[1,7,25,1][0.2,0.2,1,2,"gap"]')!,
      parseDanmakuTextLine('[5,7,25,1][0.2,0.2,1,2,"target"]')!,
    ];
    await show(tester, items: items);
    await show(tester, items: items, positionMs: 100);
    await tester.pump(const Duration(milliseconds: 16));
    await show(tester, items: items, positionMs: 100, playing: false);
    await tester.pump(const Duration(seconds: 4));
    expect(effects(tester).map((e) => e.text), ['reverse', 'old']);
    const seek = (revision: 1, target: Duration(seconds: 5));
    await show(
      tester,
      items: items,
      positionMs: 100,
      seek: seek,
      seeking: true,
    );
    expect(effects(tester), isEmpty);
    await show(tester, items: items, positionMs: 5000, seek: seek, held: true);
    expect(effects(tester), isEmpty);
    await show(tester, items: items, positionMs: 5000, seek: seek);
    expect(effects(tester).single.text, 'target');
  });

  testWidgets('反向遵守行数限制，关闭高级弹幕不清除反向', (tester) async {
    final items = [
      parseDanmakuTextLine('[0,6,25,1]first')!,
      parseDanmakuTextLine('[0.1,6,25,1]blocked')!,
      parseDanmakuTextLine('[0.2,7,25,1][0.1,0.3,1,4,"special"]')!,
    ];
    const style = DanmakuStyle(maxTracks: 1);
    await show(tester, items: items, style: style);
    await show(tester, items: items, positionMs: 200, style: style);
    expect(effects(tester).map((e) => e.text), ['first', 'special']);
    await show(
      tester,
      items: items,
      positionMs: 200,
      playing: false,
      style: style.copyWith(showSpecial: false),
    );
    expect(effects(tester).single.text, 'first');
  });

  testWidgets('高密度定位动画不能无限申请纹理或挤掉普通弹幕', (tester) async {
    final items = [
      for (var i = 0; i < 80; i++)
        parseDanmakuTextLine('[0,7,25,1][0.1,0.3,1,4,"m$i"]')!,
      item(100, 'scroll'),
    ];
    await show(tester, items: items);
    await show(tester, items: items, positionMs: 100);
    expect(texts(tester), ['scroll']);
    expect(effects(tester), hasLength(64));
  });

  for (final offset in [1000, -1000]) {
    testWidgets('offset $offset applies to reset, advance and seek', (
      tester,
    ) async {
      final style = DanmakuStyle(timeOffsetMs: offset);
      final items = [
        item(1999 - offset, 'past'),
        item(2000 - offset, 'start'),
        item(2100 - offset, 'next'),
        item(7999 - offset, 'gap'),
        item(8000 - offset, 'target'),
      ];
      await show(tester, items: items, style: style, positionMs: 2000);
      expect(texts(tester), ['start']);
      await show(tester, items: items, style: style, positionMs: 2100);
      expect(texts(tester), ['start', 'next']);

      const seek = (revision: 1, target: Duration(seconds: 8));
      for (final position in [2100, 7000, 8000]) {
        await show(
          tester,
          items: items,
          style: style,
          positionMs: position,
          seek: seek,
        );
        expect(texts(tester), position == 8000 ? ['target'] : isEmpty);
      }
    });
  }

  testWidgets('runtime offsets clear and reposition without replaying gaps', (
    tester,
  ) async {
    final items = [
      item(1000, 'delayed'),
      item(2000, 'current'),
      item(3000, 'advanced'),
    ];
    for (final (offset, expected) in [
      (0, 'current'),
      (1000, 'delayed'),
      (-1000, 'advanced'),
    ]) {
      await show(
        tester,
        items: items,
        positionMs: 2000,
        style: DanmakuStyle(timeOffsetMs: offset),
      );
      expect(texts(tester), [expected]);
    }
  });

  testWidgets(
    'hide reverse filters scheduled and live items independently of scroll',
    (tester) async {
      await show(
        tester,
        items: [
          const DanmakuItem(
            timeMs: 0,
            text: 'reverse',
            type: DanmakuType.reverse,
          ),
          item(0, 'scroll'),
        ],
        live: [
          const DanmakuItem(
            timeMs: 0,
            text: 'live reverse',
            type: DanmakuType.reverse,
          ),
          item(0, 'live'),
        ],
        style: const DanmakuStyle(showReverse: false),
      );
      expect(texts(tester), ['live', 'scroll']);
    },
  );

  testWidgets(
    'maxOnScreen shares capacity across static, live and scrolling items',
    (tester) async {
      const style = DanmakuStyle(maxOnScreen: 2);
      final items = [
        const DanmakuItem(timeMs: 0, text: 'top', type: DanmakuType.top),
        item(100, 'blocked'),
      ];
      await show(tester, items: items, style: style);
      final live = [item(0, 'first'), item(0, 'overflow')];
      await show(
        tester,
        items: items,
        style: style,
        positionMs: 100,
        live: live,
      );
      expect(texts(tester), ['first']);
    },
  );

  testWidgets('identical periodic position preserves moving engine state', (
    tester,
  ) async {
    final items = [item(0, 'moving')];
    await show(tester, items: items);
    await tester.pump(const Duration(milliseconds: 16));
    final state = tester.state(find.byType(engine.DanmakuScreen<Object?>));
    final entry = painter(tester).danmakuItems.single;
    var previousX = entry.xPosition;
    for (var index = 0; index < 8; index++) {
      await show(tester, items: items);
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester.state(find.byType(engine.DanmakuScreen<Object?>)),
        same(state),
      );
      expect(painter(tester).danmakuItems.single, same(entry));
      expect(painter(tester).running, isTrue);
      expect(entry.xPosition, lessThan(previousX));
      previousX = entry.xPosition;
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'rate and style update existing real engine without resetting x',
    (tester) async {
      final items = [item(0, 'rate')];
      await show(tester, items: items);
      await tester.pump(const Duration(milliseconds: 16));
      final entry = painter(tester).danmakuItems.single;
      final before = entry.xPosition;
      await tester.pump(const Duration(milliseconds: 100));
      final delta1 = before - entry.xPosition;
      final atChange = entry.xPosition;
      await show(
        tester,
        items: items,
        rate: 2,
        style: const DanmakuStyle(opacity: 0.6),
      );
      expect(painter(tester).durationInMilliseconds, 10000);
      expect(painter(tester).danmakuItems.single, same(entry));
      expect(entry.xPosition, closeTo(atChange, 0.001));
      await tester.pump(const Duration(milliseconds: 100));
      expect(atChange - entry.xPosition, closeTo(2 * delta1, 0.001));
      await show(
        tester,
        items: items,
        rate: 2,
        style: const DanmakuStyle(opacity: 0.6, textScale: 1.2),
      );
      expect(painter(tester).fontSize, 30);
      expect(painter(tester).danmakuItems.single, same(entry));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('held position reports defer due emissions until release', (
    tester,
  ) async {
    final items = [item(0, 'old'), item(1000, 'due')];
    await show(tester, items: items);
    final entry = painter(tester).danmakuItems.single;
    await show(tester, items: items, positionMs: 1000, held: true);
    expect(texts(tester), ['old']);
    final frozenX = entry.xPosition;
    await tester.pump(const Duration(milliseconds: 100));
    expect(entry.xPosition, frozenX);
    await show(tester, items: items, positionMs: 1000);
    expect(texts(tester), ['old', 'due']);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(entry.xPosition, lessThan(frozenX));
  });

  testWidgets('live append emits only the new entry', (tester) async {
    final items = <DanmakuItem>[];
    final a = item(0, 'a');
    final b = item(1, 'b');
    await show(tester, items: items, live: [a]);
    await show(tester, items: items, live: [a, b]);
    expect(texts(tester), ['a', 'b']);
  });

  testWidgets('live same-length rolling window emits the unseen arrival', (
    tester,
  ) async {
    final items = <DanmakuItem>[];
    final a = item(0, 'a');
    final b = item(1, 'b');
    final c = item(2, 'c');
    await show(tester, items: items, live: [a, b]);
    await show(tester, items: items, live: [b, c]);
    expect(texts(tester), [
      'a',
      'b',
      'c',
    ], reason: 'Pruning one item while appending one must not drop c.');
  });

  testWidgets('live prune does not re-emit a surviving item', (tester) async {
    final items = <DanmakuItem>[];
    final a = item(0, 'a');
    final b = item(1, 'b');
    await show(tester, items: items, live: [a, b]);
    await show(tester, items: items, live: [b]);
    expect(texts(tester), [
      'a',
      'b',
    ], reason: 'A pruning-only update must not duplicate surviving b.');
  });

  testWidgets('disable then re-enable uses a fresh engine safely', (
    tester,
  ) async {
    final items = [item(0, 'toggle')];
    await show(tester, items: items);
    await show(tester, items: items, style: const DanmakuStyle(enabled: false));
    expect(find.byType(engine.DanmakuScreen<Object?>), findsNothing);
    await show(tester, items: items);
    expect(
      tester.takeException(),
      isNull,
      reason: 'Re-enable must not invoke a disposed controller.',
    );
    expect(find.byType(engine.DanmakuScreen<Object?>), findsOneWidget);
  });
  testWidgets('same-text distinct live arrivals are both emitted', (
    tester,
  ) async {
    final items = <DanmakuItem>[];
    final a = item(0, 'same');
    final b = item(0, 'same');
    await show(tester, items: items, live: [a]);
    await show(tester, items: items, live: [a, b]);
    expect(texts(tester), ['same', 'same']);
  });

  testWidgets('pruned live arrival still in flight is not emitted again', (
    tester,
  ) async {
    final items = <DanmakuItem>[];
    final a = item(0, 'a');
    await show(tester, items: items, live: [a]);
    await show(tester, items: items, live: []);
    await show(tester, items: items, live: [a]);
    expect(texts(tester), ['a']);
  });
  for (final targetMs in [10000, 0]) {
    testWidgets('explicit seek to $targetMs clears old engine and skips gap', (
      tester,
    ) async {
      final items = [item(0, 'zero'), item(1000, 'gap'), item(10000, 'ten')];
      final startMs = targetMs == 0 ? 10000 : 0;
      await show(tester, items: items, positionMs: startMs);
      final seek = (revision: 1, target: Duration(milliseconds: targetMs));
      await show(
        tester,
        items: items,
        positionMs: targetMs,
        seek: seek,
        seeking: true,
      );
      expect(texts(tester), isEmpty);
      await show(tester, items: items, positionMs: targetMs, seek: seek);
      expect(texts(tester), [targetMs == 0 ? 'zero' : 'ten']);
    });
  }

  testWidgets('fast seek whose seeking edges collapse still skips the gap', (
    tester,
  ) async {
    final items = [item(0, 'old'), item(1000, 'gap'), item(10000, 'target')];
    await show(tester, items: items);
    await show(
      tester,
      items: items,
      positionMs: 10000,
      seek: (revision: 1, target: const Duration(seconds: 10)),
    );
    expect(texts(tester), ['target']);
  });

  testWidgets(
    'stale position after seek request cannot consume target cursor',
    (tester) async {
      final items = [
        item(1000, 'old'),
        item(1100, 'gap'),
        item(1200, 'target'),
      ];
      const seek = (revision: 1, target: Duration(milliseconds: 1200));
      await show(tester, items: items, positionMs: 1000);
      await show(tester, items: items, positionMs: 1000, seek: seek);
      expect(texts(tester), isEmpty);
      await show(tester, items: items, positionMs: 1000, seek: seek);
      expect(texts(tester), isEmpty);
      await show(tester, items: items, positionMs: 1200, seek: seek);
      expect(texts(tester), ['target']);
    },
  );

  testWidgets(
    'seeking without a new event holds but does not clear active text',
    (tester) async {
      final items = [item(0, 'old'), item(1000, 'due')];
      await show(tester, items: items);
      final entry = painter(tester).danmakuItems.single;
      await show(tester, items: items, positionMs: 1000, seeking: true);
      expect(texts(tester), ['old']);
      expect(painter(tester).running, isFalse);
      await show(tester, items: items, positionMs: 1000);
      expect(painter(tester).danmakuItems.first, same(entry));
      expect(texts(tester), ['old', 'due']);
    },
  );

  testWidgets('a new episode cancels the previous pending seek event', (
    tester,
  ) async {
    final previous = [item(0, 'old'), item(10000, 'old-target')];
    const seek = (revision: 1, target: Duration(seconds: 10));
    await show(tester, items: previous);
    await show(tester, items: previous, seek: seek, seeking: true);
    final next = [item(0, 'new-episode')];
    // 新媒体明确清除旧的定位事件；不能还等上一集的 10 秒目标。
    await show(tester, items: next, held: true);
    await show(tester, items: next);
    expect(texts(tester), ['new-episode']);
  });

  testWidgets('paused seek defers target emission until playback resumes', (
    tester,
  ) async {
    final items = [item(0, 'old'), item(1000, 'target')];
    const seek = (revision: 1, target: Duration(seconds: 1));
    await show(tester, items: items);
    await show(
      tester,
      items: items,
      positionMs: 1000,
      playing: false,
      seek: seek,
    );
    expect(texts(tester), isEmpty);
    await show(tester, items: items, positionMs: 1000, seek: seek);
    expect(texts(tester), ['target']);
  });

  testWidgets(
    'pending seek survives disabled screen recreation without gap feed',
    (tester) async {
      final items = [item(0, 'old'), item(1000, 'gap'), item(10000, 'target')];
      const seek = (revision: 1, target: Duration(seconds: 10));
      await show(tester, items: items);
      await show(tester, items: items, seek: seek, seeking: true);
      await show(
        tester,
        items: items,
        seek: seek,
        seeking: true,
        style: const DanmakuStyle(enabled: false),
      );
      await show(tester, items: items, seek: seek, seeking: true);
      await show(tester, items: items, positionMs: 10000, seek: seek);
      expect(texts(tester), ['target']);
    },
  );

  testWidgets(
    'small backward explicit seek is not swallowed as position jitter',
    (tester) async {
      final items = [item(1000, 'target'), item(1200, 'old')];
      await show(tester, items: items, positionMs: 1200);
      await show(
        tester,
        items: items,
        positionMs: 1000,
        seek: (revision: 1, target: const Duration(seconds: 1)),
      );
      expect(texts(tester), ['target']);
    },
  );

  testWidgets(
    'expired pruned live identity can leave the retained dedup window',
    (tester) async {
      final items = <DanmakuItem>[];
      final a = item(0, 'a');
      await show(tester, items: items, live: [a]);
      await show(tester, items: items, live: []);
      await tester.pump(const Duration(seconds: 21));
      await show(tester, items: items, live: []);
      await show(tester, items: items, live: [a]);
      expect(
        painter(tester).danmakuItems
            .where((entry) => !entry.expired)
            .map((entry) => entry.content.text),
        ['a'],
      );
    },
  );
}
