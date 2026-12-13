import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/core/danmaku_content.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/danmaku_font_service.dart';
import 'package:webhtv_pc/services/danmaku_service.dart';

void main() {
  group('Site.danmaku 站点级自动搜索开关', () {
    test('默认允许自动搜索；danmaku=0 或 false 时禁用并保持往返', () {
      final defaultSite = Site.fromJson({
        'key': 's1',
        'name': '站1',
        'type': 3,
        'api': 'csp_Demo',
      })!;
      expect(defaultSite.danmaku, isNull);
      expect(defaultSite.allowsAutoDanmaku, isTrue);

      final optOutInt = Site.fromJson({
        'key': 's2',
        'name': '站2',
        'type': 3,
        'api': 'csp_Demo',
        'danmaku': 0,
      })!;
      expect(optOutInt.danmaku, 0);
      expect(optOutInt.allowsAutoDanmaku, isFalse);
      expect(optOutInt.toJson()['danmaku'], 0);

      final optOutBool = Site.fromJson({
        'key': 's3',
        'name': '站3',
        'type': 3,
        'api': 'csp_Demo',
        'danmaku': false,
      })!;
      expect(optOutBool.allowsAutoDanmaku, isFalse);

      final optIn = Site.fromJson({
        'key': 's4',
        'name': '站4',
        'type': 3,
        'api': 'csp_Demo',
        'danmaku': 1,
      })!;
      expect(optIn.allowsAutoDanmaku, isTrue);
    });
  });

  group('DanmakuSource & URL 策略', () {
    test('解析 apiSourceName 别名与 copyWith', () {
      final src = danmakuSourceFromJson({
        'name': '第1集',
        'url': 'https://dm.test/1.xml',
        'source': 'bilibili',
        'api_source_name': '自建库',
      })!;
      expect(src.apiSourceName, '自建库');
      final copied = src.copyWith(selected: true);
      expect(copied.selected, isTrue);
      expect(copied.apiSourceName, '自建库');
      expect(copied.toJson()['apiSourceName'], '自建库');
    });

    test('spider:// 地址严格校验与构造', () {
      final built = buildSpiderDanmakuUrl('site key', 'room/1');
      expect(built, 'spider://site%20key/room%2F1');
      final parsed = parseSpiderDanmakuUrl(built);
      expect(parsed, (siteKey: 'site key', id: 'room/1'));
      expect(DanmakuSource(url: built).classify(), DanmakuSourceKind.spider);
      expect(DanmakuSource(url: built).isSpider, isTrue);

      // 多段路径、带 query/fragment、空段均拒绝
      expect(parseSpiderDanmakuUrl('spider://site/a/b'), isNull);
      expect(parseSpiderDanmakuUrl('spider://site/id?x=1'), isNull);
      expect(parseSpiderDanmakuUrl('spider://site/id#frag'), isNull);
      expect(parseSpiderDanmakuUrl('spider:///id'), isNull);
      expect(
        const DanmakuSource(url: 'spider://site/a/b').classify(),
        DanmakuSourceKind.unsupported,
      );
    });

    test('同源 HTTPS API 自动升级 http/ws 返回地址，异源不动', () {
      expect(
        normalizeDanmakuSourceUrl(
          'https://dm.example.com/api',
          'http://dm.example.com/v2/comment/1',
        ),
        'https://dm.example.com/v2/comment/1',
      );
      expect(
        normalizeDanmakuSourceUrl(
          'https://dm.example.com/api',
          'ws://dm.example.com/live/1',
        ),
        'wss://dm.example.com/live/1',
      );
      expect(
        normalizeDanmakuSourceUrl(
          'https://dm.example.com/api',
          'http://other.example.com/1.xml',
        ),
        'http://other.example.com/1.xml',
      );
      expect(
        normalizeDanmakuSourceUrl(
          'http://dm.example.com/api',
          'http://dm.example.com/1.xml',
        ),
        'http://dm.example.com/1.xml',
      );
    });

    test('DanmakuService 对 spider:// 给出明确不支持提示', () async {
      final svc = DanmakuService();
      addTearDown(svc.close);
      await expectLater(
        svc.load(const DanmakuSource(url: 'spider://demo/room1')),
        throwsA(
          predicate<Object>((e) => e.toString().contains('spider://')),
        ),
      );
    });
  });

  group('DanmakuStyle 升级字段与分页重置', () {
    test('新增外观/密度/显隐字段 JSON 往返与夹取', () {
      final style = DanmakuStyle.defaults.copyWith(
        textBold: true,
        fontKey: 'NotoSans.ttf',
        colorMode: DanmakuColorMode.colorful,
        lineSpacing: 1.6,
        maxOnScreen: 120,
        massiveMode: true,
        safeArea: false,
        showReverse: false,
        showSpecial: false,
        timeOffsetMs: 120000,
      );
      final roundTrip = DanmakuStyle.fromJson(
        jsonDecode(jsonEncode(style.toJson())),
      );
      expect(roundTrip, style);
      expect(roundTrip.withoutSessionOffset().timeOffsetMs, 0);
      expect(roundTrip.resetDisplay().textBold, isFalse);
      expect(roundTrip.resetDisplay().fontKey, '');
      expect(roundTrip.resetDisplay().lineSpacing, 1.6);
      expect(roundTrip.resetTiming().timeOffsetMs, 0);
      expect(roundTrip.resetTiming().textBold, isTrue);
      expect(roundTrip.resetTracks().maxOnScreen, 0);
      expect(roundTrip.resetTracks().showReverse, isTrue);
      expect(roundTrip.resetTracks().textBold, isTrue);
    });
  });

  group('DanmakuContent 纯逻辑', () {
    final items = [
      const DanmakuItem(timeMs: 10000, text: '高能预警'),
      const DanmakuItem(timeMs: 3000, text: 'Hello World'),
      const DanmakuItem(timeMs: 7000, text: 'hello again'),
      const DanmakuItem(timeMs: 5000, text: ''),
    ];

    test('filterDanmakuContent 过滤空文本、大小写不敏感并按时间升序', () {
      final all = filterDanmakuContent(items);
      expect(all.map((e) => e.timeMs), [3000, 7000, 10000]);

      final filtered = filterDanmakuContent(items, keyword: 'HELLO');
      expect(filtered.map((e) => e.timeMs), [3000, 7000]);
    });

    test('currentDanmakuContentIndex 考虑偏移二分定位', () {
      final sorted = filterDanmakuContent(items);
      expect(currentDanmakuContentIndex(sorted, positionMs: 2000), -1);
      expect(currentDanmakuContentIndex(sorted, positionMs: 3000), 0);
      expect(currentDanmakuContentIndex(sorted, positionMs: 9999), 1);
      expect(currentDanmakuContentIndex(sorted, positionMs: 15000), 2);
      // +2000ms 延后：3000ms 的弹幕在 5000ms 出现
      expect(
        currentDanmakuContentIndex(
          sorted,
          positionMs: 4999,
          timeOffsetMs: 2000,
        ),
        -1,
      );
      expect(
        currentDanmakuContentIndex(
          sorted,
          positionMs: 5000,
          timeOffsetMs: 2000,
        ),
        0,
      );
    });

    test('danmakuSeekPositionMs、formatDanmakuTime 与 danmakuMatchRanges', () {
      expect(
        danmakuSeekPositionMs(
          itemTimeMs: 5000,
          timeOffsetMs: -8000,
          durationMs: 60000,
        ),
        0,
      );
      expect(
        danmakuSeekPositionMs(
          itemTimeMs: 55000,
          timeOffsetMs: 10000,
          durationMs: 60000,
        ),
        60000,
      );
      expect(formatDanmakuTime(0), '00:00');
      expect(formatDanmakuTime(65000), '01:05');
      expect(formatDanmakuTime(3661000), '1:01:01');
      expect(
        danmakuMatchRanges('HaHa haha', 'ha'),
        const [
          DanmakuTextRange(0, 2),
          DanmakuTextRange(2, 4),
          DanmakuTextRange(5, 7),
          DanmakuTextRange(7, 9),
        ],
      );
    });
  });

  group('DanmakuFontService', () {
    test('导入校验魔数、去重、缓存加载与缺失回退', () async {
      final temp = Directory.systemTemp.createTempSync('dm-font-test-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final managedDir = p.join(temp.path, 'managed');
      final loaded = <String>[];
      final service = DanmakuFontService(
        directoryPath: managedDir,
        registrar: (family, bytes) async {
          loaded.add(family);
        },
      );

      // 非法魔数拒绝
      final badFile = File(p.join(temp.path, 'fake.ttf'))
        ..writeAsBytesSync([1, 2, 3, 4, 5, 6]);
      await expectLater(
        service.importFont(badFile.path),
        throwsA(isA<FormatException>()),
      );

      // 有效 TrueType 头导入并去重
      final validTtf = File(p.join(temp.path, 'My Font.ttf'))
        ..writeAsBytesSync(Uint8List.fromList([0x00, 0x01, 0x00, 0x00, 9, 8]));
      final entry1 = await service.importFont(validTtf.path);
      expect(entry1.key, 'My Font.ttf');
      expect(entry1.displayName, 'My Font');

      final entryDup = await service.importFont(validTtf.path);
      expect(entryDup.key, entry1.key);

      final list = await service.listFonts();
      expect(list.length, 1);
      expect(service.listFontsSync(), list);

      // 加载走缓存，不重复注册
      final fam1 = await service.ensureLoaded(entry1.key);
      final fam2 = await service.ensureLoaded(entry1.key);
      expect(fam1, isNotNull);
      expect(fam2, fam1);
      expect(loaded.length, 1);

      // 越界路径与不存在键回退 null
      expect(await service.ensureLoaded('../evil.ttf'), isNull);
      expect(await service.ensureLoaded('missing.ttf'), isNull);

      // 删除后回退 null
      expect(await service.deleteFont(entry1.key), isTrue);
      expect(await service.ensureLoaded(entry1.key), isNull);
    });
  });
}
