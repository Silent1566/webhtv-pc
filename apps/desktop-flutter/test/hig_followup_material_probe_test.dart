import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:webhtv_pc/ui/glass_chrome.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart';
import 'package:webhtv_pc/ui/glass_dialog.dart';
import 'package:webhtv_pc/ui/player_overlay.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/shell_header.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'support/test_fonts.dart';

const _sheetCapture = String.fromEnvironment('HIG_SHEET_CAPTURE');
const _requireSheetAA = bool.fromEnvironment(
  'HIG_REQUIRE_SHEET_AA',
  defaultValue: true,
);
const _dir = String.fromEnvironment('HIG_MATERIAL_OUTPUT_DIR');
const _matrixCaptures = bool.fromEnvironment('HIG_MATERIAL_MATRIX_PNG');
const _backs = <String, Color>{
  'black': Colors.black,
  'white': Colors.white,
  'red': Color(0xffff0000),
  'green': Color(0xff00ff00),
  'blue': Color(0xff0000ff),
  'cyan': Color(0xff00ffff),
  'magenta': Color(0xffff00ff),
  'yellow': Color(0xffffff00),
};
const _kinds = [
  'sampledPane',
  'videoPane',
  'standardBar',
  'floatingBar',
  'opaqueInput',
  'playerBar',
];
final _boundaryKey = GlobalKey();

