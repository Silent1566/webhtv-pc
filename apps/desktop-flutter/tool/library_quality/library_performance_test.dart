import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/library_pages.dart';
import 'package:webhtv_pc/ui/poster_caption_metrics.dart';
import 'package:webhtv_pc/ui/poster_image.dart';
import 'package:webhtv_pc/ui/shell_dock.dart';
import 'package:webhtv_pc/ui/shell_dock_insets.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'performance_fixture.dart';

const _samples = int.fromEnvironment('LIBRARY_BENCH_SAMPLES', defaultValue: 7);
const _warmup = int.fromEnvironment('LIBRARY_BENCH_WARMUP', defaultValue: 2);
const _output = String.fromEnvironment('LIBRARY_BENCH_OUTPUT');
const _height = 900.0;
const _maxMountedCards = 80;

class _NoNetwork extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _OfflineClient(this);
}

class _OfflineClient implements HttpClient {
  _OfflineClient(this.guard);

  final _NoNetwork guard;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = Duration.zero;
  @override
  bool autoUncompress = false;
  @override
  String? userAgent;
  @override
  set findProxy(String Function(Uri)? resolver) {}
  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    guard.attempts++;
    throw StateError('Unexpected HTTP client use: ${invocation.memberName}');
  }
}

ThemeData _theme() {
  final theme = buildAppTheme(Brightness.dark);
  return theme.copyWith(
    textTheme: theme.textTheme.apply(fontFamily: performanceFontFamily),
    primaryTextTheme: theme.primaryTextTheme.apply(
      fontFamily: performanceFontFamily,
    ),
  );
}

Widget _host(Widget page, ThemeData theme, double width, double scale) =>
    MaterialApp(
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, _height),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(
          body: ShellDockInsets(
            bottom: kShellDockContentClearance,
            child: page,
          ),
        ),
      ),
    );

Widget _page(String page, PerformanceState state) => switch (page) {
  'browse' => BrowsePage(state: state),
  'history' => HistoryPage(state: state),
  _ => FavoritesPage(state: state),
};

Type _pageType(String page) => switch (page) {
  'browse' => BrowsePage,
  'history' => HistoryPage,
  _ => FavoritesPage,
};

SliverGrid _grid(WidgetTester tester) =>
    tester.widget<SliverGrid>(find.byType(SliverGrid));

List<String> _cardKeys(String page) {
  final prefix = switch (page) {
    'browse' => 'vod-card-',
    'history' => 'history-row-',
    _ => 'favorite-card-',
  };
  return find
      .byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(prefix),
      )
      .evaluate()
      .map((element) => (element.widget.key! as ValueKey<String>).value)
      .toList();
}

Map<String, Object> _assertPage(
  WidgetTester tester,
  String page,
  int expected,
) {
  expect(find.byType(_pageType(page)), findsOneWidget);
  expect(find.byType(SliverGrid), findsOneWidget);
  final grid = _grid(tester);
  expect(
    grid.delegate.estimatedChildCount,
    expected,
    reason: 'Check the actual rendered delegate, not only fixture length',
  );
  final cards = _cardKeys(page);
  expect(cards.length, greaterThan(0));
  expect(cards.length, lessThanOrEqualTo(_maxMountedCards));
  if (expected >= 100) expect(cards.length, lessThan(expected));
  expect(find.byType(Image), findsNothing);
  for (final poster in tester.widgetList<PosterImage>(
    find.byType(PosterImage),
  )) {
    expect(poster.url ?? '', isEmpty);
    expect(poster.fallbackUrl ?? '', isEmpty);
  }
  expect(tester.takeException(), isNull);
  final delegate =
      grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return {
    'delegate_items': expected,
    'mounted_cards': cards.length,
    'columns': delegate.crossAxisCount,
    'main_axis_extent': delegate.mainAxisExtent!,
    'card_keys': cards,
  };
}

Future<({int micros, int pumps})> _settle(WidgetTester tester) async {
  final watch = Stopwatch()..start();
  final pumps = await tester.pumpAndSettle(const Duration(milliseconds: 16));
  watch.stop();
  expect(tester.binding.transientCallbackCount, 0);
  expect(tester.binding.hasScheduledFrame, isFalse);
  return (micros: watch.elapsedMicroseconds, pumps: pumps);
}

