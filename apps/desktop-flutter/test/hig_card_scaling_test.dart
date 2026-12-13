import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/layout_scale.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/poster_image.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

const _title = '星海漫游：漫长的中文电影标题与无障碍字幕';
const _subtitle = '更新至第二十四集 · 国语中字';
const _captureKey = ValueKey('card-capture');

class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();
  @override
  double scale(double fontSize) =>
      fontSize <= 11 ? fontSize * 2.4 : fontSize * 1.7;
  @override
  double get textScaleFactor => 1.7;
}

class _State extends AppState {
  _State() : super(paths: AppPaths.resolve(), log: LogService());
  bool global = false;
  int scopeChanges = 0;
  @override
  bool get historyScopeIsGlobal => global;
  @override
  Future<bool> setHistoryScope(String scope) async {
    global = !global;
    scopeChanges++;
    return true;
  }

  bool showCategories = false;
  String? _typeId;
  int categoryCalls = 0;
  int defaultCalls = 0;
  @override
  String? get selectedTypeId => _typeId;
  @override
  SiteResult? get categoryResult => _typeId == null ? null : homeResult;
  @override
  Future<void> loadCategory(
    String typeId, {
    int page = 1,
    Map<String, String>? filters,
  }) async {
    categoryCalls++;
    _typeId = typeId;
    notifyListeners();
  }

  @override
  void selectDefaultListing() {
    defaultCalls++;
    _typeId = null;
    notifyListeners();
  }

  @override
  bool get hasConfig => true;
  @override
  Site get selectedSite => Site(key: 'fixture', name: '星海片库', type: 1, api: '');
  @override
  SiteResult get homeResult => SiteResult(
    classes: showCategories
        ? const [VodClass(typeId: 'films', typeName: '影片分类')]
        : const [],
    list: [
      for (var i = 0; i < 18; i++)
        Vod(
          vodId: '$i',
          vodName: i == 0 ? _title : '星海漫游 $i',
          vodRemarks: _subtitle,
        ),
    ],
  );
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) => [
    for (var i = 0; i < 18; i++)
      PlaybackHistory(
        id: i + 1,
        siteKey: 'fixture',
        vodId: '$i',
        vodName: i == 0 ? _title : '星海漫游 $i',
        flag: '线路一',
        episodeName: _subtitle,
        episodeId: '$i',
        positionMs: 120000,
        durationMs: 3600000,
        updatedAt: 1,
      ),
  ];
  @override
  List<PlaybackHistory> historyLibrary({String? sourceKey}) =>
      recentHistory(sourceKey: sourceKey);
  @override
  List<FavoriteEntry> favorites({String? kind}) => [
    for (var i = 0; i < 18; i++)
      FavoriteEntry(
        id: i + 1,
        kind: 'vod',
        siteKey: 'fixture',
        targetId: '$i',
        title: i == 0 ? _title : '星海漫游 $i',
        subtitle: _subtitle,
        updatedAt: 1,
      ),
  ];
}

