import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/app.dart';
import 'package:webhtv_pc/ui/shell_dock_auto_hide.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/tokens.dart';

import 'shell_redesign_visual_test.dart' show mountShellRoot;
import 'site_picker_origin_visual_test.dart'
    show StationFixture, loadStationFonts;

const _evidence = '../../.local/dock-autohide-evidence';
final _dock = find.byKey(const ValueKey('shell-dock'));
final _first = find.byKey(const ValueKey('shell-dock-item-0'));

bool _hitsDock(WidgetTester tester, Offset point) {
  final render = tester.renderObject(_dock);
  return tester
      .hitTestOnBinding(point)
      .path
      .any((entry) => entry.target == render);
}

Future<StationFixture> _fixture(WidgetTester tester) async {
  final fixture = (await tester.runAsync(StationFixture.create))!;
  addTearDown(fixture.dispose);
  return fixture;
}

Future<void> _seedArt(WidgetTester tester, StationFixture fixture) async {
  await tester.runAsync(() async {
    final cache = PaintingBinding.instance.imageCache;
    for (var i = 0; i < 8; i++) {
      final file = File.fromUri(
        File(
          '../../.local/atrium-overlay-evidence/core/synthetic-poster-$i.png',
        ).absolute.uri,
      );
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final frame = await codec.getNextFrame();
      codec.dispose();
      final provider = FileImage(file);
      final key = await provider.obtainKey(ImageConfiguration.empty);
      cache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(
          Future.value(ImageInfo(image: frame.image)),
        ),
      );
    }
  });
  addTearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });
  for (var i = 0; i < 40; i++) {
    fixture.state.database!.upsertHistory(
      sourceKey: fixture.state.activeSourceKey,
      siteKey: 'alpha',
      vodId: 'art-$i',
      vodName: '合成海报 ${i.toString().padLeft(2, '0')}',
      vodPic: File(
        '../../.local/atrium-overlay-evidence/core/synthetic-poster-${i % 8}.png',
      ).absolute.uri.toString(),
      flag: 'local',
      episodeName: '第 1 集',
      episodeId: 'art-$i',
      positionMs: 30000,
      durationMs: 120000,
      updatedAt: 100000 + i,
    );
  }
}

