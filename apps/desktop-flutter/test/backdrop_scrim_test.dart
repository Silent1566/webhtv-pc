import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/backdrop_scrim.dart';
import 'package:webhtv_pc/ui/theme.dart';

Future<LinearGradient> _gradient(
  WidgetTester tester,
  Brightness brightness,
  BackdropScrimKind kind,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: Scaffold(
        body: SizedBox.expand(child: BackdropScrim(kind: kind)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final box =
      tester
              .widget<DecoratedBox>(
                find.descendant(
                  of: find.byType(BackdropScrim),
                  matching: find.byType(DecoratedBox),
                ),
              )
              .decoration
          as BoxDecoration;
  return box.gradient! as LinearGradient;
}

void main() {
  testWidgets('亮色页面背景沿用首页的轻遮罩，渐变位置不变', (tester) async {
    final gradient = await _gradient(
      tester,
      Brightness.light,
      BackdropScrimKind.page,
    );
    expect(
      gradient.colors.map((color) => color.a),
      orderedEquals([0.30, 0.34, 0.74, 0.84]),
    );
    expect(gradient.stops, [0, 0.45, 0.78, 1]);
  });

  testWidgets('暗色和 hero 保持原配方，亮色顶栏仅增强顶部遮罩', (tester) async {
    for (final brightness in Brightness.values) {
      for (final kind in BackdropScrimKind.values) {
        if (brightness == Brightness.light && kind == BackdropScrimKind.page) {
          continue;
        }
        final gradient = await _gradient(tester, brightness, kind);
        final expected = switch (kind) {
          BackdropScrimKind.page => [0.62, 0.66, 0.74, 0.84],
          BackdropScrimKind.hero => [0.42, 0.40, 0.78, 1.0],
          BackdropScrimKind.toolbar when brightness == Brightness.light => [
            0.50,
            0.42,
            0.0,
            0.0,
          ],
          BackdropScrimKind.toolbar => [0.18, 0.08, 0.0, 0.0],
        };
        expect(
          gradient.colors.map((color) => color.a),
          orderedEquals(expected),
        );
      }
    }
  });
}
