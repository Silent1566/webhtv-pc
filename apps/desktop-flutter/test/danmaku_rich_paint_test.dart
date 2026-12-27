import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/core/danmaku_rich.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';
import 'package:webhtv_pc/ui/danmaku_rich_paint.dart';

const _item = DanmakuItem(timeMs: 0, text: '高能预警', color: 0xff20cf90);
const _style = DanmakuStyle(richStyleEnabled: true, strokeWidth: 0);
RichDanmaku _candidate({
  RichFrameKind kind = RichFrameKind.pill,
  bool frame = true,
  String? count,
  DanmakuPrismEffect? effect,
  String text = '高能预警',
}) => RichDanmaku(
  kind: kind,
  text: text,
  frame: frame,
  accent: 0xffc69afa,
  count: count,
  effect: effect,
);

RichDanmakuLayout _layout({
  DanmakuItem item = _item,
  RichDanmaku? rich,
  DanmakuStyle style = _style,
}) {
  final result = RichDanmakuLayout(item: item, rich: rich, style: style);
  addTearDown(result.dispose);
  return result;
}

// 留透明边，验证画布坐标、变换恢复和轨道边界。
Future<Uint32List> _pixels(
  RichDanmakuLayout layout, [
  double progress = 0,
]) async {
  const pad = 10;
  final width = layout.width.ceil() + 2 * pad;
  final height = layout.height.ceil() + 2 * pad;
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  layout.paint(canvas, const Offset(10, 10), progress);
  expect(canvas.getSaveCount(), 1);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = (await image.toByteData())!;
  image.dispose();
  picture.dispose();
  final rgba = Uint32List(width * height);
  var visible = 0;
  for (var i = 0; i < rgba.length; i++) {
    final color = rgba[i] = data.getUint32(4 * i);
    if (color == 0) continue;
    final x = i % width;
    final y = i ~/ width;
    if (x < pad || x >= width - pad || y < pad || y >= height - pad) {
      fail('越过布局边界：($x, $y)');
    }
    visible++;
  }
  expect(visible, greaterThan(0));
  return rgba;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('普通弹幕使用缩放字号、原色/纯白/炫彩和描边；不重复应用外层透明度', () async {
    final plain = _layout();
    expect(plain.height, closeTo(40.5, 0.001));
    expect(
      _layout(item: const DanmakuItem(timeMs: 0, text: '高能预警', textSizeSp: 36))
          .height,
      plain.height,
    );
    expect(
      _layout(style: _style.copyWith(textScale: 1.5)).height,
      closeTo(60.75, 0.001),
    );
    final original = await _pixels(plain);
    expect(original, contains(0x20cf90ff));
    expect(await _pixels(plain, 0.5), original);
    final white = await _pixels(
      _layout(style: _style.copyWith(colorMode: DanmakuColorMode.white)),
    );
    expect(white, contains(0xffffffff));
    expect(white, isNot(contains(0x20cf90ff)));
    final colorful = await _pixels(
      _layout(
        style: _style.copyWith(
          colorMode: DanmakuColorMode.colorful,
          strokeWidth: 3,
        ),
      ),
    );
    expect(
      colorful.where((c) => c & 255 == 255 && c != 0x20cf90ff).toSet().length,
      greaterThan(5),
    );
    final outline = await _pixels(
      _layout(style: _style.copyWith(strokeWidth: 2)),
    );
    expect(
      outline.where((c) => c != 0).length,
      greaterThan(original.where((c) => c != 0).length),
    );
  });

  test('无框无计数在动画窗之外与原条目相同', () async {
    const candidate = RichDanmaku(
      kind: RichFrameKind.pill,
      text: '高能预警',
      frame: false,
      accent: 0xffc69afa,
      effect: DanmakuPrismEffect.arc,
    );
    final style = _style.copyWith(
      richStyleStrength: DanmakuRichStrength.prism,
      strokeWidth: 1.2,
    );
    final plain = _layout(style: style);
    final rich = _layout(style: style, rich: candidate);
    expect(rich.width, plain.width);
    expect(await _pixels(rich), await _pixels(plain));
  });

  test('实测框宽、徽标和计数宽度，心与火显示在正确的一侧', () async {
    final plain = _layout();
    final pill = _layout(rich: _candidate());
    final hex = _layout(rich: _candidate(kind: RichFrameKind.hex));
    expect(pill.width - plain.width, closeTo(24.5, 0.01));
    expect(hex.width - plain.width, closeTo(51, 0.01));
    expect(await _pixels(hex), contains(0xffffffff));
    final badge = _layout(
      rich: _candidate(kind: RichFrameKind.heartPill, count: '9'),
    );
    final likes = _layout(
      rich: _candidate(kind: RichFrameKind.heartPill, count: '100'),
    );
    expect(badge.width, greaterThan(pill.width + 30));
    expect(likes.width, greaterThan(badge.width));
    final heart = (await _pixels(likes)).indexOf(0xe83269ff);
    expect(heart, greaterThan(0));
    expect(heart % (likes.width.ceil() + 20) - 10, lessThan(40));
    final hot = _layout(
      rich: _candidate(kind: RichFrameKind.hot, frame: false, count: '9'),
    );
    final fire = await _pixels(hot);
    expect(fire, contains(0xffdc80ff));
    final flame = fire.indexOf(0xff641cff);
    expect(flame, greaterThan(0));
    expect(flame % (hot.width.ceil() + 20) - 10, greaterThan(plain.width));
  });

  test('静态不动，局部扫光从左至右，增强提亮；单次播放后复原', () async {
    RichDanmakuLayout at(DanmakuRichStrength tier) => _layout(
      rich: _candidate(),
      style: _style.copyWith(richStyleStrength: tier),
    );
    final still = at(DanmakuRichStrength.still);
    final local = at(DanmakuRichStrength.local);
    final enhanced = at(DanmakuRichStrength.enhanced);
    final rest = await _pixels(still);
    expect(await _pixels(still, 0.5), rest);
    expect(await _pixels(local, 1), rest);
    final stride = local.width.ceil() + 20;
    double sweepCenter(Uint32List pixels) {
      var sum = 0;
      var n = 0;
      for (var i = 0; i < pixels.length; i++) {
        if (pixels[i] == rest[i]) continue;
        sum += i % stride;
        n++;
      }
      expect(n, greaterThan(0));
      return sum / n;
    }

    expect(sweepCenter(await _pixels(local, 0.3)), lessThan(stride * 0.4));
    expect(sweepCenter(await _pixels(local, 0.7)), greaterThan(stride * 0.6));
    final middle = await _pixels(local, 0.5);
    final bright = await _pixels(enhanced, 0.5);
    int light(Uint32List pixels) => pixels.fold(0, (sum, c) => sum + (c >> 24));
    expect(light(bright), greaterThan(light(middle)));
    final heart = _layout(
      rich: _candidate(kind: RichFrameKind.heartPill, frame: false, count: '9'),
    );
    expect(await _pixels(heart, 0.5), isNot(await _pixels(heart)));
  });

  final prism = _style.copyWith(richStyleStrength: DanmakuRichStrength.prism);
  test('同一文案的 12 种棱镜各有不同画面；静止时无特效，动画跟随外部进度', () async {
    final rest = await _pixels(_layout(style: prism, rich: _candidate()));
    final frames = <int>{};
    for (final effect in DanmakuPrismEffect.values) {
      final layout = _layout(
        style: prism,
        rich: _candidate(effect: effect),
      );
      expect(await _pixels(layout), rest);
      final early = await _pixels(layout, 0.31);
      final late = await _pixels(layout, 0.73);
      expect(late, isNot(early), reason: effect.name);
      expect(await _pixels(layout, 0.31), early);
      expect(await _pixels(layout, 1), rest);
      frames.add(Object.hashAll(early));
    }
    expect(frames, hasLength(12));
  });

  test('无框波浪抬升短汉字；连字、组合字符、双向文字和 emoji 始终保持整段', () async {
    const complex = 'ffi é 👩‍💻 مرحبا';
    RichDanmakuLayout wave(String text, DanmakuPrismEffect effect) => _layout(
      style: prism,
      item: DanmakuItem(timeMs: 0, text: text),
      rich: _candidate(text: text, frame: false, effect: effect),
    );
    final short = wave(_item.text, DanmakuPrismEffect.wave);
    final still = await _pixels(short);
    final lifted = await _pixels(short, 0.24);
    expect(
      lifted.indexWhere((c) => c != 0),
      lessThan(still.indexWhere((c) => c != 0)),
    );
    final plain = _layout(item: const DanmakuItem(timeMs: 0, text: complex));
    for (final effect in [
      DanmakuPrismEffect.wave,
      DanmakuPrismEffect.fan,
      DanmakuPrismEffect.arc,
    ]) {
      final layout = wave(complex, effect);
      expect(layout.width, plain.width);
      expect(await _pixels(layout), await _pixels(plain));
      final motion = await _pixels(layout, 0.37);
      expect(motion, isNot(await _pixels(plain)));
    }
  });
}
