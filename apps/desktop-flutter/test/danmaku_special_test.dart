import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';

void main() {
  test('XML 与 TXT 的 mode 7 都提取正文而非展示原始指令，缓存可往返', () {
    const raw = '[0.1,0.3,"0-1",4,"定位 & 移动",30,0,0.8,0.6,2000,500,1]';
    final txt = parseDanmakuTextLine('[1.5,7,36,16711680]$raw');
    expect(txt, isNotNull);
    final xml = parseDanmakuContent(
      '<i><d p="1.5,7,36,16711680">${const HtmlEscape().convert(raw)}</d></i>',
    );
    expect(xml.items.single, txt);
    expect(txt!.text, '定位 & 移动');
    expect(txt.type.code, 7);
    expect(txt.timeMs, 1500);
    expect(txt.color, 0xffff0000);
    expect(DanmakuItem.fromJson(jsonDecode(jsonEncode(txt))), txt);
  });

  test('带空白和小透明度的弹幕在缓存往返时保留正文与数值', () {
    final item = parseDanmakuTextLine(
      '[2,7,25,1][0.001,0,"0.0000001-1",3," 正文 "]',
    )!;
    expect(item.text, '正文');
    expect(DanmakuItem.fromJson(jsonDecode(jsonEncode(item))), item);
  });

  test('无效数值、越界动画、空正文或不完整缓存均不得作为原文展示', () {
    for (final raw in [
      '[0,0,"1-1",2,"  "]',
      '[0,0,"1-1",0,"bad"]',
      '[0,0,"1-1",61,"bad"]',
      '["NaN",0,"1-1",2,"bad"]',
      '[0,0,"1-1",2,"bad",0,0,0,0,-1]',
      '[0,0,"2-1",2,"bad"]',
      '[0,0,"1-1",2,"${'a' * 257}"]',
      'not-json',
    ]) {
      expect(parseDanmakuTextLine('[0,7,25,1]$raw'), isNull, reason: raw);
    }
    expect(DanmakuItem.fromJson({'type': 7, 'text': 'bad'}), isNull);
    expect(parseDanmakuTextLine('[NaN,1,25,1]bad time'), isNull);
  });

  test('混合源只丢弃格式错误的高级弹幕和脚本弹幕', () {
    final result = parseDanmakuContent(
      '<i><d p="0,1,25,1">普通</d>'
      '<d p="1,7,25,1">[336,219,"1-1",3,"定位"]</d>'
      '<d p="2,7,25,1">[1,2,"1-1",3]</d>'
      '<d p="3,8,25,1">script</d></i>',
    );
    expect(result.items.map((e) => e.text), ['普通', '定位']);
    expect(result.skipped, 2);
  });
}
