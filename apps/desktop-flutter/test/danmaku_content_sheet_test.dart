import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/ui/danmaku_content_sheet.dart';
import 'package:webhtv_pc/ui/theme.dart';

const _items = [
  DanmakuItem(timeMs: 9000, text: '晚到'),
  DanmakuItem(timeMs: 1000, text: 'Hi 弹幕 hi!'),
  DanmakuItem(timeMs: 4000, text: '中间'),
];

Finder _part(String suffix) => find.byKey(ValueKey('danmaku-content-$suffix'));

void main() {
  late ValueNotifier<Duration> position;
  late List<Duration> seeks;

  setUp(() {
    position = ValueNotifier(Duration.zero);
    seeks = [];
    addTearDown(position.dispose);
  });

  Future<void> showSheet(
    WidgetTester tester, {
    List<DanmakuItem> items = _items,
    int offset = 0,
    ValueNotifier<int>? liveOffset,
    ValueNotifier<Duration>? playback,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: DanmakuContentSheet(
            items: items,
            positionListenable: playback ?? position,
            durationMs: 10000,
            timeOffsetMs: offset,
            timeOffsetListenable: liveOffset,
            onSeek: seeks.add,
            dismissOnSeek: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('distinguishes an empty snapshot from no matches', (
    tester,
  ) async {
    await showSheet(tester, items: const []);
    expect(_part('sheet'), findsOneWidget);
    expect(find.text('弹幕内容'), findsOneWidget);
    expect(find.text('当前未加载弹幕'), findsOneWidget);
    await showSheet(tester);
    await tester.enterText(_part('search'), 'missing');
    await tester.pump();
    expect(find.text('没有匹配的弹幕'), findsOneWidget);
    expect(find.text('0 / 3 条'), findsOneWidget);
    expect(_part('list'), findsNothing);
    await showSheet(
      tester,
      items: const [DanmakuItem(timeMs: 1000, text: 'missing now found')],
    );
    expect(find.text('1 / 1 条'), findsOneWidget);
    expect(find.text('missing now found'), findsOneWidget);
  });

  testWidgets('sorts, highlights all matches and clears the filter', (
    tester,
  ) async {
    await showSheet(tester);
    expect(find.text('共 3 条'), findsOneWidget);
    expect(find.text('搜索弹幕内容…'), findsOneWidget);
    expect(tester.widget<ListView>(_part('list')).itemExtent, 44);
    for (final (index, time) in ['00:01', '00:04', '00:09'].indexed) {
      expect(
        find.descendant(of: _part('row-$index'), matching: find.text(time)),
        findsOneWidget,
      );
    }
    await tester.enterText(_part('search'), ' HI ');
    await tester.pump();
    expect(find.text('1 / 3 条'), findsOneWidget);
    expect(find.text('晚到'), findsNothing);
    final text = tester.widget<Text>(find.text('Hi 弹幕 hi!'));
    final spans = (text.textSpan! as TextSpan).children!.whereType<TextSpan>();
    expect(
      spans.where((s) => s.style?.backgroundColor != null).map((s) => s.text),
      ['Hi', 'hi'],
    );
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pump();
    expect(find.text('共 3 条'), findsOneWidget);
    expect(find.text('晚到'), findsOneWidget);
    expect(find.byTooltip('清空搜索'), findsNothing);
  });

  testWidgets('moves the accent at the offset-adjusted playback time', (
    tester,
  ) async {
    await showSheet(tester, offset: 2000);
    expect(find.text('偏移 +2.0s'), findsOneWidget);
    final primary = Theme.of(tester.element(_part('sheet')))
        .colorScheme
        .primary;
    Color? color(String time) =>
        tester.widget<Text>(find.text(time)).style?.color;
    expect(color('00:01'), isNot(primary));
    position.value = const Duration(seconds: 3);
    await tester.pump();
    expect(color('00:01'), primary);
    position.value = const Duration(seconds: 6);
    await tester.pump();
    expect(color('00:01'), isNot(primary));
    expect(color('00:04'), primary);
  });

  testWidgets('rebinds playback and offset listeners and releases both', (
    tester,
  ) async {
    final offset = ValueNotifier(2000);
    final replacement = ValueNotifier(const Duration(seconds: 4));
    addTearDown(offset.dispose);
    addTearDown(replacement.dispose);
    position.value = const Duration(seconds: 5);
    await showSheet(tester, liveOffset: offset);
    final primary = Theme.of(tester.element(_part('sheet')))
        .colorScheme
        .primary;
    Color? color() => tester.widget<Text>(find.text('00:04')).style?.color;
    expect(color(), isNot(primary));
    offset.value = -1000;
    await tester.pump();
    expect(find.text('偏移 -1.0s'), findsOneWidget);
    expect(color(), primary);
    await showSheet(tester, playback: replacement);
    expect(find.textContaining('偏移'), findsNothing);
    position.value = Duration.zero;
    offset.value = 6000;
    await tester.pump();
    expect(color(), primary);
    replacement.value = Duration.zero;
    await tester.pump();
    expect(color(), isNot(primary));
    await tester.pumpWidget(const SizedBox());
    replacement.value = const Duration(seconds: 5);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('seeks with live offset and clamps both ends without dismissal', (
    tester,
  ) async {
    final offset = ValueNotifier(2000);
    addTearDown(offset.dispose);
    await showSheet(tester, liveOffset: offset);
    await tester.tap(_part('row-1'));
    await tester.tap(_part('row-2'));
    offset.value = -2000;
    await tester.pump();
    await tester.tap(_part('row-0'));
    await tester.pumpAndSettle();
    expect(seeks, [
      const Duration(seconds: 6),
      const Duration(seconds: 10),
      Duration.zero,
    ]);
    expect(_part('sheet'), findsOneWidget);
  });

  testWidgets(
    'glass sheet closes on seek by default and supports close button',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDanmakuContentSheet(
                  context,
                  items: _items,
                  positionListenable: position,
                  durationMs: 10000,
                  timeOffsetMs: 2000,
                  onSeek: seeks.add,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      for (final target in [_part('row-0'), find.byTooltip('关闭')]) {
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final size = tester.getSize(_part('sheet'));
        expect(size.width, lessThanOrEqualTo(720));
        expect(size.height, lessThanOrEqualTo(540));
        await tester.tap(target);
        await tester.pumpAndSettle();
        expect(_part('sheet'), findsNothing);
      }
      expect(seeks, [const Duration(seconds: 3)]);
    },
  );

  testWidgets('keeps long rows and controls usable in a narrow window', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final text = '长弹幕' * 100;
    await showSheet(
      tester,
      items: [DanmakuItem(timeMs: 3723000, text: text)],
      offset: -2000,
    );
    await tester.enterText(_part('search'), '长');
    await tester.pumpAndSettle();
    expect(find.text('1:02:03').hitTestable(), findsOneWidget);
    expect(
      tester.widget<Text>(find.text(text)).overflow,
      TextOverflow.ellipsis,
    );
    expect(find.byTooltip('清空搜索').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('follows playback until user scroll and resumes at current row', (
    tester,
  ) async {
    final items = List.generate(
      1000,
      (i) => DanmakuItem(timeMs: i * 1000, text: 'line $i'),
    );
    position.value = const Duration(seconds: 400);
    await showSheet(tester, items: items);
    expect(_part('row-400').hitTestable(), findsOneWidget);
    expect(_part('row-0'), findsNothing);
    position.value = const Duration(seconds: 410);
    await tester.pumpAndSettle();
    expect(_part('row-410').hitTestable(), findsOneWidget);
    expect(find.text('跟随中'), findsOneWidget);
    await tester.drag(_part('list'), const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(find.text('跟随播放'), findsOneWidget);
    final scroll = tester.widget<ListView>(_part('list')).controller!;
    final paused = scroll.offset;
    position.value = const Duration(seconds: 800);
    await tester.pumpAndSettle();
    expect(scroll.offset, paused);
    await tester.tap(_part('follow'));
    await tester.pumpAndSettle();
    expect(_part('row-800').hitTestable(), findsOneWidget);
    expect(find.text('跟随中'), findsOneWidget);
    await tester.tap(_part('follow'));
    await tester.pumpAndSettle();
    expect(find.text('跟随播放'), findsOneWidget);
    position.value = Duration.zero;
    await tester.pumpAndSettle();
    expect(_part('row-800').hitTestable(), findsOneWidget);
    await tester.tap(_part('follow'));
    await tester.pumpAndSettle();
    expect(_part('row-0').hitTestable(), findsOneWidget);
  });
}
