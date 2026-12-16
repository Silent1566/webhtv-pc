import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_swap.dart';
import 'package:webhtv_pc/ui/share_chapter_strip.dart';
import 'package:webhtv_pc/ui/theme.dart';

void main() {
  testWidgets('篇章切换返回原始线路，保持完整播放路径', (tester) async {
    final lines = [
      VodPlayLine(
        flag: 'A · 慕兰',
        sourceFlag: '10.慕兰之战',
        episodes: [VodEpisode(name: '第177集', url: 'm177')],
      ),
      VodPlayLine(
        flag: 'A · 风起',
        sourceFlag: '之前的/1.风起天南',
        episodes: [VodEpisode(name: '第1集', url: 'f1')],
      ),
    ];
    const route = SwapLineRoute(
      siteKey: 'a',
      siteName: '网盘',
      vodId: 'share',
      shareTitle: '凡人修仙传',
    );
    final group = groupSwapLines(lines, {
      for (final line in lines) line.flag: route,
    }).single;
    VodPlayLine? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: ShareChapterStrip(
            group: group,
            selectedFlag: lines.first.flag,
            onChanged: (line) => selected = line,
          ),
        ),
      ),
    );
    expect(find.text('篇章'), findsOneWidget);
    expect(find.text('10.慕兰之战（1 集）'), findsOneWidget);
    expect(find.byTooltip('之前的/1.风起天南'), findsOneWidget);
    await tester.tap(find.text('1.风起天南（1 集）'));
    expect(selected, same(lines[1]));
    expect(selected!.playbackFlag, '之前的/1.风起天南');
    expect(selected!.episodes.single.url, 'f1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('只有一个篇章时不增加选择层', (tester) async {
    final line = VodPlayLine(flag: '原线路', episodes: const []);
    final group = groupSwapLines([line], const {}).single;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShareChapterStrip(group: group, selectedFlag: line.flag),
        ),
      ),
    );
    expect(find.text('篇章'), findsNothing);
  });

  testWidgets('提供 onSelectAll 时首位显示「全部」并支持与单篇互切', (tester) async {
    final lines = [
      VodPlayLine(
        flag: 'A · 慕兰',
        sourceFlag: '10.慕兰之战',
        episodes: [
          VodEpisode(name: '第177集', url: 'm177'),
          VodEpisode(name: '第178集', url: 'm178'),
        ],
      ),
      VodPlayLine(
        flag: 'A · 风起',
        sourceFlag: '之前的/1.风起天南',
        episodes: [VodEpisode(name: '第1集', url: 'f1')],
      ),
    ];
    const route = SwapLineRoute(
      siteKey: 'a',
      siteName: '网盘',
      vodId: 'share',
      shareTitle: '凡人修仙传',
    );
    final group = groupSwapLines(lines, {
      for (final line in lines) line.flag: route,
    }).single;
    var allTapped = 0;
    VodPlayLine? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: ShareChapterStrip(
            group: group,
            selectedFlag: lines.first.flag,
            allSelected: true,
            onSelectAll: () => allTapped++,
            onChanged: (line) => picked = line,
          ),
        ),
      ),
    );
    final allChip = find.byKey(const ValueKey('share-chapter-all'));
    expect(allChip, findsOneWidget);
    expect(find.text('全部（3 集）'), findsOneWidget);
    expect(
      tester.getCenter(allChip).dx,
      lessThan(tester.getCenter(find.text('1.风起天南（1 集）')).dx),
    );
    expect(tester.widget<ChoiceChip>(allChip).selected, isTrue);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(ValueKey('share-chapter-${lines.first.flag}')),
          )
          .selected,
      isFalse,
    );
    await tester.tap(allChip);
    expect(allTapped, 1);
    await tester.tap(find.text('10.慕兰之战（2 集）'));
    expect(picked, same(lines.first));
  });
}
