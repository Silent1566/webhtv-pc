import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/media_spec.dart';
import 'package:webhtv_pc/ui/media_spec_badges.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

const _specs = MediaSpecBadges(
  source: [
    MediaSpecBadge(MediaSpecKind.resolution, '4K'),
    MediaSpecBadge(MediaSpecKind.videoCodec, 'HEVC'),
    MediaSpecBadge(MediaSpecKind.dynamicRange, 'Dolby Vision'),
    MediaSpecBadge(MediaSpecKind.audioCodec, 'E-AC-3'),
    MediaSpecBadge(MediaSpecKind.channels, '5.1'),
    MediaSpecBadge(MediaSpecKind.audioFeature, 'Atmos'),
  ],
  measured: [
    MediaSpecBadge(MediaSpecKind.resolution, '1920×1080'),
    MediaSpecBadge(MediaSpecKind.videoCodec, 'H.264'),
    MediaSpecBadge(MediaSpecKind.audioCodec, 'AAC'),
    MediaSpecBadge(MediaSpecKind.channels, '双声道'),
  ],
);

TextStyle _renderedStyle(WidgetTester tester, String value) {
  final rich = tester.widget<RichText>(
    find.descendant(of: find.text(value), matching: find.byType(RichText)),
  );
  return (rich.text as TextSpan).style!;
}

