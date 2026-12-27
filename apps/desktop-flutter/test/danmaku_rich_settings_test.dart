import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';

void main() {
  test('特效独立持久化，旧偏好不变，重置外观保留轨道与时间', () {
    const data = {
      'richStyleEnabled': true,
      'richStyleStrength': 3,
      'richStyleRatio': 65,
      'prismRandom': true,
      'prismEffectMask': 0x402,
    };
    final original = DanmakuStyle.fromJson({
      'showSpecial': false,
      'timeOffsetMs': 500,
    });
    final rich = DanmakuStyle.fromJson({...original.toJson(), ...data});
    expect(rich, isNot(original));
    expect(rich.toJson(), {...original.toJson(), ...data});
    expect(rich.resetDisplay(), original);
    expect(rich.resetTracks().showSpecial, isTrue);
    expect(rich.resetTracks().toJson(), containsPair('prismEffectMask', 0x402));
    expect(
      rich.withoutSessionOffset().toJson(),
      containsPair('richStyleRatio', 65),
    );
    expect(rich.copyWith().hashCode, rich.hashCode);
    expect(rich.copyWith(), rich);
  });

  test('非法比例、强度和随机范围按安卓边界修正，空范围回退到全部', () {
    final style = DanmakuStyle.fromJson({
      'richStyleStrength': 99,
      'richStyleRatio': -5,
      'prismEffectMask': 0x1002,
    });
    expect(style.toJson(), containsPair('richStyleStrength', 3));
    expect(style.toJson(), containsPair('richStyleRatio', 0));
    expect(style.toJson(), containsPair('prismEffectMask', 2));
    for (final mask in [0, 0x1000, double.nan, 'bad', null]) {
      expect(
        DanmakuStyle.fromJson({'prismEffectMask': mask}),
        DanmakuStyle.defaults,
      );
    }
  });
}