Future<Map<String, Object?>> _pageSample(
  WidgetTester tester,
  PerformanceData data,
  PerformanceState state,
  ThemeData theme,
  String page,
  String operation,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _settle(tester);
  tester.view.physicalSize = const Size(1280, _height);
  final widget = _page(page, state);
  final historyInputsBefore = state.historyLibraryInputCounts.length;
  final searchesBefore = state.searchInputCounts.length;
  final setup = Stopwatch()..start();
  Map<String, Object>? before;
  ScrollPosition? position;
  double? scrollTarget;
  if (operation != 'first_mount') {
    await tester.pumpWidget(_host(widget, theme, 1280, 1));
    await _settle(tester);
  }
  setup.stop();
  if (operation != 'first_mount') {
    before = _assertPage(tester, page, data.count);
  }
  if (operation == 'scroll') {
    final scrollable = find.ancestor(
      of: find.byType(SliverGrid),
      matching: find.byType(Scrollable),
    );
    expect(scrollable, findsOneWidget);
    position = tester.state<ScrollableState>(scrollable).position;
    expect(position.pixels, 0);
    expect(position.maxScrollExtent, greaterThan(1200));
    scrollTarget = math.min(1500, position.maxScrollExtent / 2);
  }
  final watch = Stopwatch()..start();
  switch (operation) {
    case 'first_mount':
      await tester.pumpWidget(_host(widget, theme, 1280, 1));
    case 'scroll':
      position!.jumpTo(scrollTarget!);
      await tester.pump();
    case 'resize':
      tester.view.physicalSize = const Size(640, _height);
      await tester.pumpWidget(_host(widget, theme, 640, 1));
    case 'text_scale':
      await tester.pumpWidget(_host(widget, theme, 1280, 2));
    case 'search':
      await tester.enterText(find.byType(TextField), performanceSearch);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
    default:
      throw StateError('Unknown operation: $operation');
  }
  watch.stop();
  final settled = await _settle(tester);
  final expected = operation == 'search' ? data.count ~/ 10 : data.count;
  final after = _assertPage(tester, page, expected);
  final context = tester.element(find.byType(_pageType(page)));
  switch (operation) {
    case 'scroll':
      expect(position!.pixels, scrollTarget);
      expect(after['card_keys'], isNot(before!['card_keys']));
    case 'resize':
      expect(MediaQuery.sizeOf(context).width, 640);
      expect(after['columns'] as int, lessThan(before!['columns'] as int));
    case 'text_scale':
      expect(MediaQuery.textScalerOf(context).scale(14), 28);
      expect(
        after['main_axis_extent'] as double,
        greaterThan(before!['main_axis_extent'] as double),
      );
    case 'search':
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        performanceSearch,
      );
      expect(state.searchInputCounts.length, greaterThan(searchesBefore));
      expect(
        state.searchInputCounts.skip(searchesBefore),
        everyElement(data.count),
      );
      expect(
        state.searchKeywords.skip(searchesBefore),
        everyElement(performanceSearch),
      );
      expect(find.text(data.captions[0].title), findsOneWidget);
      expect(find.text(data.captions[1].title), findsNothing);
    case 'first_mount':
      break;
  }
  if (page == 'history') {
    expect(
      state.historyLibraryInputCounts.skip(historyInputsBefore),
      isNotEmpty,
    );
    expect(
      state.historyLibraryInputCounts.skip(historyInputsBefore),
      everyElement(data.count),
    );
  }
  return {
    'operation_micros': watch.elapsedMicroseconds,
    'setup_micros': setup.elapsedMicroseconds,
    'settle_micros': settled.micros,
    'settle_pumps': settled.pumps,
    'before': before,
    'after': after,
    'scroll_to': ?scrollTarget,
    if (operation == 'search') ...{
      'filter_input_count': data.count,
      'filter_output_count': expected,
      'filter_calls': state.searchInputCounts.length - searchesBefore,
      'keyword': performanceSearch,
    },
  };
}