void main() {
  setUpAll(() => loadFixtureFonts(cjkFamily: 'Roboto'));

  for (final brightness in Brightness.values) {
    for (final width in [720.0, 320.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'readable grouped specs ${brightness.name} width=$width scale=$scale',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = Size(width, 800);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(tester.view.resetPhysicalSize);
            final theme = buildAppTheme(brightness);
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: MediaQuery(
                  data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                  child: RepaintBoundary(
                    key: const ValueKey('spec-polish-capture'),
                    child: Scaffold(
                      backgroundColor: theme.colorScheme.surface,
                      body: const Padding(
                        padding: EdgeInsets.all(16),
                        child: _specs,
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            for (final value in [
              '来源标注',
              '当前实测',
              'Dolby Vision',
              'Atmos',
              '1920×1080',
              'H.264',
              'AAC',
              '双声道',
            ]) {
              expect(find.text(value), findsOneWidget);
              expect(
                _renderedStyle(tester, value).fontSize,
                greaterThanOrEqualTo(12),
              );
              final rect = tester.getRect(find.text(value));
              expect(rect.left, greaterThanOrEqualTo(16));
              expect(rect.right, lessThanOrEqualTo(width - 16));
              expect(rect.bottom, lessThan(800));
            }
            expect(find.text('4K'), findsNothing);
            expect(find.text('HEVC'), findsNothing);
            expect(
              find.bySemanticsLabel('来源标注：Dolby Vision、Atmos'),
              findsOneWidget,
            );
            expect(
              find.bySemanticsLabel('当前实测：1920×1080、H.264、AAC、双声道'),
              findsOneWidget,
            );
            final sourceTitle = tester.getRect(find.text('来源标注'));
            final sourceValue = tester.getRect(find.text('Dolby Vision'));
            final measuredTitle = tester.getRect(find.text('当前实测'));
            final measuredValue = tester.getRect(find.text('1920×1080'));
            if (width < 480 || scale > 1) {
              expect(sourceValue.top, greaterThan(sourceTitle.bottom));
              expect(measuredValue.top, greaterThan(measuredTitle.bottom));
              expect(sourceValue.left, measuredValue.left);
            } else {
              expect(sourceValue.center.dy, closeTo(sourceTitle.center.dy, 1));
              expect(
                measuredValue.center.dy,
                closeTo(measuredTitle.center.dy, 1),
              );
              expect(sourceValue.left, measuredValue.left);
            }
            final sourceStyle = _renderedStyle(tester, 'Dolby Vision');
            final measuredStyle = _renderedStyle(tester, '1920×1080');
            BoxDecoration decoration(String key) =>
                tester.widget<Container>(find.byKey(ValueKey(key))).decoration!
                    as BoxDecoration;
            final source = decoration('media-spec-来源标注-dynamicRange');
            final measured = decoration('media-spec-当前实测-resolution');
            final colors = theme.colorScheme;
            expect((source.border as Border).top.color, colors.outlineVariant);
            expect(source.color, isNot(measured.color));
            for (final pair in [
              (sourceStyle.color!, source.color!),
              (measuredStyle.color!, measured.color!),
              (_renderedStyle(tester, '来源标注').color!, colors.surface),
            ]) {
              final a = pair.$1.computeLuminance();
              final b = pair.$2.computeLuminance();
              final ratio = a > b
                  ? (a + .05) / (b + .05)
                  : (b + .05) / (a + .05);
              expect(ratio, greaterThanOrEqualTo(4.5));
            }
            final directory =
                Platform.environment['MEDIA_SPEC_POLISH_CAPTURE_DIR'];
            if (directory != null) {
              final boundary = tester.renderObject<RenderRepaintBoundary>(
                find.byKey(const ValueKey('spec-polish-capture')),
              );
              await tester.runAsync(() async {
                final image = await boundary.toImage(pixelRatio: 1);
                try {
                  final bytes = await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  );
                  await Directory(directory).create(recursive: true);
                  await File(
                    '$directory/spec-${brightness.name}-${width.toInt()}-$scale.png',
                  ).writeAsBytes(bytes!.buffer.asUint8List());
                } finally {
                  image.dispose();
                }
              });
            }
          },
        );
      }
    }
  }

  testWidgets('labels source claims and keeps current measurements separate', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MediaSpecBadges(
            source: [
              MediaSpecBadge(MediaSpecKind.resolution, '4K'),
              MediaSpecBadge(MediaSpecKind.dynamicRange, 'HDR10'),
            ],
            measured: [
              MediaSpecBadge(MediaSpecKind.resolution, '1920×1080'),
              MediaSpecBadge(MediaSpecKind.videoCodec, 'H.264'),
            ],
          ),
        ),
      ),
    );
    expect(find.text('来源标注'), findsOneWidget);
    expect(find.text('当前实测'), findsOneWidget);
    expect(find.text('HDR10'), findsOneWidget);
    expect(find.text('1920×1080'), findsOneWidget);
    expect(find.text('H.264'), findsOneWidget);
    expect(find.text('4K'), findsNothing);
  });

  testWidgets(
    'does not claim measured values when parameters are unavailable',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MediaSpecBadges(
              source: [MediaSpecBadge(MediaSpecKind.resolution, '4K')],
            ),
          ),
        ),
      );
      expect(find.text('来源标注'), findsOneWidget);
      expect(find.text('当前实测'), findsNothing);
      expect(find.text('4K'), findsOneWidget);
    },
  );

  testWidgets('renders nothing when neither source nor measured values exist', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MediaSpecBadges())),
    );
    expect(find.byKey(const ValueKey('media-spec-badges')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wraps narrow desktop-like surfaces without overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(260, 480);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: EdgeInsets.all(12),
            child: MediaSpecBadges(
              source: [
                MediaSpecBadge(MediaSpecKind.resolution, '4K'),
                MediaSpecBadge(MediaSpecKind.videoCodec, 'HEVC'),
                MediaSpecBadge(MediaSpecKind.dynamicRange, 'Dolby Vision'),
                MediaSpecBadge(MediaSpecKind.audioCodec, 'E-AC-3'),
                MediaSpecBadge(MediaSpecKind.channels, '5.1'),
                MediaSpecBadge(MediaSpecKind.audioFeature, 'Atmos'),
              ],
              measured: [MediaSpecBadge(MediaSpecKind.resolution, '3840×2160')],
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('当前实测'), findsOneWidget);
  });
}