Future<void> _pump(
  WidgetTester tester,
  _State state,
  int page,
  double width,
  Brightness brightness,
  TextScaler scaler, {
  bool dock = false,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  final theme = buildAppTheme(brightness);
  TextStyle? fixtureFont(TextStyle? style) =>
      style?.copyWith(fontFamily: 'FixtureCJK');
  ButtonStyle? fixtureButton(ButtonStyle? style) => style?.copyWith(
    textStyle: WidgetStatePropertyAll(
      fixtureFont(style.textStyle?.resolve({})),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme.copyWith(
        scaffoldBackgroundColor: theme.colorScheme.surface,
        textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          hintStyle: fixtureFont(theme.inputDecorationTheme.hintStyle),
          labelStyle: fixtureFont(theme.inputDecorationTheme.labelStyle),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: fixtureButton(theme.outlinedButtonTheme.style),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: fixtureButton(theme.filledButtonTheme.style),
        ),
        textButtonTheme: TextButtonThemeData(
          style: fixtureButton(theme.textButtonTheme.style),
        ),
      ),
      home: MediaQuery(
        data: MediaQueryData(size: Size(width, 900), textScaler: scaler),
        child: RepaintBoundary(
          key: _captureKey,
          child: Scaffold(
            body: Stack(
              children: [
                Positioned.fill(
                  child: ShellDockInsets(
                    bottom: dock ? kShellDockContentClearance : 0,
                    child: switch (page) {
                      0 => ListenableBuilder(
                        listenable: state,
                        builder: (_, _) =>
                            BrowsePage(key: ValueKey(page), state: state),
                      ),
                      1 => HistoryPage(key: ValueKey(page), state: state),
                      _ => FavoritesPage(key: ValueKey(page), state: state),
                    },
                  ),
                ),
                if (dock)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: kShellDockBottomGap,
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
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    expectFontsAvailableOrSkip();
    await loadFixtureFonts();
  });
  testWidgets('capture real CJK browse history favorites baseline and result', (
    tester,
  ) async {
    final phase = Platform.environment['HIG_CARD_CAPTURE'];
    if (phase == null) return;
    final state = _State();
    addTearDown(state.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        for (var page = 0; page < 3; page++) {
          await _pump(
            tester,
            state,
            page,
            640,
            brightness,
            TextScaler.linear(scale),
          );
          final error = tester.takeException();
          if (phase != 'before') {
            expect(error, isNull);
          } else if (error != null) {
            // Record the real baseline even when its page already overflows.
            debugPrint('baseline page $page scale $scale: $error');
          }
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(_captureKey),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            canvas.drawImage(image, Offset(page * 640.0, 0), Paint());
            image.dispose();
          });
        }
        await tester.runAsync(() async {
          final picture = recorder.endRecording();
          final image = await picture.toImage(1920, 900);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          picture.dispose();
          final dir = Directory(
            '../../.superpowers/sdd/2026-12-05-apple-hig-followup/cards',
          );
          await dir.create(recursive: true);
          await File(
            '${dir.path}/$phase-${brightness.name}-${scale.toInt()}x.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
    }
    await tester.pumpWidget(const SizedBox());
  });
  for (final page in [0, 1, 2]) {
    for (final width in [640.0, 1024.0, 1440.0]) {
      for (final brightness in Brightness.values) {
        testWidgets(
          'page $page width $width ${brightness.name} actual text scaling',
          (tester) async {
            final state = _State();
            addTearDown(state.dispose);
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final semantics = tester.ensureSemantics();
            try {
              Size? ordinaryPoster;
              double? ordinaryRow;
              double? ordinaryTitleHeight;
              for (final scaler in [
                TextScaler.noScaling,
                const TextScaler.linear(1.5),
                const TextScaler.linear(2),
                const _NonlinearScaler(),
              ]) {
                await _pump(tester, state, page, width, brightness, scaler);
                expect(tester.takeException(), isNull);
                final title = find.text(_title);
                expect(title, findsOneWidget);
                final paragraph = tester.renderObject<RenderParagraph>(title);
                final size = paragraph.text.style!.fontSize!;
                expect(paragraph.textScaler.scale(size), scaler.scale(size));
                expect(paragraph.maxLines, 1);
                expect(paragraph.overflow, TextOverflow.ellipsis);
                expect(paragraph.text.toPlainText(), _title);
                expect(tester.getSemantics(title).label, contains(_title));
                ordinaryTitleHeight ??= paragraph.size.height;
                if (scaler != TextScaler.noScaling) {
                  expect(
                    paragraph.size.height,
                    greaterThan(ordinaryTitleHeight),
                  );
                }
                final subtitle = tester.renderObject<RenderParagraph>(
                  find.text(_subtitle).first,
                );
                final subtitleSize = subtitle.text.style!.fontSize!;
                expect(
                  subtitle.textScaler.scale(subtitleSize),
                  scaler.scale(subtitleSize),
                );
                final poster = tester.getSize(find.byType(PosterImage).first);
                expect(poster.width / poster.height, closeTo(2 / 3, .001));
                ordinaryPoster ??= poster;
                expect(poster, ordinaryPoster);
                final grid = tester.widget<SliverGrid>(
                  find.byType(SliverGrid).first,
                );
                final delegate =
                    grid.gridDelegate
                        as SliverGridDelegateWithFixedCrossAxisCount;
                final context = tester.element(title);
                final expectedColumns = page == 0
                    ? LayoutScale.columnsFor(
                        width - 32,
                        LayoutScale.cardWidth(context),
                        LayoutScale.gutter(context),
                      )
                    : ((width - 32) / 164).round().clamp(2, 12);
                expect(delegate.crossAxisCount, expectedColumns);
                ordinaryRow ??= delegate.mainAxisExtent;
                if (scaler == TextScaler.noScaling) {
                  expect(
                    delegate.mainAxisExtent,
                    closeTo(poster.height + 48, .001),
                  );
                } else {
                  expect(
                    delegate.mainAxisExtent,
                    greaterThanOrEqualTo(ordinaryRow!),
                  );
                  if (scaler.scale(11) >= 22) {
                    expect(delegate.mainAxisExtent, greaterThan(ordinaryRow));
                  }
                }
                final ink = find
                    .ancestor(of: title, matching: find.byType(InkWell))
                    .first;
                expect(tester.widget<InkWell>(ink).onTap, isNotNull);
                final titleRect = tester.getRect(title);
                final subtitleRect = tester.getRect(find.text(_subtitle).first);
                expect(
                  subtitleRect.top,
                  greaterThanOrEqualTo(titleRect.bottom - .001),
                );
                final renderedExtent =
                    titleRect.height +
                    subtitleRect.height +
                    (page == 0 ? 2 : 0);
                final captionReserve =
                    delegate.mainAxisExtent! -
                    poster.height -
                    (page == 2 ? 4 : 8);
                expect(
                  captionReserve,
                  greaterThanOrEqualTo(renderedExtent - .001),
                );
                expect(
                  tester.getBottomRight(find.text(_subtitle).first).dy,
                  lessThanOrEqualTo(tester.getBottomRight(ink).dy + .001),
                );
              }
            } finally {
              semantics.dispose();
            }
            await tester.pumpWidget(const SizedBox());
          },
        );
      }
    }
  }
  testWidgets(
    'history toolbar retains focused composing search across live layout changes',
    (tester) async {
      final state = _State();
      addTearDown(state.dispose);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pump(
        tester,
        state,
        1,
        1440,
        Brightness.light,
        TextScaler.noScaling,
      );
      await tester.tap(find.byType(TextField));
      await tester.pump();
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      final controller = editable.widget.controller;
      const value = TextEditingValue(
        text: '星海',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      tester.testTextInput.updateEditingValue(value);
      await tester.pump();
      for (final config in [
        (640.0, const TextScaler.linear(2)),
        (1024.0, const _NonlinearScaler()),
        (1440.0, TextScaler.noScaling),
      ]) {
        await _pump(tester, state, 1, config.$1, Brightness.light, config.$2);
        expect(
          tester.state<EditableTextState>(find.byType(EditableText)),
          same(editable),
        );
        expect(editable.widget.controller, same(controller));
        expect(controller.value, value);
        expect(editable.widget.focusNode.hasFocus, isTrue);
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'narrow 2x history scope delete and selection actions remain reachable',
    (tester) async {
      final state = _State();
      addTearDown(state.dispose);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _pump(
        tester,
        state,
        1,
        640,
        Brightness.dark,
        const TextScaler.linear(2),
      );
      await tester.tap(find.byKey(const ValueKey('history-scope-switch')));
      await tester.pumpAndSettle();
      expect(state.scopeChanges, 1);
      expect(find.text('全部来源'), findsOneWidget);
      await tester.longPress(find.byKey(const ValueKey('history-row-1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('history-delete-overlay-1')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('history-delete-done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('history-bulk-delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('history-checkbox-1')));
      await tester.pumpAndSettle();
      expect(find.text('删除选中(1)'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('history-cancel-select')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-checkbox-1')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        state,
        2,
        640,
        Brightness.dark,
        const TextScaler.linear(2),
      );
      await tester.longPress(
        find.byKey(const ValueKey('favorite-card-vod-fixture-0')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('favorite-delete-overlay-vod-fixture-0')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('large browse tabs retain category and keyboard activation', (
    tester,
  ) async {
    final state = _State()..showCategories = true;
    addTearDown(state.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(
      tester,
      state,
      0,
      640,
      Brightness.light,
      const TextScaler.linear(2),
    );
    final category = find.byKey(const ValueKey('browse-tab-films'));
    final initial = find.byKey(const ValueKey('browse-tab-default'));
    Text label(Finder tab) => tester.widget<Text>(
      find.descendant(of: tab, matching: find.byType(Text)).first,
    );
    expect(label(initial).style!.fontWeight, FontWeight.w600);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(state.categoryCalls, 1);
    expect(state.selectedTypeId, 'films');
    expect(label(category).style!.fontWeight, FontWeight.w600);
    await tester.tap(initial);
    await tester.pumpAndSettle();
    expect(state.defaultCalls, 1);
    expect(label(initial).style!.fontWeight, FontWeight.w600);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  for (final page in [0, 1, 2]) {
    testWidgets(
      'scaled page $page retains full viewport and reachable Dock tail',
      (tester) async {
        final state = _State();
        addTearDown(state.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        for (final scaler in [
          const TextScaler.linear(2),
          const _NonlinearScaler(),
        ]) {
          await _pump(
            tester,
            state,
            page,
            640,
            Brightness.dark,
            scaler,
            dock: true,
          );
          final viewport = find.byType(Viewport).last;
          expect(tester.getRect(viewport).bottom, 900);
          final scrollable = tester.state<ScrollableState>(
            find
                .ancestor(of: viewport, matching: find.byType(Scrollable))
                .first,
          );
          final position = scrollable.position;
          position.jumpTo(position.maxScrollExtent / 2);
          await tester.pumpAndSettle();
          final dockRect = tester.getRect(find.byType(ShellDock));
          final cards = find.byWidgetPredicate(
            (widget) =>
                widget.key is ValueKey<String> &&
                (widget.key as ValueKey<String>).value.startsWith(
                  ['vod-card-', 'history-row-', 'favorite-card-'][page],
                ),
          );
          expect(
            cards.evaluate().any(
              (element) => tester
                  .getRect(find.byWidget(element.widget))
                  .overlaps(dockRect),
            ),
            isTrue,
          );
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(
            tester.getRect(cards.last).bottom,
            lessThanOrEqualTo(dockRect.top),
          );
          expect(cards.last.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
