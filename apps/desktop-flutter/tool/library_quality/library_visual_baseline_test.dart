import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'visual_environment.dart';

const _capture = ValueKey('library-visual-capture');
const _longTitle = '星海漫游：漫长的中文电影标题与无障碍字幕';
const _subtitle = '更新至第二十四集 · 国语中字';
final _site = Site(key: 'fixture', name: '星海片库', type: 1, api: '');
const _itemCount = 18;

String _title(int index) => index == 0 ? _longTitle : '星海漫游 $index';

class _LibraryState extends AppState {
  _LibraryState(AppPaths paths, this.database)
    : super(paths: paths, log: LogService());

  @override
  final AppDatabase? database;

  @override
  bool get hasConfig => true;

  @override
  Site get selectedSite => _site;

  @override
  final homeResult = SiteResult(
    classes: const [VodClass(typeId: 'films', typeName: '影片分类')],
    list: [
      for (var i = 0; i < _itemCount; i++)
        Vod(vodId: '$i', vodName: _title(i), vodRemarks: _subtitle),
    ],
  );

  @override
  bool get historyAggregationIsOff => true;

  final _history = [
    for (var i = 0; i < _itemCount; i++)
      PlaybackHistory(
        id: i + 1,
        siteKey: _site.key,
        vodId: '$i',
        vodName: _title(i),
        flag: '线路一',
        episodeName: _subtitle,
        episodeId: '$i',
        positionMs: 120000,
        durationMs: 3600000,
        updatedAt: 1,
      ),
  ];

  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) =>
      _history.take(limit).toList();

  @override
  List<PlaybackHistory> historyLibrary({String? sourceKey}) => _history;

  final _favorites = [
    for (var i = 0; i < _itemCount; i++)
      FavoriteEntry(
        id: i + 1,
        kind: 'vod',
        siteKey: _site.key,
        targetId: '$i',
        title: _title(i),
        subtitle: _subtitle,
        updatedAt: 1,
      ),
  ];

  @override
  List<FavoriteEntry> favorites({String? kind}) => _favorites;
}

enum _Page {
  browse(1),
  history(4),
  favorites(5);

  const _Page(this.dockIndex);
  final int dockIndex;

  Widget build(AppState state) => switch (this) {
    browse => BrowsePage(state: state),
    history => HistoryPage(state: state),
    favorites => FavoritesPage(state: state),
  };
}

ThemeData _fixtureTheme(Brightness brightness) {
  final theme = buildAppTheme(brightness);
  TextStyle? font(TextStyle? style) =>
      style?.copyWith(fontFamily: visualCjkFamily);
  ButtonStyle? button(ButtonStyle? style) => style?.copyWith(
    textStyle: WidgetStateProperty.resolveWith(
      (states) => font(style.textStyle?.resolve(states)),
    ),
  );
  return theme.copyWith(
    platform: TargetPlatform.linux,
    scaffoldBackgroundColor: theme.colorScheme.surface,
    textTheme: theme.textTheme.apply(fontFamily: visualCjkFamily),
    primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: visualCjkFamily),
    inputDecorationTheme: theme.inputDecorationTheme.copyWith(
      hintStyle: font(theme.inputDecorationTheme.hintStyle),
      labelStyle: font(theme.inputDecorationTheme.labelStyle),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: button(theme.outlinedButtonTheme.style),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: button(theme.filledButtonTheme.style),
    ),
    textButtonTheme: TextButtonThemeData(
      style: button(theme.textButtonTheme.style),
    ),
  );
}

Future<void> _compare(
  WidgetTester tester,
  _Page page,
  int width,
  int scale,
  bool highContrast,
  Brightness brightness,
) async {
  final temporary = Directory.systemTemp.createTempSync('library-visual-');
  addTearDown(() => temporary.deleteSync(recursive: true));
  final memory = page == _Page.history ? AppDatabase.inMemory() : null;
  if (memory != null) addTearDown(memory.dispose);
  final state = _LibraryState(
    AppPaths.resolve(
      overrides: {
        for (final key in ['xdgConfig', 'xdgData', 'xdgCache', 'xdgState'])
          key: temporary.path,
      },
    ),
    memory,
  );
  addTearDown(state.dispose);
  final size = Size(width.toDouble(), 900);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en', 'US'),
      debugShowCheckedModeBanner: false,
      theme: _fixtureTheme(brightness),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          devicePixelRatio: 1,
          textScaler: TextScaler.linear(scale.toDouble()),
          platformBrightness: brightness,
          highContrast: highContrast,
          disableAnimations: true,
        ),
        child: TickerMode(
          enabled: false,
          child: RepaintBoundary(
            key: _capture,
            child: Scaffold(
              body: Stack(
                children: [
                  Positioned.fill(
                    child: ShellDockInsets(
                      bottom: kShellDockContentClearance,
                      child: page.build(state),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: kShellDockBottomGap,
                    child: Center(
                      child: ShellDock(
                        selectedIndex: page.dockIndex,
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
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  expect(find.text(_longTitle), findsOneWidget);
  expect(find.byType(ShellDock), findsOneWidget);
  final contrast = highContrast ? 'hc' : 'normal';
  await expectLater(
    find.byKey(_capture),
    matchesGoldenFile(
      'goldens/linux/${page.name}-${width}x900-${scale}x-$contrast-${brightness.name}.png',
    ),
  );
  if (scale == 2) {
    final viewport = find.byType(Viewport).last;
    expect(tester.getRect(viewport).bottom, size.height);
    final scrollable = tester.state<ScrollableState>(
      find.ancestor(of: viewport, matching: find.byType(Scrollable)).first,
    );
    final position = scrollable.position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final lastTitle = find.text(_title(_itemCount - 1));
    expect(lastTitle.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(lastTitle).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(ShellDock)).top),
    );
    expect(tester.takeException(), isNull);
  }
  await tester.pumpWidget(const SizedBox());
}

Future<Uint8List> _pixelPng(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(color, BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(1, 1);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('exact comparator rejects one changed opaque pixel', () async {
    final reference = await _pixelPng(const Color(0xff112233));
    final changed = await _pixelPng(const Color(0xff112234));
    final temporary = Directory.systemTemp.createTempSync('library-pixel-');
    addTearDown(() => temporary.deleteSync(recursive: true));
    final golden = Uri(path: 'pixel.png');
    final file = File.fromUri(temporary.uri.resolveUri(golden));
    await file.writeAsBytes(reference);
    final comparator = LocalFileComparator(
      temporary.uri.resolve('probe_test.dart'),
    );
    expect(await comparator.compare(reference, golden), isTrue);
    await expectLater(
      comparator.compare(changed, golden),
      throwsA(
        isA<FlutterError>().having(
          (error) => error.toString(),
          'pixel mismatch',
          contains('100.00%, 1px diff detected'),
        ),
      ),
    );
    expect(await file.readAsBytes(), reference);
  });

  group('library visual', () {
    setUpAll(loadVisualEnvironment);
    for (final page in _Page.values) {
      for (final (width, scale, highContrast) in [
        (1280, 1, false),
        (640, 1, false),
        (640, 2, false),
        (640, 2, true),
      ]) {
        for (final brightness in Brightness.values) {
          final contrast = highContrast ? 'high contrast' : 'normal';
          testWidgets(
            '${page.name} $width ${scale}x $contrast ${brightness.name}',
            (tester) =>
                _compare(tester, page, width, scale, highContrast, brightness),
          );
        }
      }
    }
  });
}