Future<void> _capture(
  WidgetTester tester,
  GlobalKey boundary,
  String name,
) async {
  await tester.runAsync(() async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await render.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final file = File('$_evidence/$name.png');
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await file.writeAsBytes(bytes.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _finishHide(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 2000));
  await tester.pump(AppMotion.fast);
}

double _opacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find.ancestor(of: _dock, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

class _Harness extends StatefulWidget {
  const _Harness({super.key});
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  bool accessible = false;
  bool instant = false;
  bool present = true;
  double textScale = 1;
  final dockWidth = ValueNotifier<double?>(null);
  int selected = 0;
  int taps = 0;
  int signals = 0;
  final externalFocus = FocusNode(debugLabel: 'page control');
  final pageScroll = ScrollController();

  @override
  void dispose() {
    dockWidth.dispose();
    externalFocus.dispose();
    pageScroll.dispose();
    super.dispose();
  }

  void update(VoidCallback change) => setState(change);

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: buildAppTheme(Brightness.dark),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        accessibleNavigation: accessible,
        disableAnimations: instant,
        textScaler: TextScaler.linear(textScale),
      ),
      child: child!,
    ),
    home: Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: Listener(
              onPointerSignal: (_) => signals++,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: ListView(
                  controller: pageScroll,
                  children: [
                    TextButton(
                      focusNode: externalFocus,
                      onPressed: () {},
                      child: const Text('Page control'),
                    ),
                    const SizedBox(
                      height: 2000,
                      child: ColoredBox(color: Color(0xFF386D83)),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (present)
            Positioned.fill(
              child: ShellDockAutoHide(
                child: ValueListenableBuilder<double?>(
                  valueListenable: dockWidth,
                  builder: (context, width, child) => ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: width ?? double.infinity,
                    ),
                    child: child,
                  ),
                  child: ShellDock(
                    selectedIndex: selected,
                    onDestinationSelected: (index) =>
                        setState(() => selected = index),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

Future<_HarnessState> _mount(
  WidgetTester tester, {
  Size size = const Size(1280, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final key = GlobalKey<_HarnessState>();
  await tester.pumpWidget(_Harness(key: key));
  return key.currentState!;
}

void main() {
  setUpAll(loadStationFonts);

  for (final margin in [0.0, 24.0]) {
    testWidgets('continuous 150ms dwell in original Dock and margin $margin', (
      tester,
    ) async {
      final host = await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final point = margin == 0
          ? rect.center
          : Offset(rect.left - margin, rect.center.dy);
      await mouse.addPointer(location: point);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await mouse.moveTo(point + const Offset(1, 0));
      host.update(() {});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 49));
      expect(_hitsDock(tester, rect.center), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 1);
      await mouse.removePointer();
    });
  }

  testWidgets('bottom 24px is immediate but 25px requires dwell', (
    tester,
  ) async {
    await _mount(tester);
    final rect = tester.getRect(_dock);
    await _finishHide(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(640, 775));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 149));
    expect(_hitsDock(tester, rect.center), isFalse);
    await mouse.moveTo(const Offset(640, 776));
    await tester.pump();
    expect(_hitsDock(tester, rect.center), isTrue);
    await mouse.removePointer();
  });

  testWidgets(
    'far bottom corners never wake and expanded edge excludes outside',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 799));
      for (final point in [
        const Offset(1, 799),
        const Offset(1279, 799),
        Offset(rect.left - 25, 799),
        Offset(rect.right + 24, 799),
      ]) {
        await mouse.moveTo(point);
        await tester.pump(const Duration(milliseconds: 200));
        expect(_hitsDock(tester, rect.center), isFalse);
      }
      await mouse.moveTo(Offset(rect.left - 24, 799));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'brief pass and exit at 149 cancel dwell and reentry gets fresh 150',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: rect.center);
      await tester.pump(const Duration(milliseconds: 149));
      await mouse.moveTo(Offset(rect.left - 25, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 1));
      expect(_hitsDock(tester, rect.center), isFalse);
      await mouse.moveTo(rect.center);
      await tester.pump(const Duration(milliseconds: 149));
      expect(_hitsDock(tester, rect.center), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await mouse.removePointer();
    },
  );

  testWidgets(
    '25px above bottom dwells and exact Dock top excludes one pixel above',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset(rect.center.dx, rect.top - 1));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_hitsDock(tester, rect.center), isFalse);
      await mouse.moveTo(Offset(rect.center.dx, rect.top));
      await tester.pump(const Duration(milliseconds: 149));
      expect(_hitsDock(tester, rect.center), isFalse);
      await mouse.moveTo(const Offset(640, 775));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'visible expanded margin and gap hold until actual exit plus 800',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 799));
      await tester.pump();
      await tester.pump(AppMotion.fast);
      for (final point in [
        const Offset(640, 785),
        Offset(rect.left - 24, rect.center.dy),
        rect.center,
      ]) {
        await mouse.moveTo(point);
        await tester.pump(const Duration(seconds: 2));
        expect(_hitsDock(tester, rect.center), isTrue);
      }
      await mouse.moveTo(Offset(rect.left - 25, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 799));
      expect(_hitsDock(tester, rect.center), isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_hitsDock(tester, rect.center), isFalse);
      await mouse.removePointer();
    },
  );

  testWidgets('narrow Dock expansion clamps to wrapper without a hit layer', (
    tester,
  ) async {
    final host = await _mount(tester, size: const Size(420, 800));
    final rect = tester.getRect(_dock);
    expect(rect.left, 16);
    await _finishHide(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset(-1, rect.center.dy));
    await tester.pump(const Duration(milliseconds: 200));
    expect(_hitsDock(tester, rect.center), isFalse);
    await mouse.moveTo(Offset(0, rect.center.dy));
    final before = host.taps;
    await mouse.down(Offset(0, rect.center.dy));
    await mouse.up();
    await tester.pump();
    expect(host.taps, before + 1);
    await tester.pump(const Duration(milliseconds: 149));
    expect(_hitsDock(tester, rect.center), isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(_hitsDock(tester, rect.center), isTrue);
    await mouse.removePointer();
  });

  testWidgets('real hidden mouse tap and scroll pass through during dwell', (
    tester,
  ) async {
    final host = await _mount(tester);
    final rect = tester.getRect(_dock);
    await _finishHide(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: rect.center);
    await tester.pump(const Duration(milliseconds: 50));
    await mouse.down(rect.center);
    await mouse.up();
    await tester.pump();
    expect(host.taps, 1);
    expect(host.selected, 0);
    expect(_hitsDock(tester, rect.center), isFalse);
    final offset = host.pageScroll.offset;
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: rect.center,
        scrollDelta: const Offset(0, 60),
      ),
    );
    await tester.pump();
    expect(host.signals, 1);
    expect(host.pageScroll.offset, greaterThan(offset));
    await tester.pump(const Duration(milliseconds: 99));
    expect(_hitsDock(tester, rect.center), isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(_hitsDock(tester, rect.center), isTrue);
    await mouse.removePointer();
  });

  testWidgets(
    'pointer removal cancels dwell and clears cached position on resize',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: rect.center);
      await tester.pump(const Duration(milliseconds: 149));
      await mouse.removePointer();
      tester.view.physicalSize = const Size(1280, 780);
      await tester.pump(const Duration(milliseconds: 200));
      expect(_opacity(tester), 0);
      expect(_hitsDock(tester, tester.getRect(_dock).center), isFalse);
    },
  );

  testWidgets(
    'stationary width shrink cancels dwell and expansion starts fresh',
    (tester) async {
      final host = await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final point = Offset(rect.left - 20, rect.center.dy);
      await mouse.addPointer(location: point);
      await tester.pump(const Duration(milliseconds: 149));
      host.dockWidth.value = 300;
      await tester.pump();
      expect(tester.getRect(_dock).left - 24, greaterThan(point.dx));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_hitsDock(tester, tester.getRect(_dock).center), isFalse);
      host.dockWidth.value = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 149));
      expect(_hitsDock(tester, rect.center), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'stationary text scale relayout starts dwell and shrink releases hold',
    (tester) async {
      final host = await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final point = Offset(rect.left - 30, rect.center.dy);
      await mouse.addPointer(location: point);
      await tester.pump(const Duration(milliseconds: 200));
      expect(_hitsDock(tester, rect.center), isFalse);
      host.update(() => host.textScale = 2);
      await tester.pump();
      expect(tester.getRect(_dock).left - 24, lessThan(point.dx));
      await tester.pump(const Duration(milliseconds: 149));
      expect(_hitsDock(tester, rect.center), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      host.update(() => host.textScale = 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(_hitsDock(tester, rect.center), isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_hitsDock(tester, rect.center), isFalse);
      await mouse.removePointer();
    },
  );

  testWidgets('dwell expiry rechecks geometry changed on the expiry frame', (
    tester,
  ) async {
    final host = await _mount(tester);
    final rect = tester.getRect(_dock);
    await _finishHide(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final point = Offset(rect.left - 20, rect.center.dy);
    await mouse.addPointer(location: point);
    await tester.pump(const Duration(milliseconds: 149));
    host.dockWidth.value = 300;
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(tester.getRect(_dock).left - 24, greaterThan(point.dx));
    expect(_hitsDock(tester, tester.getRect(_dock).center), isFalse);
    await mouse.removePointer();
  });

  testWidgets('pending dwell dispose leaves no wake or timer after remount', (
    tester,
  ) async {
    final host = await _mount(tester);
    final rect = tester.getRect(_dock);
    await _finishHide(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: rect.center);
    await tester.pump(const Duration(milliseconds: 149));
    host.update(() => host.present = false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(ShellDockAutoHide), findsNothing);
    expect(tester.takeException(), isNull);
    await mouse.removePointer();
    host.update(() => host.present = true);
    await tester.pump();
    await _finishHide(tester);
    expect(_opacity(tester), 0);
  });

  testWidgets(
    'accessibility cancels dwell then stationary region hold releases on exit',
    (tester) async {
      final host = await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: rect.center);
      await tester.pump(const Duration(milliseconds: 100));
      host.update(() => host.accessible = true);
      await tester.pump();
      expect(_opacity(tester), 1);
      host.update(() => host.accessible = false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(_opacity(tester), 1);
      await mouse.moveTo(const Offset(1, 400));
      await tester.pump(const Duration(milliseconds: 799));
      expect(_hitsDock(tester, rect.center), isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_hitsDock(tester, rect.center), isFalse);
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'pending dwell focus reveal survives geometry changes then blur delays hide',
    (tester) async {
      final host = await _mount(tester);
      host.externalFocus.requestFocus();
      await tester.pump();
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset(rect.left - 20, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock 0');
      host.dockWidth.value = 300;
      tester.view.physicalSize = const Size(1280, 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(_opacity(tester), 1);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock 0');
      host.externalFocus.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(_hitsDock(tester, tester.getRect(_dock).center), isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_hitsDock(tester, tester.getRect(_dock).center), isFalse);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'pending dwell modal reveal survives covered resize and pop resumes delay',
    (tester) async {
      final host = await _mount(tester);
      host.externalFocus.requestFocus();
      await tester.pump();
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset(rect.left - 20, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 100));
      final context = tester.element(_first);
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      );
      await tester.pump();
      expect(_opacity(tester), 1);
      host.dockWidth.value = 300;
      tester.view.physicalSize = const Size(1280, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final focus = FocusManager.instance.primaryFocus;
      await tester.pump(const Duration(seconds: 3));
      expect(_opacity(tester), 1);
      expect(tester.getRect(_dock).top, 904);
      expect(FocusManager.instance.primaryFocus, same(focus));
      Navigator.of(context).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'pressed gesture holds through geometry change and releases with 800 delay',
    (tester) async {
      final host = await _mount(tester);
      final touch = await tester.startGesture(tester.getRect(_dock).center);
      await touch.moveTo(const Offset(20, 350));
      host.update(() => host.textScale = 2);
      tester.view.physicalSize = const Size(1280, 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(_opacity(tester), 1);
      await touch.up();
      await tester.pump(const Duration(milliseconds: 799));
      expect(_hitsDock(tester, tester.getRect(_dock).center), isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_hitsDock(tester, tester.getRect(_dock).center), isFalse);
    },
  );

  testWidgets(
    'right expanded margin dwells and narrow right edge clamps to wrapper',
    (tester) async {
      await _mount(tester);
      var rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset(rect.right + 24, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_hitsDock(tester, rect.center), isFalse);
      await mouse.moveTo(Offset(rect.right + 23, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 149));
      expect(_hitsDock(tester, rect.center), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await mouse.removePointer();
      tester.view.physicalSize = const Size(420, 800);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      rect = tester.getRect(_dock);
      expect(rect.right, 404);
      final second = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await second.addPointer(location: const Offset(420, 799));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_hitsDock(tester, rect.center), isFalse);
      await second.moveTo(const Offset(419, 799));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await second.removePointer();
    },
  );

  testWidgets('exact initial 1999 plus 1 and completed paint-only fade', (
    tester,
  ) async {
    await _mount(tester);
    final rect = tester.getRect(_dock);
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(milliseconds: 1999));
    expect(_opacity(tester), 1);
    expect(_hitsDock(tester, rect.center), isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(_hitsDock(tester, rect.center), isFalse);
    await tester.pump(AppMotion.fast);
    expect(_opacity(tester), 0);
    expect(tester.getRect(_dock), rect);
  });

  testWidgets('real hover leave 799 plus 1 reenter cancels stale hide', (
    tester,
  ) async {
    await _mount(tester);
    final rect = tester.getRect(_dock);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: rect.center);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(_opacity(tester), 1);
    await mouse.moveTo(const Offset(5, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 799));
    expect(_hitsDock(tester, rect.center), isTrue);
    await mouse.moveTo(rect.center);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_opacity(tester), 1);
    await mouse.moveTo(const Offset(5, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_opacity(tester), inExclusiveRange(0, 1));
    await mouse.moveTo(const Offset(640, 799));
    await tester.pump();
    await tester.pump(AppMotion.fast);
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(seconds: 3));
    expect(_opacity(tester), 1);
    await mouse.removePointer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(AppMotion.fast);
    expect(_opacity(tester), 0);
  });

  testWidgets(
    'passive 24px edge bridges 16px bottom gap without broad hover box',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 775));
      await tester.pump();
      expect(_opacity(tester), 0);
      await mouse.moveTo(const Offset(640, 776));
      await tester.pump();
      expect(_hitsDock(tester, rect.center), isTrue);
      await tester.pump(AppMotion.fast);
      await mouse.moveTo(const Offset(640, 785));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_opacity(tester), 1);
      await mouse.moveTo(rect.center);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(_opacity(tester), 1);
      await mouse.moveTo(Offset(rect.left - 25, rect.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
      await mouse.removePointer();
    },
  );

  testWidgets('stationary edge mouse releases hold after taller resize', (
    tester,
  ) async {
    await _mount(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 400));
    try {
      await _finishHide(tester);
      await mouse.moveTo(const Offset(640, 799));
      await tester.pump();
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 1);
      tester.view.physicalSize = const Size(1280, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
    } finally {
      await mouse.removePointer();
    }
  });

  testWidgets(
    'stationary mouse reveals when shorter resize brings edge to it',
    (tester) async {
      await _mount(tester, size: const Size(1280, 1000));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 799));
      try {
        await _finishHide(tester);
        expect(_opacity(tester), 0);
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pump();
        await tester.pump();
        await tester.pump(AppMotion.fast);
        expect(_opacity(tester), 1);
        await tester.pump(const Duration(seconds: 3));
        expect(_opacity(tester), 1);
      } finally {
        await mouse.removePointer();
      }
    },
  );

  testWidgets(
    'page taps scroll pass through top bottom outside and exact hidden Dock',
    (tester) async {
      final host = await _mount(tester);
      final rect = tester.getRect(_dock);
      for (final point in [
        const Offset(10, 100),
        const Offset(10, 799),
        Offset(rect.left - 4, rect.center.dy),
      ]) {
        final before = host.taps;
        await tester.tapAt(point);
        await tester.pump();
        expect(host.taps, before + 1);
      }
      await _finishHide(tester);
      expect(_opacity(tester), 0);
      final before = host.taps;
      await tester.tapAt(rect.center);
      await tester.pump();
      expect(host.taps, before + 1);
      expect(_opacity(tester), 0);
      final offset = host.pageScroll.offset;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: rect.center,
          scrollDelta: const Offset(0, 60),
        ),
      );
      await tester.pump();
      expect(host.signals, 1);
      expect(host.pageScroll.offset, greaterThan(offset));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 400));
      await mouse.moveTo(const Offset(640, 799));
      await tester.pump();
      await tester.pump(AppMotion.fast);
      final taps = host.taps;
      await tester.tapAt(const Offset(640, 799));
      await tester.pump();
      expect(host.taps, taps + 1);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'Dock press drag outside holds until release and cancel releases state',
    (tester) async {
      await _mount(tester);
      final rect = tester.getRect(_dock);
      final touch = await tester.startGesture(rect.center);
      await touch.moveTo(const Offset(20, 350));
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(_opacity(tester), 1);
      await touch.up();
      await tester.pump(const Duration(milliseconds: 799));
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 799));
      await tester.pump();
      await tester.pump(AppMotion.fast);
      await mouse.removePointer();
      final second = await tester.startGesture(rect.center);
      await second.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
    },
  );

  testWidgets('trackpad pan zoom holds across exit and scroll cancels hide', (
    tester,
  ) async {
    await _mount(tester);
    final rect = tester.getRect(_dock);
    await tester.sendEventToBinding(
      PointerPanZoomStartEvent(pointer: 88, position: rect.center),
    );
    await tester.pump(const Duration(seconds: 4));
    expect(_opacity(tester), 1);
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(
        pointer: 88,
        position: const Offset(10, 400),
        pan: const Offset(20, 0),
      ),
    );
    await tester.pump(const Duration(seconds: 3));
    expect(_opacity(tester), 1);
    await tester.sendEventToBinding(
      PointerPanZoomEndEvent(pointer: 88, position: const Offset(10, 400)),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: rect.center,
        scrollDelta: const Offset(20, 0),
      ),
    );
    await tester.pump(const Duration(milliseconds: 799));
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(AppMotion.fast);
    expect(_opacity(tester), 0);
  });

  testWidgets('Tab keeps original controls focusable and blur resumes delay', (
    tester,
  ) async {
    final host = await _mount(tester);
    host.externalFocus.requestFocus();
    await tester.pump();
    await _finishHide(tester);
    expect(_opacity(tester), 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock 0');
    await tester.pump(AppMotion.fast);
    await tester.pump(const Duration(seconds: 4));
    expect(_opacity(tester), 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock 1');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(host.selected, 1);
    host.externalFocus.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 799));
    expect(_opacity(tester), 1);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(AppMotion.fast);
    expect(_opacity(tester), 0);
  });

  testWidgets(
    'native modal immediate reveal holds focus and closing resumes idle',
    (tester) async {
      final host = await _mount(tester);
      host.externalFocus.requestFocus();
      await tester.pump();
      await _finishHide(tester);
      expect(_opacity(tester), 0);
      final context = tester.element(_first);
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      );
      await tester.pump();
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 300));
      final focus = FocusManager.instance.primaryFocus;
      await tester.pump(const Duration(seconds: 6));
      expect(_opacity(tester), 1);
      expect(FocusManager.instance.primaryFocus, focus);
      Navigator.of(context).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
    },
  );

  testWidgets(
    'MediaQuery accessibility preference always shows and returns to idle',
    (tester) async {
      final host = await _mount(tester);
      await _finishHide(tester);
      expect(_opacity(tester), 0);
      host.update(() => host.accessible = true);
      await tester.pump();
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(seconds: 6));
      expect(_opacity(tester), 1);
      host.update(() => host.accessible = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      expect(_opacity(tester), 0);
    },
  );

  testWidgets(
    'MediaQuery disableAnimations changes midfade and keeps delay rules',
    (tester) async {
      final host = await _mount(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 40));
      expect(_opacity(tester), inExclusiveRange(0, 1));
      host.update(() => host.instant = true);
      await tester.pump();
      expect(_opacity(tester), 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(640, 799));
      await tester.pump();
      expect(_opacity(tester), 1);
      await mouse.moveTo(const Offset(10, 400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(_opacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_opacity(tester), 0);
      host.update(() => host.instant = false);
      await tester.pump();
      await mouse.moveTo(const Offset(640, 799));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(_opacity(tester), inExclusiveRange(0, 1));
      await tester.pump(AppMotion.fast);
      await mouse.removePointer();
    },
  );

  testWidgets('pending initial leave and animation resources dispose cleanly', (
    tester,
  ) async {
    final host = await _mount(tester);
    host.update(() => host.present = false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
    host.update(() => host.present = true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 30));
    host.update(() => host.present = false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'rapid resize rebuild retains Dock focus offset and natural bounds',
    (tester) async {
      final host = await _mount(tester, size: const Size(420, 640));
      final state = tester.state(find.byType(ShellDock));
      final scrollable = find
          .descendant(
            of: find.byType(ShellDock),
            matching: find.byType(Scrollable),
          )
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(position.maxScrollExtent / 2);
      await tester.pump();
      final offset = position.pixels;
      for (final size in [const Size(440, 660), const Size(420, 640)]) {
        tester.view.physicalSize = size;
        host.update(() => host.selected = 4);
        await tester.pump();
        expect(tester.state(find.byType(ShellDock)), same(state));
        expect(
          tester.state<ScrollableState>(scrollable).position,
          same(position),
        );
        expect(position.pixels, offset);
        expect(tester.getRect(_dock).bottom, size.height - 16);
        expect(tester.getRect(_dock).width, lessThanOrEqualTo(size.width - 32));
      }
      host.externalFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      final context = tester.element(_first);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Page route')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      Navigator.of(context).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.state(find.byType(ShellDock)), same(state));
      expect(FocusManager.instance.primaryFocus, focused);
    },
  );
  final phase = Platform.environment['DOCK_AUTOHIDE_CAPTURE_PHASE'];
  for (final brightness in Brightness.values) {
    testWidgets('matched rich root capture ${brightness.name}', (tester) async {
      final fixture = await _fixture(tester);
      await _seedArt(tester, fixture);
      final boundary = await mountShellRoot(
        tester,
        fixture,
        brightness: brightness,
      );
      await tester.tap(find.byKey(const ValueKey('shell-dock-item-4')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final grid = find.byKey(const ValueKey('history-grid'));
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)).first,
          )
          .position;
      position.jumpTo(240);
      await tester.pump();
      expect(
        tester
            .widgetList<RawImage>(find.byType(RawImage))
            .where((w) => w.image != null)
            .length,
        greaterThanOrEqualTo(5),
      );
      final rect = tester.getRect(_dock);
      final header = tester.getRect(find.byType(ShellHeader));
      final viewport = tester.getRect(grid);
      if (phase != null) {
        await _capture(tester, boundary, '$phase-${brightness.name}-visible');
      }
      if (phase == 'after') {
        await _finishHide(tester);
        expect(_hitsDock(tester, rect.center), isFalse);
        expect(tester.getRect(find.byType(ShellHeader)), header);
        expect(tester.getRect(grid), viewport);
        expect(position.pixels, 240);
        expect(viewport.bottom, 800);
        await _capture(tester, boundary, 'after-${brightness.name}-hidden');
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(2, 400));
        await mouse.moveTo(const Offset(640, 799));
        await tester.pump();
        await tester.pump(AppMotion.fast);
        expect(_hitsDock(tester, rect.center), isTrue);
        await _capture(tester, boundary, 'after-${brightness.name}-revealed');
        await mouse.removePointer();
      }
      expect(tester.takeException(), isNull);
    }, skip: phase == null);
  }

  testWidgets(
    'actual history card action and scroll pass through hidden Dock during dwell',
    (tester) async {
      final fixture = await _fixture(tester);
      for (var i = 0; i < 40; i++) {
        fixture.state.database!.upsertHistory(
          sourceKey: fixture.state.activeSourceKey,
          siteKey: 'alpha',
          vodId: 'dwell-$i',
          vodName: 'Dwell history $i',
          flag: 'local',
          episodeName: 'Episode 1',
          episodeId: 'dwell-$i',
          positionMs: 30000,
          durationMs: 120000,
          updatedAt: 100000 + i,
        );
      }
      await mountShellRoot(tester, fixture);
      await tester.tap(find.byKey(const ValueKey('shell-dock-item-4')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('history-bulk-delete')));
      await tester.pump();
      final rect = tester.getRect(_dock);
      final grid = find.byKey(const ValueKey('history-grid'));
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)).first,
          )
          .position;
      final rows = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith('history-row-'),
      );
      final row = rows.evaluate().firstWhere((element) {
        final bounds = tester.getRect(find.byWidget(element.widget));
        return bounds.center.dx > rect.left &&
            bounds.center.dx < rect.right &&
            bounds.contains(Offset(bounds.center.dx, rect.center.dy));
      }).widget;
      final point = Offset(
        tester.getRect(find.byKey(row.key!)).center.dx,
        rect.center.dy,
      );
      expect(rect.contains(point), isTrue);
      expect(point.dy, lessThan(776));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await _finishHide(tester);
      expect(_hitsDock(tester, point), isFalse);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: point);
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.down(point);
      await mouse.up();
      await tester.pump();
      expect(find.text('已选 1 条'), findsOneWidget);
      expect(_hitsDock(tester, point), isFalse);
      final offset = position.pixels;
      await tester.sendEventToBinding(
        PointerScrollEvent(position: point, scrollDelta: const Offset(0, 40)),
      );
      await tester.pump();
      expect(position.pixels, greaterThan(offset));
      await tester.pump(const Duration(milliseconds: 99));
      expect(_hitsDock(tester, point), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(_hitsDock(tester, point), isTrue);
      expect(find.text('已选 1 条'), findsOneWidget);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'actual root hides after initial idle and bottom pointer reveals',
    (tester) async {
      final fixture = await _fixture(tester);
      await mountShellRoot(tester, fixture);
      final rect = tester.getRect(_dock);
      expect(_hitsDock(tester, rect.center), isTrue);
      await _finishHide(tester);
      expect(_hitsDock(tester, rect.center), isFalse);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(4, 300));
      await mouse.moveTo(const Offset(640, 799));
      await tester.pump();
      await tester.pump(AppMotion.fast);
      expect(_hitsDock(tester, rect.center), isTrue);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'actual root native modal reveals hidden Dock without taking focus',
    (tester) async {
      final fixture = await _fixture(tester);
      await mountShellRoot(tester, fixture);
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      expect(_hitsDock(tester, rect.center), isFalse);
      final context = tester.element(_first);
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final focus = FocusManager.instance.primaryFocus;
      expect(focus?.debugLabel, isNot(startsWith('Dock ')));
      await tester.pump(const Duration(seconds: 4));
      expect(tester.getRect(_dock), rect);
      Navigator.of(context).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(AppMotion.fast);
      expect(_hitsDock(tester, rect.center), isFalse);
    },
  );

  testWidgets(
    'actual root all eight keyboard routes keep Dock state focus and header geometry',
    (tester) async {
      final fixture = await _fixture(tester);
      await mountShellRoot(tester, fixture);
      final state = tester.state(find.byType(ShellDock));
      final wrapper = tester.state(find.byType(ShellDockAutoHide));
      final header = tester.getRect(find.byType(ShellHeader));
      final rect = tester.getRect(_dock);
      await _finishHide(tester);
      for (var i = 0; i < 40; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (FocusManager.instance.primaryFocus?.debugLabel == 'Dock 0') break;
      }
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock 0');
      const pages = [
        'HomePage',
        'BrowsePage',
        'LivePage',
        'SearchPage',
        'HistoryPage',
        'FavoritesPage',
        'FollowingPage',
        'SettingsPage',
      ];
      for (var index = 0; index < pages.length; index++) {
        if (index != 0) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == pages[index],
          ),
          findsOneWidget,
        );
        expect(tester.state(find.byType(ShellDock)), same(state));
        expect(tester.state(find.byType(ShellDockAutoHide)), same(wrapper));
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock $index');
        expect(tester.getRect(find.byType(ShellHeader)), header);
        expect(tester.getRect(_dock), rect);
        await tester.pump(const Duration(seconds: 3));
        expect(_opacity(tester), 1);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('actual root real Tab reveals hidden existing buttons', (
    tester,
  ) async {
    final fixture = await _fixture(tester);
    await mountShellRoot(tester, fixture);
    final rect = tester.getRect(_dock);
    await _finishHide(tester);
    expect(_hitsDock(tester, rect.center), isFalse);
    for (var i = 0; i < 40; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      if (FocusManager.instance.primaryFocus?.debugLabel?.startsWith('Dock ') ??
          false) {
        break;
      }
    }
    expect(FocusManager.instance.primaryFocus?.debugLabel, startsWith('Dock '));
    await tester.pump(AppMotion.fast);
    await tester.pump(const Duration(seconds: 5));
    expect(_hitsDock(tester, rect.center), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Dock 1');
  });
}
