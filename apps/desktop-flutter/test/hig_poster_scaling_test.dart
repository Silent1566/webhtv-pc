import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/hot_rank_layout.dart';
import 'package:webhtv_pc/ui/search_result_view.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();
  @override
  double scale(double fontSize) =>
      fontSize <= 12 ? fontSize * 2.4 : fontSize * 1.8;
  @override
  double get textScaleFactor => 1.8;
}

void main() {
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    await loadFixtureFonts();
  });
  for (final scaler in [
    TextScaler.linear(1),
    TextScaler.linear(1.5),
    TextScaler.linear(2),
    const _NonlinearScaler(),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'long poster title and subtitle scale without clipping $scaler $brightness',
        (tester) async {
          final theme = buildAppTheme(brightness);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
              ),
              home: MediaQuery(
                data: MediaQueryData(textScaler: scaler),
                child: Scaffold(
                  body: Center(
                    child: PosterCard(
                      imageUrl: null,
                      title: '一个很长的电影标题用于验证字体随系统放大而不会被压缩',
                      subtitle: '更新至第二十八集 · 完整版',
                      onTap: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          final card = find.byType(PosterCard);
          final captions = find.descendant(
            of: card,
            matching: find.byType(Text),
          );
          expect(captions, findsNWidgets(2));
          for (final element in captions.evaluate()) {
            final paragraph = element.renderObject! as RenderParagraph;
            expect(paragraph.textScaler.scale(12), scaler.scale(12));
            expect(paragraph.textScaler.scale(14), scaler.scale(14));
            expect(
              paragraph.size.height,
              paragraph.getMaxIntrinsicHeight(paragraph.size.width),
            );
            expect(
              tester
                  .getRect(card)
                  .contains(
                    paragraph.localToGlobal(
                      Offset(0, paragraph.size.height - 1),
                    ),
                  ),
              isTrue,
            );
          }
          expect(tester.getSize(card).height, greaterThanOrEqualTo(254));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  test('measured captions retain text and scroll when viewport is short', () {
    for (final height in [1.0, 90.0, 220.0, 600.0]) {
      final layout = HotRankLayout.resolve(
        availableWidth: 600,
        availableHeight: height,
        poolSize: 30,
        captionExtent: 120,
      );
      expect(layout.captionHeight, greaterThanOrEqualTo(120));
      expect(layout.posterHeight, greaterThanOrEqualTo(150));
      expect(layout.titleLines, 2);
      expect(layout.cardHeight, greaterThanOrEqualTo(274));
      expect(layout.itemCount % layout.columns, 0);
    }
  });
}
