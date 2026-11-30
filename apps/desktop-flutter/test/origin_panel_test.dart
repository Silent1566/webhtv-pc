import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/glass_dialog.dart';
import 'package:webhtv_pc/ui/glass_widgets.dart';
import 'package:webhtv_pc/ui/origin_panel.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

class _Routes extends NavigatorObserver {
  final List<Route<dynamic>> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route);
  }
}

Future<BuildContext> _host(
  WidgetTester tester, {
  bool reduced = false,
  bool accessibleNavigation = false,
  ThemeData? localTheme,
  _Routes? observer,
  GlobalKey? boundary,
  Widget Function(BuildContext)? body,
  ValueNotifier<MediaQueryData>? media,
}) async {
  late BuildContext entryContext;
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.light(),
        navigatorObservers: [?observer],
        builder: (context, child) {
          final data = MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            accessibleNavigation: accessibleNavigation,
          );
          if (media != null) {
            return ValueListenableBuilder<MediaQueryData>(
              valueListenable: media,
              builder: (_, value, _) => MediaQuery(data: value, child: child!),
            );
          }
          return MediaQuery(data: data, child: child!);
        },
        home: Theme(
          data: localTheme ?? ThemeData.light(),
          child: Builder(
            builder: (context) {
              entryContext = context;
              return Scaffold(
                body: body?.call(context) ?? const SizedBox.expand(),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return entryContext;
}

Widget _content({double height = 120, Key? key}) => SizedBox(
  key: key,
  height: height,
  child: const Center(child: Text('Panel content')),
);

Future<void> _close(WidgetTester tester, BuildContext context) async {
  Navigator.of(context, rootNavigator: true).pop();
  await tester.pumpAndSettle();
}

Rect _paneRect(WidgetTester tester) => tester.getRect(find.byType(GlassPane));

void main() {
  setUpAll(() async {
    await loadFixtureFonts();
    final file = firstExisting(cjkFontCandidates());
    if (file == null) return;
    final data = ByteData.sublistView(await file.readAsBytes());
    for (final family in ['Roboto', 'Noto Sans CJK SC']) {
      await (FontLoader(family)..addFont(Future.value(data))).load();
    }
  });

  testWidgets('anchor geometry is root-overlay relative in nested navigators', (
    tester,
  ) async {
    final anchor = GlobalKey();
    late BuildContext nestedContext;
    await _host(
      tester,
      body: (_) => Padding(
        padding: const EdgeInsets.only(left: 80, top: 60),
        child: SizedBox(
          width: 500,
          height: 400,
          child: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (context) {
                nestedContext = context;
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(key: anchor, width: 40, height: 30),
                );
              },
            ),
          ),
        ),
      ),
    );
    expect(
      panelOriginRect(nestedContext, anchor),
      const Rect.fromLTWH(80, 60, 40, 30),
    );
  });

  testWidgets('missing detached and zero-sized anchors safely return null', (
    tester,
  ) async {
    final anchor = GlobalKey();
    final context = await _host(
      tester,
      body: (_) => SizedBox(key: anchor, width: 0, height: 0),
    );
    expect(panelOriginRect(context, GlobalKey()), isNull);
    expect(panelOriginRect(context, anchor), isNull);
    final detachedContext = anchor.currentContext!;
    await tester.pumpWidget(const SizedBox());
    expect(panelOriginRect(detachedContext, anchor), isNull);
  });

  testWidgets('not-yet-laid-out and singularly transformed anchors are safe', (
    tester,
  ) async {
    final anchor = GlobalKey();
    Rect? beforeLayout;
    await _host(
      tester,
      body: (context) => Stack(
        children: [
          Positioned(
            left: 10,
            top: 10,
            child: SizedBox(key: anchor, width: 40, height: 30),
          ),
          LayoutBuilder(
            builder: (_, _) {
              beforeLayout = panelOriginRect(context, anchor);
              return const SizedBox();
            },
          ),
        ],
      ),
    );
    expect(beforeLayout, isNull);
    final context = await _host(
      tester,
      body: (_) => Transform.scale(
        scale: 0,
        child: SizedBox(key: anchor, width: 40, height: 30),
      ),
    );
    expect(panelOriginRect(context, anchor), isNull);
  });

  testWidgets('route captures local theme and uses root modal return values', (
    tester,
  ) async {
    final routes = _Routes();
    final local = ThemeData.dark().copyWith(
      dialogTheme: const DialogThemeData(barrierColor: Color(0x44112233)),
    );
    late BuildContext nestedContext;
    await _host(
      tester,
      observer: routes,
      localTheme: local,
      body: (_) => Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (context) {
            nestedContext = context;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    final invokingTheme = Theme.of(nestedContext);
    ThemeData? renderedTheme;
    final result = showOriginGlassPanel<String>(
      context: nestedContext,
      builder: (context) {
        renderedTheme = Theme.of(context);
        return TextButton(
          onPressed: () => Navigator.pop(context, 'chosen'),
          child: const Text('Choose'),
        );
      },
    );
    await tester.pumpAndSettle();
    expect(routes.pushed.last, isA<DialogRoute<String>>());
    expect(routes.pushed.last, isA<OriginDialogRoute<String>>());
    expect(
      (routes.pushed.last as ModalRoute).barrierColor,
      const Color(0x44112233),
    );
    expect(renderedTheme, invokingTheme);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(GlassPane), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(ImageFiltered), findsNothing);
    await tester.tap(find.text('Choose'));
    await tester.pumpAndSettle();
    expect(await result, 'chosen');
    expect(Navigator.of(nestedContext).canPop(), isFalse);
  });

  testWidgets(
    'direct route preserves builder type settings and default glass barrier',
    (tester) async {
      final context = await _host(tester, localTheme: ThemeData.dark());
      const settings = RouteSettings(name: 'origin-test');
      final route = OriginDialogRoute<int>(
        context: context,
        settings: settings,
        builder: (_) => const AlertDialog(content: Text('Unchanged builder')),
      );
      expect(route.settings, settings);
      expect(route.barrierColor, glassBarrierColor(context));
      expect(route.transitionDuration, const Duration(milliseconds: 200));
      expect(
        route.reverseTransitionDuration,
        const Duration(milliseconds: 120),
      );
      final result = Navigator.of(context).push(route);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      Navigator.of(context).pop(7);
      await tester.pumpAndSettle();
      expect(await result, 7);
    },
  );

  testWidgets('explicit barrier wins and outside dismiss allows reopen', (
    tester,
  ) async {
    final routes = _Routes();
    final context = await _host(tester, observer: routes);
    final result = showOriginGlassPanel<String>(
      context: context,
      barrierColor: const Color(0x12345678),
      origin: const Rect.fromLTWH(100, 50, 40, 30),
      builder: (_) => _content(),
    );
    await tester.pumpAndSettle();
    expect(
      (routes.pushed.last as ModalRoute).barrierColor,
      const Color(0x12345678),
    );
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(find.byType(GlassPane), findsNothing);
    showOriginGlassPanel<void>(context: context, builder: (_) => _content());
    await tester.pumpAndSettle();
    expect(find.byType(GlassPane), findsOneWidget);
    await _close(tester, context);
  });

  testWidgets('popover prefers below top trigger and above bottom trigger', (
    tester,
  ) async {
    final context = await _host(tester);
    showOriginGlassPanel<void>(
      context: context,
      maxWidth: 240,
      origin: const Rect.fromLTWH(100, 40, 50, 30),
      builder: (_) => _content(),
    );
    await tester.pumpAndSettle();
    expect(_paneRect(tester), const Rect.fromLTWH(100, 78, 240, 120));
    await _close(tester, context);
    showOriginGlassPanel<void>(
      context: context,
      maxWidth: 240,
      origin: const Rect.fromLTWH(700, 530, 50, 30),
      builder: (_) => _content(),
    );
    await tester.pumpAndSettle();
    expect(_paneRect(tester), const Rect.fromLTWH(536, 402, 240, 120));
    await _close(tester, context);
  });

  testWidgets('popover flips when preferred side is too short', (tester) async {
    final context = await _host(tester);
    showOriginGlassPanel<void>(
      context: context,
      maxWidth: 240,
      origin: const Rect.fromLTWH(100, 280, 40, 20),
      builder: (_) => _content(height: 260),
    );
    await tester.pumpAndSettle();
    expect(_paneRect(tester).top, 308);
    await _close(tester, context);
  });

  testWidgets(
    'null origin centers a bounded panel instead of using invalid geometry',
    (tester) async {
      final context = await _host(tester);
      showOriginGlassPanel<void>(
        context: context,
        maxWidth: 240,
        builder: (_) => _content(),
      );
      await tester.pumpAndSettle();
      expect(_paneRect(tester), const Rect.fromLTWH(280, 240, 240, 120));
      await _close(tester, context);
    },
  );

  testWidgets(
    'resize safe area keyboard and oversized content stay bounded and scroll',
    (tester) async {
      final media = ValueNotifier(const MediaQueryData(size: Size(800, 600)));
      addTearDown(media.dispose);
      final context = await _host(tester, media: media);
      showOriginGlassPanel<void>(
        context: context,
        origin: const Rect.fromLTWH(760, 550, 30, 30),
        builder: (_) => Column(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(
            30,
            (index) => SizedBox(
              height: 48,
              child: TextButton(onPressed: () {}, child: Text('Track $index')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_paneRect(tester).bottom, lessThanOrEqualTo(576));
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, -1300),
      );
      await tester.pumpAndSettle();
      expect(find.text('Track 29').hitTestable(), findsOneWidget);
      tester.view.physicalSize = const Size(360, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      media.value = const MediaQueryData(
        size: Size(360, 480),
        padding: EdgeInsets.fromLTRB(12, 20, 16, 0),
        viewInsets: EdgeInsets.only(bottom: 160),
        textScaler: TextScaler.linear(2),
      );
      await tester.pumpAndSettle();
      final rect = _paneRect(tester);
      expect(rect.left, greaterThanOrEqualTo(36));
      expect(rect.right, lessThanOrEqualTo(320));
      expect(rect.top, greaterThanOrEqualTo(44));
      expect(rect.bottom, lessThanOrEqualTo(296));
      expect(tester.takeException(), isNull);
      await _close(tester, context);
    },
  );

  testWidgets(
    'focus loops within panel Escape dismisses and restores trigger',
    (tester) async {
      final trigger = FocusNode();
      final first = FocusNode();
      final last = FocusNode();
      addTearDown(trigger.dispose);
      addTearDown(first.dispose);
      addTearDown(last.dispose);
      await _host(
        tester,
        body: (context) => Center(
          child: TextButton(
            focusNode: trigger,
            onPressed: () => showOriginGlassPanel<void>(
              context: context,
              builder: (_) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    autofocus: true,
                    focusNode: first,
                    onPressed: () {},
                    child: const Text('First'),
                  ),
                  TextButton(
                    focusNode: last,
                    onPressed: () {},
                    child: const Text('Last'),
                  ),
                ],
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      );
      trigger.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(first.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(last.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(first.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(GlassPane), findsNothing);
      expect(trigger.hasFocus, isTrue);
    },
  );

  for (final accessible in [false, true]) {
    testWidgets(
      'reduced motion has no spatial transition or route delay accessible=$accessible',
      (tester) async {
        final context = await _host(
          tester,
          reduced: !accessible,
          accessibleNavigation: accessible,
        );
        final route = OriginDialogRoute<void>(
          context: context,
          origin: const Rect.fromLTWH(20, 20, 40, 30),
          builder: (_) =>
              const Dialog(child: SizedBox(width: 240, height: 120)),
        );
        expect(route.transitionDuration, Duration.zero);
        expect(route.reverseTransitionDuration, Duration.zero);
        Navigator.of(context).push(route);
        await tester.pump();
        final before = tester.getRect(find.byType(Dialog));
        await tester.pump(const Duration(milliseconds: 1));
        expect(route.animation!.isCompleted, isTrue);
        expect(tester.getRect(find.byType(Dialog)), before);
        Navigator.of(context).pop();
        await tester.pump();
        await tester.pump();
        expect(find.byType(Dialog), findsNothing);
      },
    );
  }

  testWidgets('only the panel page moves and interrupted reverse can reopen', (
    tester,
  ) async {
    const underlyingKey = ValueKey('underlying');
    final context = await _host(
      tester,
      body: (_) => const SizedBox(key: underlyingKey, width: 400, height: 250),
    );
    final initial = tester.getRect(find.byKey(underlyingKey));
    final route = OriginDialogRoute<void>(
      context: context,
      origin: const Rect.fromLTWH(10, 10, 30, 30),
      builder: (_) => const Dialog(child: SizedBox(width: 400, height: 250)),
    );
    Navigator.of(context).push(route);
    await tester.pump();
    final start = tester.getRect(find.byType(Dialog));
    await tester.pump(const Duration(milliseconds: 60));
    final middle = tester.getRect(find.byType(Dialog));
    expect(middle.size, start.size);
    expect(middle.center.dx, greaterThan(start.center.dx));
    expect(middle.center.dy, greaterThan(start.center.dy));
    expect(tester.getRect(find.byKey(underlyingKey)), initial);
    Navigator.of(context).pop();
    await tester.pump(const Duration(milliseconds: 20));
    final next = OriginDialogRoute<void>(
      context: context,
      builder: (_) => const AlertDialog(content: Text('Reopened')),
    );
    Navigator.of(context).push(next);
    await tester.pumpAndSettle();
    expect(find.text('Reopened'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _close(tester, context);
  });

  for (final brightness in Brightness.values) {
    for (final compact in [false, true]) {
      testWidgets(
        'rendered bounded panel fixture ${brightness.name} compact=$compact',
        (tester) async {
          if (compact) {
            tester.view.physicalSize = const Size(360, 480);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
          }
          final boundary = GlobalKey();
          final theme = buildAppTheme(brightness);
          final context = await _host(
            tester,
            boundary: boundary,
            localTheme: theme.copyWith(
              scaffoldBackgroundColor: theme.colorScheme.surface,
              textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
            ),
          );
          Widget content(BuildContext context) => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Subtitle tracks',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                const Text('Choose a track for this video'),
                for (final label in ['Off', 'English', 'Chinese', 'Japanese'])
                  ListTile(title: Text(label), onTap: () {}),
              ],
            ),
          );
          showGlassDialog<void>(
            context: context,
            builder: (context) => glassDialogShell(
              context,
              blurBackdrop: false,
              constraints: const BoxConstraints(maxWidth: 360),
              child: content(context),
            ),
          );
          await tester.pumpAndSettle();
          await _capture(
            tester,
            boundary,
            '${brightness.name}${compact ? '-compact' : ''}-before',
          );
          await _close(tester, context);
          showOriginGlassPanel<void>(
            context: context,
            maxWidth: 360,
            origin: compact
                ? const Rect.fromLTWH(280, 430, 48, 26)
                : const Rect.fromLTWH(650, 530, 48, 36),
            builder: content,
          );
          await tester.pumpAndSettle();
          expect(_paneRect(tester).bottom, lessThan(compact ? 430 : 530));
          expect(
            _paneRect(tester).right,
            lessThanOrEqualTo(compact ? 336 : 776),
          );
          await _capture(
            tester,
            boundary,
            '${brightness.name}${compact ? '-compact' : ''}-after',
          );
          await _close(tester, context);
        },
      );
    }
  }
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  if (!const bool.fromEnvironment('ORIGIN_PANEL_CAPTURE')) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('../../.local/atrium-evidence/core/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