Map<String, Object?> _summarize(
  String id,
  int count,
  List<Map<String, Object?>> measured,
  List<Map<String, Object?>> warmups, {
  Map<String, Object?> details = const {},
}) => {
  'id': id,
  'record_count': count,
  ...details,
  ...performanceStatistics([
    for (final row in measured) row['operation_micros']! as int,
  ]),
  'setup': performanceStatistics([
    for (final row in measured) row['setup_micros']! as int,
  ]),
  'settle': performanceStatistics([
    for (final row in measured) row['settle_micros']! as int,
  ]),
  'observations': measured,
  'warmup_observations': warmups,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, Object?> environment;
  late List<PerformanceData> datasets;
  final network = _NoNetwork();
  final states = <PerformanceState>[];
  Directory? temp;
  tearDownAll(() async {
    try {
      for (final state in states) {
        state.dispose();
        await state.androidExecutionShutdown;
        await state.pythonEnvironmentIdle;
      }
      expect(network.attempts, 0);
    } finally {
      temp?.deleteSync(recursive: true);
    }
  });
  setUpAll(() async {
    if (_samples < 1 || _samples > 100 || _warmup < 0 || _warmup > 100) {
      throw ArgumentError('samples 1..100 and warmup 0..100 required');
    }
    if (_output.isNotEmpty &&
        FileSystemEntity.typeSync(_output, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw StateError('LIBRARY_BENCH_OUTPUT already exists: $_output');
    }
    environment = await loadPerformanceEnvironment();
    datasets = [for (final size in performanceSizes) PerformanceData(size)];
    final directory = temp = Directory.systemTemp.createTempSync(
      'library-performance-',
    );
    HttpOverrides.runWithHttpOverrides(() {
      for (final data in datasets) {
        states.add(PerformanceState(data, directory));
      }
    }, network);
  });

  test(
    'statistics use nearest rank; fixtures are deterministic and uncapped',
    () {
      expect(performanceStatistics([5, 1, 4, 2]), {
        'raw_micros': [5, 1, 4, 2],
        'median_micros': 2,
        'p95_micros': 5,
        'min_micros': 1,
        'max_micros': 5,
        'samples': 4,
      });
      for (final data in datasets) {
        expect(data.fingerprint, PerformanceData(data.count).fingerprint);
        expect(data.home.list.length, data.count);
        expect(data.history.length, data.count);
        expect(data.favorites.length, data.count);
        expect(
          data.captions.map((row) => row.title).toSet().length,
          data.count,
        );
        expect(
          data.captions
              .where((row) => row.title.contains(performanceSearch))
              .length,
          data.count ~/ 10,
        );
      }
    },
  );

  testWidgets(
    'opt-in real library pages and isolated caption elapsed benchmark',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;
      final theme = _theme();
      final scenarios = <Map<String, Object?>>[];
      await HttpOverrides.runWithHttpOverrides(() async {
        for (final state in states) {
          final data = state.data;
          expect(state.database, isNull);
          expect(state.siteService, isNull);
          for (final page in ['browse', 'history', 'favorites']) {
            for (final operation in [
              'first_mount',
              'scroll',
              'resize',
              'text_scale',
              if (page == 'history') 'search',
            ]) {
              final measured = <Map<String, Object?>>[];
              final warmups = <Map<String, Object?>>[];
              for (var i = 0; i < _warmup + _samples; i++) {
                final result = await _pageSample(
                  tester,
                  data,
                  state,
                  theme,
                  page,
                  operation,
                );
                (i < _warmup ? warmups : measured).add(result);
              }
              scenarios.add(
                _summarize(
                  '$page.$operation.${data.count}',
                  data.count,
                  measured,
                  warmups,
                  details: {
                    'kind': 'page',
                    'page': page,
                    'operation': operation,
                  },
                ),
              );
            }
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await _settle(tester);
          for (final width in [160.0, 200.0]) {
            for (final scale in [1.0, 2.0]) {
              late BuildContext captionContext;
              await tester.pumpWidget(
                _host(
                  Builder(
                    builder: (context) {
                      captionContext = context;
                      return const SizedBox.shrink();
                    },
                  ),
                  theme,
                  1280,
                  scale,
                ),
              );
              await _settle(tester);
              final measured = <Map<String, Object?>>[];
              final warmups = <Map<String, Object?>>[];
              for (var i = 0; i < _warmup + _samples; i++) {
                if (!captionContext.mounted) {
                  throw StateError('Caption context unmounted');
                }
                final watch = Stopwatch()..start();
                final extent = posterCaptionExtent(
                  captionContext,
                  width: width,
                  minimum: 0,
                  captions: data.captions,
                  lineGap: 4,
                );
                watch.stop();
                expect(extent, greaterThan(0));
                final result = <String, Object?>{
                  'operation_micros': watch.elapsedMicroseconds,
                  'setup_micros': 0,
                  'settle_micros': 0,
                  'settle_pumps': 0,
                  'extent': extent,
                  'caption_input_count': data.captions.length,
                };
                (i < _warmup ? warmups : measured).add(result);
              }
              scenarios.add(
                _summarize(
                  'caption.${data.count}.$width.$scale',
                  data.count,
                  measured,
                  warmups,
                  details: {
                    'kind': 'caption',
                    'width': width,
                    'text_scale': scale,
                  },
                ),
              );
            }
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await _settle(tester);
      }, network);
      expect(network.attempts, 0);
      expect(scenarios.length, 51);
      final report = {
        'schema_version': 1,
        'environment': {
          ...environment,
          'build_mode': kDebugMode
              ? 'debug'
              : (kProfileMode ? 'profile' : 'release'),
          'binding': tester.binding.runtimeType.toString(),
          'target_platform': defaultTargetPlatform.name,
          'device_pixel_ratio': 1,
          'brightness': 'dark',
          'viewport_start': [1280, 900],
          'viewport_resize': [640, 900],
          'shell_dock_clearance': kShellDockContentClearance,
        },
        'configuration': {
          'samples': _samples,
          'warmup': _warmup,
          'record_counts': performanceSizes,
          'scenario_count': scenarios.length,
          'statistic': 'nearest-rank ceil(p*n), no interpolation',
          'maximum_mounted_cards': _maxMountedCards,
          'unexpected_http_operations': network.attempts,
        },
        'datasets': [
          for (final data in datasets)
            {
              'records': data.count,
              'fingerprint_sha256': data.fingerprint,
              'unique_titles': data.count,
              'unique_subtitles': 24,
              'history_requested_limit': 100,
              'history_returned_records': data.count,
              'search_matches': data.count ~/ 10,
            },
        ],
        'measurement': {
          'unit': 'microseconds',
          'clock': 'Stopwatch real elapsed wall time around CPU-side widget harness work; not process CPU time',
          'first_mount': 'Fresh page tree: pumpWidget through first frame, includes framework build/layout/paint and post-frame callbacks; excludes fixtures/theme/font/state construction',
          'setup': 'Other page scenarios freshly mount and settle at 1280x900 scale1 before timing; setup reported separately. Assertions and scroll-target lookup excluded',
          'scroll': 'jumpTo(min(1500,maxScrollExtent/2)) + one pump, not a drag/fling or animation benchmark',
          'resize': 'physicalSize 1280->640 and MediaQuery update + pumpWidget; state retained',
          'text_scale': 'MediaQuery linear TextScaler 1->2 + pumpWidget at width1280; state retained',
          'search': 'Actual History TextField enterText(needle), unfocus to stop caret timer, then pump; real page/grouping, in-memory filter, no SQL',
          'settle': 'After operation stopwatch stops: separate pumpAndSettle stopwatch and pump count; 16ms fake-clock steps are NOT measured durations',
          'caption': 'Only direct posterCaptionExtent call over prebuilt captions; context mounted/settled beforehand, no widget pumps or assertions timed',
          'warmth': 'Each page sample has a fresh tree but same process/fonts/JIT caches. Warmup observations retained separately and excluded from stats. First mount means mount-cold, NOT process-cold; operation samples have warm setup. Caption caches internal to each call start empty',
        },
        'limitations': [
          'Headless Flutter test on recorded host only; no native Windows evidence, release/profile frame time, GPU time, FPS, jank, or performance threshold claims.',
          'Stopwatch wall elapsed includes scheduler contention, GC, JIT and test harness overhead; full samples must run serial after workers stop.',
          'History fixture deliberately returns all N records despite default limit100 to stress actual grouping/rendering. This does not change or characterize production storage cap/SQL.',
          'Unique titles prevent aggregation reducing counts; repeated24 subtitles exercise real per-call caption de-duplication.',
          'No bootstrap, real DB, artwork decoding, HTTP requests or real user data. Null DB warning remains in History; shell Dock clearance present without full app shell.',
          'Single smoke sample validates shape and operations only; p95 of7 is the maximum and is not a stable tail estimate.',
        ],
        'scenarios': scenarios,
      };
      final encoded = const JsonEncoder.withIndent('  ').convert(report);
      if (_output.isNotEmpty) {
        final file = File(_output);
        file.parent.createSync(recursive: true);
        file.createSync(exclusive: true);
        file.writeAsStringSync('$encoded\n');
        debugPrint('LIBRARY_BENCH_JSON written to $_output');
      } else {
        debugPrintSynchronously('LIBRARY_BENCH_JSON $encoded');
      }
    },
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