Color _pixel(ByteData bytes, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return Color.fromARGB(
    bytes.getUint8(i + 3),
    bytes.getUint8(i),
    bytes.getUint8(i + 1),
    bytes.getUint8(i + 2),
  );
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

String _hex(Color c) => c.toARGB32().toRadixString(16);

Widget _ink(String id, String role, Color color, bool hidden) {
  final painted = hidden ? color.withValues(alpha: 0) : color;
  if (role == 'icon') {
    return Icon(
      Icons.play_arrow,
      key: ValueKey('$id/$role'),
      size: 24,
      color: painted,
    );
  }
  return Text(
    role == 'primary' ? '播放设置' : '次要说明',
    key: ValueKey('$id/$role'),
    style: TextStyle(
      fontFamily: 'FixtureCJK',
      fontSize: role == 'primary' ? 14 : 12,
      color: painted,
    ),
  );
}

Color _inkColor(ThemeData theme, String kind, String role) {
  if (role == 'primary' || (role == 'icon' && kind.endsWith('Bar'))) {
    return theme.colorScheme.onSurface;
  }
  if (kind == 'sampledPane' || kind == 'standardBar' || kind == 'floatingBar') {
    return theme.brightness == Brightness.dark
        ? theme.extension<AppSemanticColors>()!.glassInkSecondary
        : theme.colorScheme.onSurface;
  }
  return theme.colorScheme.onSurfaceVariant;
}

Widget _matrix(Brightness brightness, bool highContrast, bool hidden) {
  final theme = buildAppTheme(brightness);
  Widget cell(String kind, String back) {
    final player = kind == 'playerBar';
    final t = player ? buildAppTheme(Brightness.dark) : theme;
    final s = t.colorScheme;
    final id = '$kind/$back';
    final ink = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _ink(id, 'primary', s.onSurface, hidden),
            _ink(id, 'secondary', _inkColor(t, kind, 'secondary'), hidden),
          ],
        ),
        const SizedBox(width: 8),
        _ink(id, 'icon', _inkColor(t, kind, 'icon'), hidden),
      ],
    );
    Widget body;
    switch (kind) {
      case 'sampledPane':
        body = GlassPane(child: Center(child: ink));
      case 'videoPane':
        body = GlassPane(blurBackdrop: false, child: Center(child: ink));
      case 'standardBar':
        body = GlassTopBar(
          backdrop: GlassTopBarBackdrop.content,
          child: Center(child: ink),
        );
      case 'floatingBar':
        body = GlassTopBar(
          backdrop: GlassTopBarBackdrop.content,
          style: GlassTopBarStyle.floating,
          child: Center(child: ink),
        );
      case 'opaqueInput':
        body = GlassPane(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Center(
              child: InputDecorator(
                key: ValueKey('$id/focus'),
                isFocused: true,
                decoration: const InputDecoration(),
                child: ink,
              ),
            ),
          ),
        );
      case 'playerBar':
        body = PlayerControlOverlay(
          topBar: const SizedBox(height: 20),
          progressRow: Center(child: ink),
          actionButtons: const [],
          actionGroups: const [],
        );
      default:
        throw StateError(kind);
    }
    return SizedBox(
      width: 200,
      height: 120,
      child: ColoredBox(
        color: _backs[back]!,
        child: Theme(
          data: t,
          child: Column(
            children: [
              Container(
                height: 24,
                color: s.surface,
                alignment: Alignment.center,
                child: Text(
                  '$kind / $back',
                  style: TextStyle(
                    fontFamily: 'FixtureCJK',
                    fontSize: 10,
                    color: s.onSurface,
                  ),
                ),
              ),
              Expanded(
                child: Padding(padding: const EdgeInsets.all(8), child: body),
              ),
            ],
          ),
        ),
      ),
    );
  }

  return MaterialApp(
    theme: theme,
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(1600, 720),
        highContrast: highContrast,
      ),
      child: RepaintBoundary(
        key: _boundaryKey,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              for (final kind in _kinds)
                Row(
                  children: [for (final back in _backs.keys) cell(kind, back)],
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

void _shellProbe() {
  testWidgets('measure actual ShellHeader and ShellDock text', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1600, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final records = <Map<String, Object?>>[];
    for (final brightness in Brightness.values) {
      final theme = buildAppTheme(brightness);
      final semantic = theme.extension<AppSemanticColors>()!;
      final text = theme.textTheme.apply(fontFamily: 'FixtureCJK');
      final siteKey = GlobalKey();
      for (final hc in [false, true]) {
        for (final backdrop in ['wallpaperVeil', 'bareContent']) {
          for (final back in _backs.entries) {
            Widget shell(bool hidden) => MaterialApp(
              theme: theme.copyWith(
                textTheme: text,
                extensions: [
                  ...theme.extensions.values.where(
                    (e) => e is! AppSemanticColors,
                  ),
                  semantic.copyWith(
                    glassInkSecondary: semantic.glassInkSecondary.withValues(
                      alpha: hidden ? 0 : 1,
                    ),
                  ),
                ],
              ),
              home: MediaQuery(
                data: MediaQueryData(
                  size: const Size(1600, 720),
                  highContrast: hc,
                ),
                child: RepaintBoundary(
                  key: _boundaryKey,
                  child: Material(
                    type: MaterialType.transparency,
                    child: Stack(
                      children: [
                        Positioned.fill(child: ColoredBox(color: back.value)),
                        if (backdrop == 'wallpaperVeil')
                          Positioned.fill(
                            child: ColoredBox(color: semantic.wallpaperVeil),
                          ),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: ShellHeader(
                            integrated: true,
                            brandMark: const SizedBox(width: 24, height: 24),
                            title: '设置',
                            backdrop: GlassTopBarBackdrop.flatSurface,
                            onOpenConfig: () {},
                            onOpenSitePicker: () {},
                            onOpenPush: () {},
                            sitePickerButtonKey: siteKey,
                            canSelectSite: true,
                            version: '9.8.7',
                          ),
                        ),
                        Positioned(
                          bottom: 16,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: ShellDock(
                              selectedIndex: 0,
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
            Future<(ui.Image, ByteData)> snapshot(bool hidden) async {
              await tester.pumpWidget(shell(hidden));
              await tester.pumpAndSettle();
              final image = (await tester.runAsync(
                () =>
                    (_boundaryKey.currentContext!.findRenderObject()!
                            as RenderRepaintBoundary)
                        .toImage(),
              ))!;
              final bytes = (await tester.runAsync(
                () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
              ))!;
              return (image, bytes);
            }

            final (bgImage, bg) = await snapshot(true);
            final (fgImage, fg) = await snapshot(false);
            for (final (role, label) in [
              ('integratedHeaderVersion', 'v9.8.7'),
              ('unselectedDockLabel', '点播'),
            ]) {
              final rect = tester.getRect(find.text(label));
              final ratios = <double>[];
              var changed = 0;
              for (var y = rect.top.ceil(); y < rect.bottom.floor(); y++) {
                for (var x = rect.left.ceil(); x < rect.right.floor(); x++) {
                  final under = _pixel(bg, bgImage.width, x, y);
                  if (under != _pixel(fg, fgImage.width, x, y)) changed++;
                  ratios.add(_contrast(semantic.glassInkSecondary, under));
                }
              }
              expect(changed, greaterThan(0));
              records.add({
                'theme': brightness.name,
                'highContrast': hc,
                'backdrop': backdrop,
                'background': back.key,
                'role': role,
                'minimum': ratios.reduce(math.min),
                'maximum': ratios.reduce(math.max),
                'threshold': 4.5,
                'changedInkPixels': changed,
              });
            }
            bgImage.dispose();
            fgImage.dispose();
          }
        }
      }
    }
    if (_dir.isNotEmpty) {
      Directory(_dir).createSync(recursive: true);
      final report = File('$_dir/shell-measurements.json');
      if (!report.existsSync()) {
        report.writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(records),
        );
      }
    }
    debugPrint(
      'Shell diagnostic: ${records.length} cases, ${records.where((r) => (r['minimum'] as double) < 4.5).length} below 4.5:1',
    );
  });
}

void main() {
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    await loadFixtureFonts();
    reportFixtureFonts();
  });
  if (const bool.fromEnvironment('HIG_SHELL_ONLY')) {
    _shellProbe();
    return;
  }
  testWidgets(
    'measure live composite materials with CJK ink and opaque input backdrops',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1600, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final out = Directory(_dir);
      if (_dir.isNotEmpty) out.createSync(recursive: true);
      final records = <Map<String, Object?>>[];
      for (final brightness in [Brightness.dark, Brightness.light]) {
        for (final hc in [false, true]) {
          await tester.pumpWidget(_matrix(brightness, hc, true));
          await tester.pumpAndSettle();
          final baseline = (await tester.runAsync(
            () =>
                (_boundaryKey.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage(),
          ))!;
          final bg = (await tester.runAsync(
            () => baseline.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          await tester.pumpWidget(_matrix(brightness, hc, false));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final image = (await tester.runAsync(
            () =>
                (_boundaryKey.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage(),
          ))!;
          final fg = (await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          if (_dir.isNotEmpty && _matrixCaptures) {
            final png = (await tester.runAsync(
              () => image.toByteData(format: ui.ImageByteFormat.png),
            ))!;
            final capture = File(
              '$_dir/${brightness.name}-${hc ? 'highContrast' : 'normal'}.png',
            );
            if (!capture.existsSync()) {
              capture.writeAsBytesSync(png.buffer.asUint8List());
            }
          }
          for (final kind in _kinds) {
            final theme = buildAppTheme(
              kind == 'playerBar' ? Brightness.dark : brightness,
            );
            for (final back in _backs.keys) {
              for (final role in ['primary', 'secondary', 'icon']) {
                final expected = _inkColor(theme, kind, role);
                final rect = tester.getRect(
                  find.byKey(ValueKey('$kind/$back/$role')),
                );
                final ratios = <double>[];
                final backgroundColors = <String>{};
                var changedPixels = 0;
                for (var y = rect.top.ceil(); y < rect.bottom.floor(); y++) {
                  for (var x = rect.left.ceil(); x < rect.right.floor(); x++) {
                    final actual = _pixel(fg, image.width, x, y);
                    final under = _pixel(bg, image.width, x, y);
                    // Bounding-box minimum is conservative relative to glyph-only pixels.
                    ratios.add(_contrast(expected, under));
                    backgroundColors.add(_hex(under));
                    if (actual.toARGB32() != under.toARGB32()) changedPixels++;
                  }
                }
                expect(ratios, isNotEmpty);
                expect(
                  changedPixels,
                  greaterThan(0),
                  reason: 'No rendered ink: $brightness $hc $kind $back $role',
                );
                records.add({
                  'theme': brightness.name,
                  'highContrast': hc,
                  'material': kind,
                  'background': back,
                  'role': role,
                  'foreground': _hex(expected),
                  'backgroundColors': backgroundColors.toList(),
                  'sampledBackdropPixels': ratios.length,
                  'changedInkPixels': changedPixels,
                  'minimum': ratios.reduce(math.min),
                  'maximum': ratios.reduce(math.max),
                  'threshold': role == 'icon' ? 3 : 4.5,
                });
              }
            }
          }
          for (final back in _backs.keys) {
            final rect = tester.getRect(
              find.byKey(ValueKey('opaqueInput/$back/focus')),
            );
            final scheme = buildAppTheme(brightness).colorScheme;
            final x = rect.center.dx.floor(), y = rect.top.ceil();
            final inside = _pixel(fg, image.width, x, y + 4);
            final outside = _pixel(fg, image.width, x, y - 3);
            for (final pair in [
              ('focusInner', inside),
              ('focusOuter', outside),
            ]) {
              final ratio = _contrast(scheme.primary, pair.$2);
              records.add({
                'theme': brightness.name,
                'highContrast': hc,
                'material': 'opaqueInput',
                'background': back,
                'role': pair.$1,
                'foreground': _hex(scheme.primary),
                'backgroundColors': [_hex(pair.$2)],
                'minimum': ratio,
                'maximum': ratio,
                'threshold': 3,
              });
            }
          }
          baseline.dispose();
          image.dispose();
        }
      }
      final sheetRecords = <Map<String, Object?>>[];
      final sheetCaptures = <ui.Image>[];
      final semantics = tester.ensureSemantics();
      for (final brightness in [Brightness.dark, Brightness.light]) {
        for (final hc in [false, true]) {
          for (final back in _backs.keys) {
            late BuildContext routeContext;
            final theme = buildAppTheme(brightness);
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(highContrast: hc),
                  child: RepaintBoundary(key: _boundaryKey, child: child!),
                ),
                home: Builder(
                  builder: (context) {
                    routeContext = context;
                    return ColoredBox(color: _backs[back]!);
                  },
                ),
              ),
            );
            await tester.pumpAndSettle();
            showPlayerGlassSheet<void>(
              context: routeContext,
              builder: (_) => const SizedBox(
                width: 400,
                height: 150,
                child: Center(
                  child: Text(
                    '播放设置',
                    style: TextStyle(fontFamily: 'FixtureCJK'),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final shape = find.byWidgetPredicate(
              (w) => w is SizedBox && w.width == 32 && w.height == 4,
            );
            final finder = shape;
            expect(finder, findsOneWidget);
            expect(finder, findsOneWidget);
            final rect = tester.getRect(finder);
            final image = (await tester.runAsync(
              () =>
                  (_boundaryKey.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage(),
            ))!;
            final bytes = (await tester.runAsync(
              () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
            ))!;
            final actual = _pixel(
              bytes,
              image.width,
              rect.center.dx.floor(),
              rect.center.dy.floor(),
            );
            final under = _pixel(
              bytes,
              image.width,
              rect.center.dx.floor(),
              rect.bottom.ceil() + 3,
            );
            final ratio = _contrast(actual, under);
            sheetRecords.add({
              'theme': brightness.name,
              'highContrast': hc,
              'background': back,
              'foreground': _hex(actual),
              'backdrop': _hex(under),
              'contrast': ratio,
              'handleSize': '${rect.width}x${rect.height}',
              'method': 'Actual showPlayerGlassSheet route with default modal barrier, center pixel vs adjacent pane.',
            });
            if (_sheetCapture.isNotEmpty &&
                brightness == Brightness.dark &&
                back == 'white') {
              sheetCaptures.add(image);
            } else {
              image.dispose();
            }
            final handleSemantic = find
                .ancestor(
                  of: finder,
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is Semantics &&
                        w.properties.onTap != null &&
                        w.properties.label ==
                            MaterialLocalizations.of(routeContext)
                                .modalBarrierDismissLabel,
                  ),
                )
                .first;
            final semanticWidget = tester.widget<Semantics>(handleSemantic);
            await tester.tapAt(rect.center);
            await tester.pumpAndSettle();
            final pointerDismisses = finder.evaluate().isEmpty;
            sheetRecords.last['pointerTapDismisses'] = pointerDismisses;
            sheetRecords.last['semanticTapPresent'] =
                semanticWidget.properties.onTap != null;
            if (!pointerDismisses) semanticWidget.properties.onTap!();
            await tester.pumpAndSettle();
            expect(finder, findsNothing);
            sheetRecords.last['semanticTapDismisses'] = true;
            // Representative real glass dialog route, including its production barrier.
            final hiddenInk = ValueNotifier(false);
            final secondary = glassSecondaryInkOf(theme);
            showDialog<void>(
              context: routeContext,
              barrierColor: glassBarrierColor(routeContext),
              builder: (_) => GlassAlertDialog(
                title: const Text('选择站点'),
                content: ValueListenableBuilder<bool>(
                  valueListenable: hiddenInk,
                  builder: (_, hidden, _) => Text(
                    '拖动右侧手柄调整顺序',
                    key: const ValueKey('dialog-probe-label'),
                    style: TextStyle(
                      fontFamily: 'FixtureCJK',
                      fontSize: 12,
                      color: hidden
                          ? secondary.withValues(alpha: 0)
                          : secondary,
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final textRect = tester.getRect(
              find.byKey(const ValueKey('dialog-probe-label')),
            );
            hiddenInk.value = true;
            await tester.pumpAndSettle();
            final dialogImage = (await tester.runAsync(
              () =>
                  (_boundaryKey.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage(),
            ))!;
            final dialogBytes = (await tester.runAsync(
              () => dialogImage.toByteData(format: ui.ImageByteFormat.rawRgba),
            ))!;
            final contrasts = <double>[];
            for (
              var y = textRect.top.ceil();
              y < textRect.bottom.floor();
              y++
            ) {
              for (
                var x = textRect.left.ceil();
                x < textRect.right.floor();
                x++
              ) {
                contrasts.add(
                  _contrast(
                    secondary,
                    _pixel(dialogBytes, dialogImage.width, x, y),
                  ),
                );
              }
            }
            records.add({
              'theme': brightness.name,
              'highContrast': hc,
              'material': 'actualDialogRoute',
              'background': back,
              'role': 'secondary',
              'foreground': _hex(secondary),
              'minimum': contrasts.reduce(math.min),
              'maximum': contrasts.reduce(math.max),
              'threshold': 4.5,
            });
            dialogImage.dispose();
            Navigator.of(routeContext).pop();
            await tester.pumpAndSettle();
          }
        }
      }
      semantics.dispose();
      if (_sheetCapture.isNotEmpty) {
        expect(
          _dir,
          isNotEmpty,
          reason: 'Set HIG_MATERIAL_OUTPUT_DIR for sheet captures',
        );
        expect(_sheetCapture, anyOf('before', 'after'));
        expect(sheetCaptures, hasLength(2));
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        final width = sheetCaptures.first.width;
        final height = sheetCaptures.first.height;
        for (var i = 0; i < sheetCaptures.length; i++) {
          canvas.drawImage(
            sheetCaptures[i],
            Offset((i * width).toDouble(), 0),
            Paint(),
          );
        }
        final picture = recorder.endRecording();
        final capture = (await tester.runAsync(
          () => picture.toImage(width * 2, height),
        ))!;
        final png = (await tester.runAsync(
          () => capture.toByteData(format: ui.ImageByteFormat.png),
        ))!;
        final file = File('$_dir/$_sheetCapture-sheet-indicator.png');
        if (!file.existsSync()) file.writeAsBytesSync(png.buffer.asUint8List());
        for (final image in sheetCaptures) {
          image.dispose();
        }
        capture.dispose();
        picture.dispose();
      }
      for (final brightness in Brightness.values) {
        for (final hc in [false, true]) {
          final ratios = sheetRecords
              .where(
                (r) => r['theme'] == brightness.name && r['highContrast'] == hc,
              )
              .map((r) => r['contrast'] as double);
          debugPrint(
            'Actual sheet ${brightness.name} highContrast=$hc: ${ratios.reduce(math.min).toStringAsFixed(3)}–${ratios.reduce(math.max).toStringAsFixed(3)}',
          );
        }
      }
      if (_requireSheetAA) {
        expect(
          sheetRecords.where((r) => (r['contrast'] as double) < 3),
          isEmpty,
          reason:
              'Actual sheet dash must be at least 3:1 against adjacent pane',
        );
      }
      final report = File('$_dir/composite-measurements.json');
      if (_dir.isNotEmpty && !report.existsSync()) {
        report.writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert({
            'font': describeFixtureFonts(),
            'method': 'Flutter RenderRepaintBoundary raw RGBA. Identical hidden-ink baseline, specified opaque foreground against actual hidden-ink baseline pixels over entire glyph bounding box: conservative minimum, no antialias-fringe penalty. Positive changedInkPixels separately verifies real glyph rendering. Contrast uses WCAG relative luminance. Eight uniform backdrops are controlled extrema, not an arbitrary-photo/video certification.',
            'records': records,
            'actualSheetIndicator': sheetRecords,
          }),
        );
      }
      // This is an evidence probe, not a contrast pass assertion.
      final failing = records
          .where((r) => (r['minimum'] as double) < (r['threshold'] as num))
          .length;
      // ignore: avoid_print
      debugPrint(
        'Measured ${records.length} live text/icon cases; below applicable threshold: $failing. Output dir: ${_dir.isEmpty ? 'none (read-only)' : _dir}',
      );
    },
  );
}
