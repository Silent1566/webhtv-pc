import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';
import 'package:webhtv_pc/ui/danmaku_engine_view.dart';

typedef _Frame = ({double x, double y, int peakAlpha});

const _viewport = Size(640, 360);
const _boundaryKey = ValueKey('danmaku-frame');

void main() {
  testWidgets('mode 6 反向弹幕从左向右横穿画面', (tester) async {
    final (early, late) = await _frames(tester, '[0,6,25,16777215]AB');
    expect(early.x, lessThan(_viewport.width / 3));
    expect(late.x, greaterThan(_viewport.width * 2 / 3));
    expect(late.y, closeTo(early.y, 2));
  });

  testWidgets('mode 7 高级弹幕向右下方移动并逐渐淡入', (tester) async {
    final (early, late) = await _frames(
      tester,
      '[0,7,25,16777215][0.1,0.2,"0-1",4,"AB",0,0,0.8,0.8,4000,0,0]',
    );
    // 4 秒匀速动画的 1/4 和 3/4 帧；比较位移，不绑定具体字体的字形中心。
    expect(late.x - early.x, closeTo(224, 24));
    expect(late.y - early.y, closeTo(108, 16));
    expect(early.peakAlpha, closeTo(64, 20));
    expect(late.peakAlpha, closeTo(191, 20));
  });
}

Future<(_Frame, _Frame)> _frames(WidgetTester tester, String line) async {
  final item = parseDanmakuTextLine(line)!;
  await tester.pumpWidget(
    MaterialApp(
      home: Center(
        child: RepaintBoundary(
          key: _boundaryKey,
          child: SizedBox.fromSize(
            size: _viewport,
            child: DanmakuEngineView(
              items: [item],
              position: Duration.zero,
              style: const DanmakuStyle(
                opacity: 1,
                strokeWidth: 0,
                scrollDurationMs: 4000,
              ),
              playing: true,
            ),
          ),
        ),
      ),
    ),
  );
  // 同一场景只投放一次，后续只推进动画时钟，避开入场及退场裁剪。
  await tester.pump();
  // 首个非零帧建立动画计时起点，不让一次大跨度 pump 充当起始帧。
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump(const Duration(seconds: 1));
  final early = await _capture(tester);
  await tester.pump(const Duration(seconds: 2));
  final late = await _capture(tester);
  debugPrint('${item.type.name} 640x360 1s: $early, 3s: $late');
  expect(early.peakAlpha, greaterThan(0), reason: '1s 画面没有可见像素');
  expect(late.peakAlpha, greaterThan(0), reason: '3s 画面没有可见像素');
  return (early, late);
}

Future<_Frame> _capture(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  expect(boundary.size, _viewport);
  final bytes = (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      image.dispose();
    }
  }))!;

  // 透明背景上的 alpha 加权质心；取峰值，避免把字形面积变化当作淡入。
  final width = _viewport.width.toInt();
  var weight = 0, xSum = 0, ySum = 0, peak = 0;
  for (var i = 3; i < bytes.lengthInBytes; i += 4) {
    final alpha = bytes.getUint8(i);
    if (alpha == 0) continue;
    final pixel = i ~/ 4;
    weight += alpha;
    xSum += pixel % width * alpha;
    ySum += pixel ~/ width * alpha;
    if (alpha > peak) peak = alpha;
  }
  return (x: xSum / weight, y: ySum / weight, peakAlpha: peak);
}
