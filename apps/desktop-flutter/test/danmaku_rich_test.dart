import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/core/danmaku_rich.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';

void main() {
  test('XML 和 TXT 保留池、行号与原始渐变，JSON 往返不改原色', () {
    const p = '1.5,2,25,16777215,0,2,uid,4294967300, #FFFFFF :bad:00ccDD';
    for (final input in ['<i><d p="$p">内容</d></i>', '[$p]内容']) {
      final item = parseDanmakuContent(input).items.single;
      final data = item.toJson();
      expect(data['pool'], 2);
      expect(data['rowId'], 4294967300);
      expect(data['sourceGradientColors'], [0xffffffff, 0xff00ccdd]);
      expect(item.color, DanmakuItem.defaultColor);
      final copy = DanmakuItem.fromJson(jsonDecode(jsonEncode(data)));
      expect(copy, item);
      expect(copy.hashCode, item.hashCode);
      expect(copy!.toJson(), data);
    }
  });

  test('缺失或畸形的可选字段不丢行，渐变至少含两个有效六位色', () {
    final legacy = parseDanmakuTextLine('[1,1,25,16777215]原文')!;
    for (final invalid in ['#FF0000', 'xyz:000000', '123:FFFFFFFF:+abcde']) {
      final item = parseDanmakuTextLine(
        '[1,1,25,16777215,0,?,uid,x,$invalid]原文',
      );
      expect(item, legacy);
    }
    expect(
      DanmakuItem.fromJson({
        ...legacy.toJson(),
        'pool': 'bad',
        'rowId': {},
        'sourceGradientColors': [null, 0xff00ccdd, 'bad'],
      }),
      legacy,
    );
    expect(
      DanmakuItem.fromJson({
        ...legacy.toJson(),
        'sourceGradientColors': [0xff00ccdd, null, 0xffffffff],
      }),
      isNot(legacy),
    );
  });

  const local = DanmakuStyle(richStyleEnabled: true, richStyleRatio: 100);
  const prism = DanmakuStyle(
    richStyleEnabled: true,
    richStyleRatio: 0,
    richStyleStrength: DanmakuRichStrength.prism,
  );
  const cyan = 0xff00caca;
  DanmakuItem item(
    String text, {
    int time = 0,
    int color = 0xffffffff,
    int rowId = 0,
  }) => DanmakuItem(timeMs: time, text: text, color: color, rowId: rowId);

  test('关闭、空文本、非滚动和非普通池不触发，也不消耗配额', () {
    const text = '人间烟火\u200a🔥12k';
    expect(resolveRichDanmaku(item(text), DanmakuStyle.defaults), isNull);
    final skipped = [
      item(''),
      for (final type in DanmakuType.values.skip(1))
        DanmakuItem(timeMs: 1, text: text, type: type),
      for (final pool in [1, 2]) DanmakuItem(timeMs: 1, text: text, pool: pool),
    ];
    for (final d in skipped) {
      expect(resolveRichDanmaku(d, prism), isNull);
      expect(rankLiveDanmaku(d, 9), 101);
    }
    final first = item(text, color: cyan);
    expect(rankRichDanmaku([...skipped, first]), {first: 100});
  });

  test('XML、TXT 与 JSON 不把尾随空白的伪标记变成真计数', () {
    const raw = '正文\u200a🔥2 ';
    const p = '1,1,25,16777215';
    final noFrame = local.copyWith(richStyleRatio: 0);
    for (final d in [
      parseDanmakuContent('<i><d p="$p">$raw</d></i>').items.single,
      parseDanmakuContent('[$p]$raw').items.single,
      DanmakuItem.fromJson(item(raw).toJson())!,
    ]) {
      expect(resolveRichDanmaku(d, noFrame), isNull);
      expect(d.text, raw);
    }
  });

  test('仅接受非空正文后严格结尾的细空格心/火，保留源计数和原文', () {
    final noFrame = local.copyWith(richStyleRatio: 0);
    final hot = item('猪肉西施\u200a🔥3.9k');
    final marker = resolveRichDanmaku(hot, local)!;
    expect(marker.kind, RichFrameKind.hot);
    expect(marker.accent, 0xffffbd56);
    expect(marker.frame, isFalse);
    expect(marker.text, '猪肉西施');
    expect(marker.count, '3.9k');
    expect(hot.text, '猪肉西施\u200a🔥3.9k');
    expect(
      resolveRichDanmaku(item(hot.text, color: cyan), local)!.frame,
      isTrue,
    );
    final like = resolveRichDanmaku(
      item('原文♡5\u200a\ufe0f♡00000001.2w'),
      noFrame,
    )!;
    expect(like.kind, RichFrameKind.heartPill);
    expect(like.accent, 0xffff85b1);
    expect(like.frame, isFalse);
    expect(like.text, '原文♡5');
    expect(like.count, '00000001.2w');
    for (final text in [
      '正文🔥9',
      '爱 ♡19',
      '日期 2026',
      '内容\u200a🔥0.1.2k',
      '正文\u200a♡5x',
      '正文\u200a♡123456789',
      '\u200a🔥1k',
      '正文\u200a🔥2\n',
      '正文\u200a🔥2 ',
      '正文\u200a♡2K',
      '正文\u200a\ufe0f🔥2',
      '正文\u2009♡2',
    ]) {
      expect(resolveRichDanmaku(item(text), noFrame), isNull, reason: text);
    }
  });

  test('先取第一个有色源渐变，再回退原色，不看显示模式', () {
    final d = parseDanmakuTextLine(
      '[0,1,25,16711680,0,0,u,3,ffffff:00ccdd:aa22ff]山河入梦\u200a♡19',
    )!;
    for (final display in DanmakuColorMode.values) {
      final style = local.copyWith(colorMode: display);
      final rich = resolveRichDanmaku(d, style)!;
      expect(rich.kind, RichFrameKind.hex);
      expect(rich.accent, 0xff67eee6);
      expect(rich.text, '山河入梦');
      expect(rich.count, '19');
      expect(rich.effect, isNull);
      expect(rich.frame, isTrue);
      expect(rankLiveDanmaku(item('白字', color: 0xff222200), 0), 101);
      expect(rankLiveDanmaku(item('彩色', color: 0xff232300), 0), 100);
    }
    final purple = resolveRichDanmaku(item('正文', color: 0xff9911ff), local)!;
    expect(purple.kind, RichFrameKind.pill);
    expect(purple.accent, 0xffc69afa);
    expect(purple.count, isNull);
  });

  test('每 20 条按 Android 散列稳定排位，点赞优先，尾组只分配到达的槽位', () {
    final mixed = List.generate(
      20,
      (i) => item(i == 12 ? '彩色12\u200a♡190' : '彩色$i', time: i, color: cyan),
    );
    final sparse = [item('稀疏彩评', color: cyan), item('稀疏白评')];
    final original = [...mixed, ...sparse];
    final ranks = rankRichDanmaku(original);
    expect(original, [...mixed, ...sparse]);
    expect(mixed.map((d) => ranks[d]), [
      55,
      30,
      25,
      35,
      45,
      80,
      70,
      40,
      60,
      65,
      95,
      20,
      5,
      15,
      85,
      50,
      100,
      10,
      75,
      90,
    ]);
    expect(sparse.map((d) => ranks[d]), [30, 101]);
    expect(rankRichDanmaku(mixed.reversed.toList()), rankRichDanmaku(mixed));
    for (final (ratio, expected) in [(0, 0), (35, 7), (65, 13), (100, 20)]) {
      final style = local.copyWith(richStyleRatio: ratio);
      final frames = mixed.where(
        (d) =>
            resolveRichDanmaku(d, style, threshold: ranks[d]!)?.frame == true,
      );
      expect(frames, hasLength(expected));
    }
  });

  test('相同内容按实例分配白字预算；白色热评不占彩色配额', () {
    final white = List.generate(20, (_) => item('白字'));
    final ranks = rankRichDanmaku(white);
    expect(ranks, hasLength(20));
    expect(ranks[item('白字')], isNull);
    expect(white.map((d) => ranks[d]), [5, 10, ...List.filled(18, 101)]);
    final mixed = [
      for (var i = 0; i < 7; i++) item('热评$i\u200a🔥3.9k'),
      for (var i = 7; i < 20; i++) item('彩色$i', color: cyan),
    ];
    final thresholds = rankRichDanmaku(mixed);
    expect(thresholds.values.where((t) => t <= 35), hasLength(7));
    expect(mixed.take(7).map((d) => thresholds[d]), everyElement(101));
  });

  test('直播按到达顺序循环 20 个门槛，白字仅第 10 / 20 条可入选', () {
    final colored = item('同色直播', color: cyan);
    final white = item('同文直播');
    const slots = [
      100,
      30,
      55,
      75,
      40,
      90,
      15,
      65,
      50,
      5,
      85,
      35,
      60,
      20,
      95,
      45,
      70,
      25,
      80,
      10,
    ];
    expect(List.generate(40, (i) => rankLiveDanmaku(colored, i)), [
      ...slots,
      ...slots,
    ]);
    final ranks = List.generate(20, (i) => rankLiveDanmaku(white, i));
    expect(ranks.where((t) => t <= 100), [5, 10]);
    expect(rankLiveDanmaku(item('同文直播\u200a♡7'), 1), 30);
  });

  test('独立弹幕按源时间和 UTF-16 文字散列，白字门槛超 10 不加框', () {
    final d = item('哈哈👩‍🚀e\u0301', color: cyan);
    expect(resolveRichDanmaku(d, local.copyWith(richStyleRatio: 32)), isNull);
    expect(
      resolveRichDanmaku(d, local.copyWith(richStyleRatio: 33))!.frame,
      isTrue,
    );
    expect(resolveRichDanmaku(item(d.text), local), isNull);
    expect(resolveRichDanmaku(item('普通白字'), local)!.frame, isTrue);
  });

  test('短文本棱镜按 Android 语义分配 12 效，含标记的原文限 32 个 UTF-16 单元', () {
    const examples = {
      '前方高能': DanmakuPrismEffect.arc,
      '哈哈\u200a♡9': DanmakuPrismEffect.stars,
      '好燃\u200a🔥12': DanmakuPrismEffect.embers,
      '太帥了': DanmakuPrismEffect.impact,
      '哈哈👩‍🚀e\u0301': DanmakuPrismEffect.wave,
      '普通白字': DanmakuPrismEffect.meteor,
      '折扇开合': DanmakuPrismEffect.fan,
      'BGM': DanmakuPrismEffect.beat,
      '潜水': DanmakuPrismEffect.bubbles,
      '星環绕字': DanmakuPrismEffect.orbit,
    };
    for (final entry in examples.entries) {
      expect(
        resolveRichDanmaku(item(entry.key), prism)!.effect,
        entry.value,
        reason: entry.key,
      );
    }
    final pink = item('水晶', color: 0xffff77bb);
    expect(resolveRichDanmaku(pink, prism)!.effect, DanmakuPrismEffect.aurora);
    expect(
      resolveRichDanmaku(pink, prism.copyWith(richStyleRatio: 100))!.effect,
      DanmakuPrismEffect.crystal,
    );
    expect(resolveRichDanmaku(item('😀' * 16), prism)!.effect, isNotNull);
    expect(resolveRichDanmaku(item('😀' * 16 + '字'), prism), isNull);
    final overlong = resolveRichDanmaku(item('字' * 30 + '\u200a♡9'), prism)!;
    expect(overlong.effect, isNull);
    expect(overlong.count, '9');
  });

  test('随机位序与 Android 一致，只从选中位取值，相同行号跨次稳定', () {
    final random = prism.copyWith(prismRandom: true);
    const text = '哈哈👩‍🚀e\u0301';
    final d = item(text, time: 4294967300);
    expect(resolveRichDanmaku(d, random)!.effect, DanmakuPrismEffect.beat);
    expect(
      resolveRichDanmaku(
        item(text, time: d.timeMs, rowId: 4294967300),
        random,
      )!.effect,
      DanmakuPrismEffect.arc,
    );
    final subset = random.copyWith(prismEffectMask: 0x824);
    expect(
      [
        for (var i = 0; i < 4; i++)
          resolveRichDanmaku(
            item(text, time: d.timeMs, rowId: i),
            subset,
          )!.effect,
      ],
      [
        DanmakuPrismEffect.arc,
        DanmakuPrismEffect.meteor,
        DanmakuPrismEffect.orbit,
        DanmakuPrismEffect.arc,
      ],
    );
    for (final effect in DanmakuPrismEffect.values) {
      expect(
        resolveRichDanmaku(
          d,
          random.copyWith(prismEffectMask: effect.bit),
        )!.effect,
        effect,
      );
    }
  });
}
