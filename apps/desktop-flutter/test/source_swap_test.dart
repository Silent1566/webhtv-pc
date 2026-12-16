/// 换源合并规则。这些断言是「并入后的线路还能不能播」的第一道闸门：
/// flag 必须页面内唯一，playbackFlag 必须仍然指向原站点自己的线路标识。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_swap.dart';

VodPlayLine _line(String flag, {String? sourceFlag, int episodes = 1}) {
  return VodPlayLine(
    flag: flag,
    sourceFlag: sourceFlag,
    episodes: [
      for (var i = 1; i <= episodes; i += 1)
        VodEpisode(name: '第$i集', url: 'https://example.test/$flag/$i'),
    ],
  );
}

void main() {
  group('篇章展示顺序', () {
    SwapLineGroup share(List<VodPlayLine> lines) {
      const route = SwapLineRoute(
        siteKey: 'pan',
        siteName: '盘搜',
        vodId: 'share',
        shareTitle: '全集',
      );
      return groupSwapLines(lines, {
        for (final line in lines) line.flag: route,
      }).single;
    }

    test('按末级目录编号和中文季号排序，同号保序且不改变选线', () {
      final ten = _line('最新', sourceFlag: '第十季');
      final two = _line('高清', sourceFlag: r'2026\第二季');
      final alternate = _line('标清', sourceFlag: '之前的/02.风起');
      final one = _line('首季', sourceFlag: '之前的/第一季');
      final raw = [ten, two, alternate, one];
      final group = share(raw);
      expect(group.displayChapters, [one, two, alternate, ten]);
      expect(group.lines, raw);
      expect(group.lineFor(''), same(ten));
      expect(group.lineFor('高清'), same(two));
      expect(two.playbackFlag, r'2026\第二季');
    });

    test('无编号时按最早正片集号排序，忽略花絮、画质和年份并保持分集原序', () {
      final late = VodPlayLine(
        flag: '4K 修复',
        episodes: [
          VodEpisode(name: '预告 第1集', url: 'trailer'),
          VodEpisode(name: '第179集', url: '179'),
          VodEpisode(name: '第177集', url: '177'),
        ],
      );
      final early = _line('2020 年番', episodes: 2);
      final last = VodPlayLine(
        flag: '正篇',
        episodes: [VodEpisode(name: 'EP178', url: '178')],
      );
      expect(share([last, late, early]).displayChapters, [early, late, last]);
      expect(late.episodes.map((item) => item.url), ['trailer', '179', '177']);
    });

    test('无法定位的篇章保留原位，明确的篇号优先于集号', () {
      final ten = _line('10.慕兰之战');
      final special = VodPlayLine(
        flag: '花絮',
        episodes: [VodEpisode(name: '幕后', url: 'extra')],
      );
      final first = VodPlayLine(
        flag: '1.风起天南',
        episodes: [VodEpisode(name: '第50集', url: '50')],
      );
      expect(share([ten, special, first]).displayChapters, [
        first,
        special,
        ten,
      ]);
    });

    test('allEpisodes 按展示顺序汇总全部原始分集并保留原篇章与下标', () {
      final ten = VodPlayLine(
        flag: 'A · 10.慕兰之战',
        sourceFlag: '10.慕兰之战',
        episodes: [VodEpisode(name: '第177集', url: 'm177')],
      );
      final unnumbered = VodPlayLine(
        flag: 'A · 花絮',
        sourceFlag: '花絮',
        episodes: [VodEpisode(name: '幕后花絮', url: 'extra')],
      );
      final one = VodPlayLine(
        flag: 'A · 之前的/1.风起天南',
        sourceFlag: '之前的/1.风起天南',
        episodes: [
          VodEpisode(name: '第1集', url: 'f1'),
          VodEpisode(name: '第2集', url: 'f2'),
        ],
      );
      final group = share([ten, unnumbered, one]);
      expect(group.totalEpisodeCount, 4);
      final all = group.allEpisodes;
      expect(all, hasLength(4));
      expect(all.map((e) => e.episode.url), ['f1', 'f2', 'extra', 'm177']);
      expect(all.map((e) => e.line.playbackFlag), [
        '之前的/1.风起天南',
        '之前的/1.风起天南',
        '花絮',
        '10.慕兰之战',
      ]);
      expect(all.map((e) => e.episodeIndex), [0, 1, 0, 0]);
      expect(all.map((e) => e.chapterName), [
        '1.风起天南',
        '1.风起天南',
        '花絮',
        '10.慕兰之战',
      ]);
    });
  });

  group('目录分享线路分组', () {
    test('直搜只合并有目录路径和不同篇号的本站线路，保留未编号文件与外部来源', () {
      final lines = [
        _line('10.慕兰之战'),
        _line('之前的/1.风起天南'),
        _line('花絮'),
        _line('外部'),
      ];
      const external = SwapLineRoute(
        siteKey: 'b',
        siteName: 'B',
        vodId: 'other',
      );
      final routes = folderShareRoutes(
        lines: lines,
        siteKey: 'a',
        siteName: 'A',
        vodId: 'v',
        shareTitle: '凡人修仙传',
        externalRoutes: const {'外部': external},
      );
      final groups = groupSwapLines(lines, routes);
      expect(groups, hasLength(2));
      expect(groups.first.displayChapters, [lines[1], lines[0], lines[2]]);
      expect(groups.first.allEpisodes, hasLength(3));
      expect(routes['外部'], same(external));
    });

    test('直搜普通画质、多源和同号目录不推断为篇章', () {
      for (final names in [
        ['标清', '高清'],
        ['1.源', '2.源'],
        ['电信/1.线路', '联通/1.线路'],
        ['A/1080p', 'B/4K'],
      ]) {
        final lines = [for (final name in names) _line(name)];
        expect(
          folderShareRoutes(
            lines: lines,
            siteKey: 'a',
            siteName: 'A',
            vodId: 'v',
            shareTitle: '正片',
          ),
          isEmpty,
          reason: names.join(","),
        );
      }
    });

    test('按站点和资源分组，保持普通线路和真实播放标识', () {
      final lines = [
        _line('原站'),
        _line('A · 10.慕兰之战', sourceFlag: '10.慕兰之战', episodes: 3),
        _line('A · 之前的/1.风起天南', sourceFlag: '之前的/1.风起天南'),
        _line('B · 10.慕兰之战', sourceFlag: '10.慕兰之战'),
        _line('A · 其他/1.风起天南', sourceFlag: '其他/1.风起天南'),
        _line('A · 4.再别天南', sourceFlag: '4.再别天南'),
      ];
      SwapLineRoute route(String key, String id) => SwapLineRoute(
        siteKey: key,
        siteName: '同名站',
        vodId: id,
        shareTitle: '同名分享',
      );
      final groups = groupSwapLines(lines, {
        lines[1].flag: route('a', 'share'),
        lines[2].flag: route('a', 'share'),
        lines[3].flag: route('b', 'share'),
        lines[4].flag: route('a', 'share'),
        lines[5].flag: route('a', 'second'),
      });
      expect(groups, hasLength(4));
      expect(groups.first.lines.single, same(lines.first));
      final share = groups[1];
      expect(share.lines, [lines[1], lines[2], lines[4]]);
      expect(share.title, '同名站 · 同名分享（3 篇）');
      expect(share.lineFor(lines[2].flag), same(lines[2]));
      expect(share.lineFor(''), same(lines[1]));
      expect(share.chapterName(lines[2]), '之前的/1.风起天南');
      expect(share.chapterName(lines[4]), '其他/1.风起天南');
      expect(lines[2].playbackFlag, '之前的/1.风起天南');
    });

    test('同名分享来自不同资源时标题可区分', () {
      final lines = [
        for (final name in ['A', 'B', 'C', 'D']) _line(name),
      ];
      final groups = groupSwapLines(lines, {
        for (final (index, line) in lines.indexed)
          line.flag: SwapLineRoute(
            siteKey: 'pan',
            siteName: '盘搜',
            vodId: 'share-${index ~/ 2}',
            shareTitle: '全集',
          ),
      });
      expect(groups, hasLength(2));
      expect(groups.map((g) => g.title).toSet(), hasLength(2));
    });

    test('普通多线路即使指向相同条目也不能按分享合并', () {
      final lines = [_line('标清'), _line('高清')];
      const route = SwapLineRoute(siteKey: 'a', siteName: 'A', vodId: 'v');
      final groups = groupSwapLines(lines, {'标清': route, '高清': route});
      expect(groups.map((group) => group.title), ['标清', '高清']);
      expect(groups.any((group) => group.hasChapters), isFalse);
    });
  });

  group('externalLineFlag', () {
    test('taken 为空时就是「站点名 · 原线路名」', () {
      final taken = <String>{};
      expect(
        externalLineFlag(siteName: '示例站', lineFlag: '高清', taken: taken),
        '示例站 · 高清',
      );
      // 只读语义：单算一个 flag 不该污染 taken。
      expect(taken, isEmpty);
    });

    test('重名依次得到 (2)、(3) 后缀', () {
      final taken = <String>{'示例站 · 高清'};
      final second = externalLineFlag(
        siteName: '示例站',
        lineFlag: '高清',
        taken: taken,
      );
      expect(second, '示例站 · 高清 (2)');

      taken.add(second);
      final third = externalLineFlag(
        siteName: '示例站',
        lineFlag: '高清',
        taken: taken,
      );
      expect(third, '示例站 · 高清 (3)');
    });

    test('中间序号被占用时跳过它继续找空位', () {
      final taken = <String>{'A · 高清', 'A · 高清 (3)'};
      expect(
        externalLineFlag(siteName: 'A', lineFlag: '高清', taken: taken),
        'A · 高清 (2)',
      );
    });

    test('空线路名回落成「线路」，不留下悬空的中点', () {
      expect(
        externalLineFlag(siteName: 'A', lineFlag: '  ', taken: <String>{}),
        'A · 线路',
      );
    });
  });

  group('externalPlayLine', () {
    test('flag 走「站点名 · 原线路名」，sourceFlag 保留原 playbackFlag', () {
      final taken = <String>{};
      final line = _line('高清', episodes: 3);

      final wrapped = externalPlayLine(
        siteName: '示例站',
        line: line,
        taken: taken,
      );

      expect(wrapped.flag, '示例站 · 高清');
      // 契约核心：展示名与播放标识分离。
      expect(line.playbackFlag, '高清');
      expect(wrapped.sourceFlag, line.playbackFlag);
      expect(wrapped.sourceFlag, '高清');
      expect(wrapped.playbackFlag, '高清');
      // 分集原样带过，不复制、不改写。
      expect(wrapped.episodes, same(line.episodes));
      // 新 flag 落进 taken，后续并入才能接上序号。
      expect(taken, <String>{'示例站 · 高清'});
    });

    test('原线路自带 sourceFlag 时，并入后仍指向原 sourceFlag', () {
      final taken = <String>{};
      final line = _line('线路一', sourceFlag: 'real-line-flag');

      final wrapped = externalPlayLine(
        siteName: 'A 站',
        line: line,
        taken: taken,
      );

      expect(wrapped.flag, 'A 站 · 线路一');
      expect(wrapped.sourceFlag, 'real-line-flag');
      expect(wrapped.playbackFlag, 'real-line-flag');
    });

    test('同一站点的同名线路连续并入，flag 依次去重', () {
      final taken = <String>{};
      final flags = <String>[
        for (var i = 0; i < 3; i += 1)
          externalPlayLine(
            siteName: 'A 站',
            line: _line('高清'),
            taken: taken,
          ).flag,
      ];

      expect(flags, <String>['A 站 · 高清', 'A 站 · 高清 (2)', 'A 站 · 高清 (3)']);
      expect(taken, <String>{'A 站 · 高清', 'A 站 · 高清 (2)', 'A 站 · 高清 (3)'});
    });
  });
}
