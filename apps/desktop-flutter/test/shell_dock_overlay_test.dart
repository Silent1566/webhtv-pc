import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/app_motion.dart';
import 'package:webhtv_pc/ui/glass_surface.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/tokens.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'shell_redesign_visual_test.dart' show mountShellRoot;
import 'site_picker_origin_visual_test.dart'
    show StationFixture, loadStationFonts;
import 'support/widget_settle.dart';

const _output = '../../.local/atrium-overlay-evidence/core';
const _palette = <Color>[
  Color(0xFFAC533D),
  Color(0xFF216F87),
  Color(0xFF8062B0),
  Color(0xFFB0852E),
  Color(0xFF47856E),
  Color(0xFFAA566C),
  Color(0xFF3B6898),
  Color(0xFF8C713E),
];

// Labeled synthetic test posters, never external film artwork. Real decoded
// ImageProviders consume these pixels through the production PosterImage.
Future<void> _seedPosters(StationFixture fixture) async {
  final posterDir = Directory('${fixture.temp.path}/poster-art')
    ..createSync(recursive: true);
  final cache = PaintingBinding.instance.imageCache;
  addTearDown(() {
    cache.clear();
    cache.clearLiveImages();
  });
  for (var i = 0; i < _palette.length; i++) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 240, 360),
      Paint()..color = _palette[i],
    );
    canvas.drawCircle(
      const Offset(175, 100),
      66,
      Paint()..color = const Color(0xFFD4C396),
    );
    canvas.drawRect(
      const Rect.fromLTWH(22, 170, 85, 190),
      Paint()..color = const Color(0xFF183643),
    );
    canvas.drawRect(
      const Rect.fromLTWH(126, 234, 114, 126),
      Paint()..color = const Color(0xFF282843),
    );
    final painter = TextPainter(
      text: TextSpan(
        text: 'TEST ART \n0$i',
        style: const TextStyle(color: Colors.white, fontSize: 18),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 220);
    painter.paint(canvas, const Offset(12, 14));
    painter.dispose();
    final picture = recorder.endRecording();
    final image = picture.toImageSync(240, 360);
    picture.dispose();
    final file = File('${posterDir.path}/synthetic-poster-$i.png').absolute;
    if (!file.existsSync()) {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      file.writeAsBytesSync(png.buffer.asUint8List());
    }
    final provider = FileImage(file);
    final key = await provider.obtainKey(ImageConfiguration.empty);
    cache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))),
    );
  }
  for (var i = 0; i < 40; i++) {
    fixture.state.database!.upsertHistory(
      sourceKey: fixture.state.activeSourceKey,
      siteKey: 'alpha',
      vodId: 'art-$i',
      vodName: '合成海报 ${i.toString().padLeft(2, '0')}',
      vodPic: File('${posterDir.path}/synthetic-poster-${i % 8}.png')
          .absolute
          .uri
          .toString(),
      flag: 'local',
      episodeName: '第 1 集',
      episodeId: 'art-$i',
      positionMs: 30000,
      durationMs: 120000,
      updatedAt: 100000 + i,
    );
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final file = File('$_output/$name.png');
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await file.writeAsBytes(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

ScrollPosition _historyPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('history-grid')),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

Future<List<Color>> _dockPixels(
  WidgetTester tester,
  Brightness theme,
  bool bright, {
  bool extreme = false,
}) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(theme),
      home: Scaffold(
        body: RepaintBoundary(
          key: key,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: _BusyArt(bright, extreme: extreme)),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: ShellDock(
                    selectedIndex: 4,
                    onDestinationSelected: (_) {},
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final dock = tester.getRect(find.byKey(const ValueKey('shell-dock')));
  final render =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final pixels = (await tester.runAsync(() async {
    final image = await render.toImage(pixelRatio: 2);
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    } finally {
      image.dispose();
    }
  }))!;
  final width = (render.size.width * 2).toInt();
  Color at(int x, int y) {
    final offset = (y * width + x) * 4;
    return Color.fromARGB(
      255,
      pixels.getUint8(offset),
      pixels.getUint8(offset + 1),
      pixels.getUint8(offset + 2),
    );
  }

  double distance(Color a, Color b) => [
    (a.r - b.r).abs(),
    (a.g - b.g).abs(),
    (a.b - b.b).abs(),
  ].reduce((a, b) => a > b ? a : b);
  final surface = buildAppTheme(theme).colorScheme.surface;
  for (var index = 0; index < 8; index++) {
    final item = find.byKey(ValueKey('shell-dock-item-$index'));
    final labelFinder = find
        .descendant(of: item, matching: find.byType(Text))
        .last;
    final iconFinder = find
        .descendant(of: item, matching: find.byType(Icon))
        .first;
    final label = tester.widget<Text>(labelFinder);
    final icon = tester.widget<Icon>(iconFinder);
    for (final glyph in [
      (labelFinder, label.style!.color!, 'label'),
      (iconFinder, icon.color!, 'icon'),
    ]) {
      final logical = tester.getRect(glyph.$1);
      final rect = Rect.fromLTRB(
        logical.left * 2,
        logical.top * 2,
        logical.right * 2,
        logical.bottom * 2,
      );
      var pairs = 0;
      var minimum = 100.0;
      for (var y = rect.top.floor(); y < rect.bottom.ceil(); y++) {
        for (var x = rect.left.floor(); x < rect.right.ceil(); x++) {
          final ink = at(x, y);
          if (distance(ink, glyph.$2) > .025) continue;
          final contours = <Color>[];
          for (var dy = -4; dy <= 4; dy++) {
            for (var dx = -4; dx <= 4; dx++) {
              final pixel = at(x + dx, y + dy);
              if (distance(pixel, surface) < .035) contours.add(pixel);
            }
          }
          if (contours.isEmpty) continue;
          pairs++;
          for (final contour in contours) {
            final ratio = _contrast(ink, contour);
            if (ratio < minimum) minimum = ratio;
          }
        }
      }
      debugPrint(
        'RASTER ${theme.name} bright=$bright extreme=$extreme item=$index ${glyph.$3} adjacentPairs=$pairs minContrast=$minimum',
      );
      expect(
        pairs,
        greaterThanOrEqualTo(3),
        reason:
            'actual ink-adjacent contour pixels must exist for each glyph run',
      );
      expect(minimum, greaterThanOrEqualTo(4.5));
    }
  }

  return [
    for (var index = 0; index < 8; index++)
      at(
        tester
                .getCenter(find.byKey(ValueKey('shell-dock-item-$index')))
                .dx
                .toInt() *
            2,
        (dock.top + 66).toInt() * 2,
      ),
  ];
}

class _BusyArt extends CustomPainter {
  _BusyArt(this.bright, {this.extreme = false});
  final bool bright;
  final bool extreme;
  @override
  void paint(Canvas canvas, Size size) {
    for (var x = 0.0; x < size.width; x += 48) {
      final warm = (x ~/ 48).isEven;
      final color = extreme
          ? (bright
                ? (warm ? Colors.white : const Color(0xFFF8FAFF))
                : (warm ? Colors.black : const Color(0xFF05080C)))
          : bright
          ? (warm ? const Color(0xFF967C54) : const Color(0xFF5A8A96))
          : (warm ? const Color(0xFF182E3C) : const Color(0xFF302038));
      canvas.drawRect(
        Rect.fromLTWH(x, 0, 48, size.height),
        Paint()..color = color,
      );
      canvas.drawCircle(
        Offset(x + 24, size.height - 120),
        23,
        Paint()..color = color.withValues(red: bright ? .62 : .16),
      );
    }
  }

  @override
  bool shouldRepaint(_BusyArt oldDelegate) =>
      oldDelegate.bright != bright || oldDelegate.extreme != extreme;
}

double _contrast(Color ink, Color backdrop) {
  final first = ink.computeLuminance();
  final second = backdrop.computeLuminance();
  return (first > second ? first + .05 : second + .05) /
      (first > second ? second + .05 : first + .05);
}

void main() {
  setUpAll(loadStationFonts);
  final phase = Platform.environment['OVERLAY_CAPTURE_PHASE'];
  for (final brightness in Brightness.values) {
    for (final size in [const Size(1280, 800), const Size(1024, 640)]) {
      testWidgets(
        'rich poster grid ${brightness.name} ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          final fixture = (await tester.runAsync(StationFixture.create))!;
          addTearDown(fixture.dispose);
          await tester.runAsync(() => _seedPosters(fixture));
          final boundary = await mountShellRoot(
            tester,
            fixture,
            brightness: brightness,
            size: size,
          );
          await tester.tap(find.byKey(const ValueKey('shell-dock-item-4')));
          await settle(tester);
          final position = _historyPosition(tester);
          position.jumpTo(240);
          await settle(tester);
          final decoded = tester
              .widgetList<RawImage>(find.byType(RawImage))
              .where((image) => image.image != null);
          expect(decoded.length, greaterThanOrEqualTo(5));
          expect(position.pixels, 240);
          expect(tester.takeException(), isNull);
          if (phase != null) {
            expect(phase, anyOf('before', 'after'));
            final name =
                '$phase-grid-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}';
            await _capture(tester, boundary, '$name-mid');
            position.jumpTo(position.maxScrollExtent);
            await settle(tester);
            await _capture(tester, boundary, '$name-last');
            if (phase == 'after') {
              final lastCard = find
                  .ancestor(
                    of: find.text('合成海报 00'),
                    matching: find.byType(InkWell),
                  )
                  .first;
              expect(
                tester.getRect(lastCard).bottom,
                lessThanOrEqualTo(
                  tester.getRect(find.byKey(const ValueKey('shell-dock'))).top,
                ),
              );
              await tester.longPress(lastCard);
              await settle(tester);
              expect(find.text('删除模式：点击卡片即删除该条记录'), findsOneWidget);
            }
          }
        },
      );
    }
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'extreme white black busy ${brightness.name} dock keeps readable ink',
      (tester) async {
        for (final bright in [false, true]) {
          final panel = await _dockPixels(
            tester,
            brightness,
            bright,
            extreme: true,
          );
          for (var i = 0; i < 8; i++) {
            final label = tester.widget<Text>(
              find
                  .descendant(
                    of: find.byKey(ValueKey('shell-dock-item-$i')),
                    matching: find.byType(Text),
                  )
                  .last,
            );
            final ratio = _contrast(label.style!.color!, panel[i]);
            debugPrint(
              'EXTREME ${brightness.name} bright=$bright item=$i bg=${panel[i]} contrast=$ratio',
            );
            // The functional glyph contour, checked above in raster, owns
            // contrast on extreme art; the translucent panel must not be darkened.
          }
        }
      },
    );
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'busy pixels contribute through ${brightness.name} dock with readable ink',
      (tester) async {
        final dark = await _dockPixels(tester, brightness, false);
        final bright = await _dockPixels(tester, brightness, true);
        final contribution =
            List.generate(
              8,
              (i) => (bright[i].r - dark[i].r).abs() * 255,
            ).reduce((a, b) => a + b) /
            8;
        debugPrint(
          'CONTRIBUTION ${brightness.name} average red-channel delta=$contribution/255',
        );
        expect(
          contribution,
          greaterThan(brightness == Brightness.dark ? 39 : 28),
        );
        for (final panel in [dark, bright]) {
          for (var i = 0; i < 8; i++) {
            final label = tester.widget<Text>(
              find
                  .descendant(
                    of: find.byKey(ValueKey('shell-dock-item-$i')),
                    matching: find.byType(Text),
                  )
                  .last,
            );
            final ratio = _contrast(label.style!.color!, panel[i]);
            debugPrint(
              'PANEL ${brightness.name} item$i contrast=$ratio (contour supplies extreme readability)',
            );
          }
        }
      },
    );
  }

  testWidgets(
    'normal and compact 2x glyph contours preserve hover badge targets',
    (tester) async {
      for (final compact in [false, true]) {
        tester.view.physicalSize = compact
            ? const Size(480, 320)
            : const Size(1024, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            home: MediaQuery(
              data: MediaQueryData(
                textScaler: TextScaler.linear(compact ? 2 : 1),
              ),
              child: Scaffold(
                body: RepaintBoundary(
                  key: key,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CustomPaint(painter: _BusyArt(true, extreme: true)),
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: 16,
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: ShellDock(
                            selectedIndex: 6,
                            updateCount: 12,
                            onDestinationSelected: (_) {},
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final target = find.byKey(const ValueKey('shell-dock-item-6'));
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        final box = tester.getRect(target);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(target));
        await tester.pumpAndSettle();
        expect(tester.getRect(target), box);
        expect(find.text('12'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (phase == 'after') {
          await _capture(
            tester,
            key,
            compact
                ? 'after-contour-compact2x-hover-badge'
                : 'after-contour-normal-hover-badge',
          );
        }
        await mouse.removePointer();
      }
    },
  );

  testWidgets('poster card outside dock bounds receives bottom strip pointer', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(StationFixture.create))!;
    addTearDown(fixture.dispose);
    await tester.runAsync(() => _seedPosters(fixture));
    await mountShellRoot(tester, fixture, size: const Size(1024, 640));
    await tester.tap(find.byKey(const ValueKey('shell-dock-item-4')));
    await settle(tester);
    _historyPosition(tester).jumpTo(240);
    await settle(tester);
    const point = Offset(70, 600);
    expect(
      tester.getRect(find.byKey(const ValueKey('shell-dock'))).contains(point),
      isFalse,
    );
    await tester.longPressAt(point);
    await settle(tester);
    expect(find.text('删除模式：点击卡片即删除该条记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shell scope belongs to content only and root dialogs default zero',
    (tester) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      await mountShellRoot(tester, fixture);
      expect(
        shellDockBottomInsetOf(tester.element(find.byType(AppShellTransition))),
        96,
      );
      expect(shellDockBottomInsetOf(tester.element(find.byType(ShellDock))), 0);
      double? dialogInset;
      showDialog<void>(
        context: tester.element(find.byType(AppShellTransition)),
        builder: (context) {
          dialogInset = ShellDockInsets.bottomOf(context);
          return const AlertDialog(content: Text('scope probe'));
        },
      );
      await settle(tester);
      expect(dialogInset, 0);
    },
  );

  testWidgets('standalone scope defaults zero and notifies dependents', (
    tester,
  ) async {
    var bottom = -1.0;
    Widget probe(double? inset) => Directionality(
      textDirection: TextDirection.ltr,
      child: inset == null
          ? Builder(
              builder: (context) {
                bottom = shellDockBottomInsetOf(context);
                return const SizedBox();
              },
            )
          : ShellDockInsets(
              bottom: inset,
              child: Builder(
                builder: (context) {
                  bottom = ShellDockInsets.bottomOf(context);
                  return const SizedBox();
                },
              ),
            ),
    );
    await tester.pumpWidget(probe(null));
    expect(bottom, 0);
    await tester.pumpWidget(probe(96));
    expect(bottom, 96);
    await tester.pumpWidget(probe(48));
    expect(bottom, 48);
  });

  test('scope rejects invalid clearance', () {
    for (final bottom in [-1.0, double.nan, double.infinity]) {
      expect(
        () => ShellDockInsets(bottom: bottom, child: const SizedBox()),
        throwsAssertionError,
      );
    }
  });

  testWidgets('shell content viewport extends behind bounded dock', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(StationFixture.create))!;
    addTearDown(fixture.dispose);
    await mountShellRoot(tester, fixture);
    final content = tester.getRect(find.byType(AppShellTransition));
    final shell = tester.getRect(find.byType(AppShell));
    final dock = tester.getRect(find.byKey(const ValueKey('shell-dock')));
    expect(content.bottom, shell.bottom);
    expect(content.overlaps(dock), isTrue);
  });

  for (final brightness in Brightness.values) {
    testWidgets('dock uses normal ${brightness.name} glass material', (
      tester,
    ) async {
      final fixture = (await tester.runAsync(StationFixture.create))!;
      addTearDown(fixture.dispose);
      await mountShellRoot(tester, fixture, brightness: brightness);
      final surface = tester.widget<GlassSurface>(
        find.byKey(const ValueKey('shell-dock')),
      );
      expect(
        surface.tintAlpha,
        brightness == Brightness.dark
            ? AppGlass.tintAlphaDark
            : AppGlass.tintAlphaLight,
      );
    });
  }
}
