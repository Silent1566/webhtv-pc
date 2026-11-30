import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/ad_rules.dart';
import 'package:webhtv_pc/core/playback_request.dart' show PlaybackRequest;
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/protocol.dart' show VodEpisode, VodPlayLine;
import 'package:webhtv_pc/core/proxy_policy.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/mdk/mdk_engine.dart';
import 'package:webhtv_pc/services/mdk_player.dart';
import 'package:webhtv_pc/services/proxy_server.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/mdk_video.dart';
import 'package:webhtv_pc/ui/player_page.dart' show PlayerPage;
import 'package:webhtv_pc/ui/theme.dart';

class _HlsFixture {
  _HlsFixture(this.server, this.directory);

  final HttpServer server;
  final Directory directory;
  final List<int> segments = [];
  Completer<void>? manifestGate;
  Completer<void>? manifestStarted;
  String get base => 'http://127.0.0.1:${server.port}';
  String get url => '$base/p/fixture';
  String? proxiedUrl;
  bool discontinuities = false;
  int secondEpisodeRequests = 0;

  static Future<_HlsFixture> create() async {
    final directory = Directory('../../.local/mdk-seek-fixtures').absolute;
    if (!File('${directory.path}/index.m3u8').existsSync()) {
      throw StateError(
        'Run scripts/generate_mdk_seek_fixture.ps1 before the native seek test',
      );
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _HlsFixture(server, directory);
    server.listen(fixture._serve);
    return fixture;
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    List<int> bytes;
    final path = request.uri.path;
    if (path == '/p/fixture') {
      if (request.uri.queryParameters['episode'] == '2') {
        secondEpisodeRequests++;
      }
      if (manifestGate case final gate?) {
        if (!(manifestStarted?.isCompleted ?? true)) {
          manifestStarted!.complete();
        }
        await gate.future;
      }
      bytes = utf8.encode(
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=320x180\n$base/p/fixture/i/playlist\n',
      );
      response.headers.contentType = ContentType(
        'application',
        'vnd.apple.mpegurl',
      );
    } else if (path == '/p/fixture/i/playlist') {
      final source = await File('${directory.path}/index.m3u8').readAsString();
      final withDiscontinuities = discontinuities
          ? source.replaceAllMapped(
              RegExp(
                r'^#EXTINF:[^\n]*\nsegment-(?:007|014|032|040)\.ts$',
                multiLine: true,
              ),
              (m) => '#EXT-X-DISCONTINUITY\n${m[0]}',
            )
          : source;
      final playlist = withDiscontinuities.replaceAllMapped(
        RegExp(r'^segment-(\d+)\.ts$', multiLine: true),
        (match) => '$base/p/fixture/i/${int.parse(match[1]!)}',
      );
      bytes = utf8.encode(playlist);
      response.headers.contentType = ContentType(
        'application',
        'vnd.apple.mpegurl',
      );
    } else {
      final index = int.tryParse(request.uri.pathSegments.last);
      if (index == null || index < 0 || index >= 45) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      segments.add(index);
      final name = 'segment-${index.toString().padLeft(3, '0')}.ts';
      bytes = await File('${directory.path}/$name').readAsBytes();
      response.headers.contentType = ContentType('video', 'mp2t');
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
        if (match != null) {
          final first = int.parse(match[1]!);
          final requestedLast = int.tryParse(match[2]!);
          final last = (requestedLast ?? bytes.length - 1).clamp(
            0,
            bytes.length - 1,
          );
          if (first >= bytes.length || first > last) {
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            await response.close();
            return;
          }
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $first-$last/${bytes.length}',
          );
          bytes = bytes.sublist(first, last + 1);
        }
      }
    }
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> close() => server.close(force: true);
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (!predicate()) {
    if (watch.elapsed >= timeout) {
      throw StateError('Native condition timed out');
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

const _cutRule = HlsAdRule(
  id: 'cut-test',
  playlistHostSuffixes: ['127.0.0.1'],
  segmentUrlRegex: [r'/i/(?:[789]|1[0-3])$'],
);

LocalProxyServer _cleaningProxy(LogService log) => LocalProxyServer(
  log: log,
  policy: const ProxyTargetPolicy(allowLoopback: true),
);

String _playlistUrl(LocalProxyServer proxy, String upstream) => proxy.urlFor(
  proxy.sessions.create(
    siteKey: 'cut-test',
    allowedHosts: {'127.0.0.1'},
    inspectPlaylistContent: true,
  ),
  Uri.parse(upstream),
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<(_HlsFixture, FvpMdkEngine, MdkPlatformPlayer)> start(
    WidgetTester tester, {
    bool removeAds = false,
  }) async {
    final fixture = await _HlsFixture.create();
    LocalProxyServer? proxy;
    if (removeAds) {
      proxy = _cleaningProxy(LogService());
      fixture.discontinuities = true;
      proxy.adRules = const AdRuleSet(hlsRules: [_cutRule]);
      await proxy.start();
      fixture.proxiedUrl = _playlistUrl(proxy, fixture.url);
    }
    final engine = FvpMdkEngine.create() as FvpMdkEngine;
    MdkEngineProvider.factory = () => engine;
    final adapter = MdkPlatformPlayer(
      observeEditedHlsTimelineFor: proxy?.observeEditedHlsTimelineFor,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await adapter.dispose();
      MdkEngineProvider.factory = FvpMdkEngine.create;
      await proxy?.stop();
      await fixture.close();
    });
    await adapter.applyOptions(const PlayerOptions(hardwareDecoding: false));
    final player = Player(platformPlayer: adapter);
    await tester.pumpWidget(
      MaterialApp(
        home: MdkVideo(player: player, backend: adapter),
      ),
    );
    await adapter.open(Media(fixture.proxiedUrl ?? fixture.url));
    await _waitUntil(() => engine.positionMs >= 600);
    return (fixture, engine, adapter);
  }

  testWidgets('adapter seek near HLS end lands at the actual target', (
    tester,
  ) async {
    final (fixture, engine, adapter) = await start(tester);
    const target = 88500;
    await adapter
        .seek(const Duration(milliseconds: target))
        .timeout(const Duration(seconds: 15));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final observed = engine.positionMs;
    // ignore: avoid_print
    print(
      'SEEK actual=$observed target=$target segments=${fixture.segments.take(12).toList()}',
    );
    expect(
      observed,
      closeTo(target + 300, 600),
      reason: 'A target-only progress event must not conceal a rejected native seek',
    );
    expect(fixture.segments.any((index) => index >= 43), isTrue);
  });

  testWidgets(
    'replacement open preserves an accurate requested resume position',
    (tester) async {
      final (fixture, engine, adapter) = await start(tester);
      const target = 70321;
      await adapter
          .open(Media(fixture.url, start: const Duration(milliseconds: target)))
          .timeout(const Duration(seconds: 15));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // ignore: avoid_print
      print(
        'REOPEN actual=${engine.positionMs} startTime=${engine.mediaInfo.startTimeMs} target=$target',
      );
      expect(engine.positionMs, closeTo(target + 300, 600));
      expect(fixture.segments.any((index) => index >= 34), isTrue);
    },
  );

  testWidgets('ad-cleaned HLS maps actual frames to edit time and completes', (
    tester,
  ) async {
    final (fixture, engine, adapter) = await start(tester, removeAds: true);
    expect(adapter.state.duration.inMilliseconds, 76000);
    expect(fixture.segments.every((index) => index < 7 || index >= 14), isTrue);
    final completed = adapter.stream.completed.firstWhere((value) => value);
    await adapter.open(
      Media(fixture.proxiedUrl!, start: const Duration(milliseconds: 68500)),
    );
    final raw = engine.positionMs;
    final edited = adapter.state.position.inMilliseconds;
    expect(
      raw,
      closeTo(82500, 700),
      reason: 'the renderer uses original packet timestamps',
    );
    expect(
      edited,
      closeTo(raw - 14000, 50),
      reason: 'the reported time comes from TS evidence',
    );
    expect(edited, closeTo(68500, 700));
    expect(fixture.segments, contains(41));
    await completed.timeout(const Duration(seconds: 15));
    expect(adapter.state.position.inMilliseconds, closeTo(76000, 400));
  });

  testWidgets('MDK PlayerPage opens the next episode after cleaned HLS EOF', (
    tester,
  ) async {
    final fixture = await _HlsFixture.create()
      ..discontinuities = true;
    final temp = Directory.systemTemp.createTempSync('webhtv-mdk-next-');
    final log = LogService();
    final proxy = _cleaningProxy(log);
    final state = AppState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${temp.path}/config',
          'data': '${temp.path}/data',
          'cache': '${temp.path}/cache',
          'state': '${temp.path}/logs',
        },
      ),
      log: log,
      proxyServer: proxy,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
      await fixture.close();
      try {
        temp.deleteSync(recursive: true);
      } on FileSystemException {
        /* handles drain after dispose */
      }
    });
    await state.bootstrap();
    await state.setPlayerOptions(
      const PlayerOptions(
        playbackCore: PlayerCore.mdk,
        hardwareDecoding: false,
        autoNext: true,
      ),
    );
    proxy.adRules = const AdRuleSet(hlsRules: [_cutRule]);
    await proxy.start();
    final first = _playlistUrl(proxy, fixture.url);
    final second = _playlistUrl(proxy, '${fixture.url}?episode=2');
    final videoCapture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: videoCapture,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: PlayerPage(
            state: state,
            request: PlaybackRequest(
              url: first,
              title: 'MDK EOF fixture',
              siteKey: 'cut-test',
              vodId: 'mdk-next',
              vodName: 'MDK EOF fixture',
              episodeName: 'E1',
              flag: 'test',
              directUrl: true,
              startPosition: const Duration(milliseconds: 68500),
              playLines: [
                VodPlayLine(
                  flag: 'test',
                  episodes: [
                    VodEpisode(name: 'E1', url: first),
                    VodEpisode(name: 'E2', url: second),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final watch = Stopwatch()..start();
    bool secondStarted() =>
        state.lastDiagnostics?.episodeName == 'E2' &&
        state.lastDiagnostics?.succeeded == true &&
        state.lastDiagnostics?.engine == 'mdk/libmdk';
    while (!secondStarted() && watch.elapsed < const Duration(seconds: 22)) {
      await tester.pump(const Duration(milliseconds: 40));
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    expect(fixture.secondEpisodeRequests, greaterThan(0));
    expect(
      secondStarted(),
      isTrue,
      reason:
          'the page must successfully open the next URL, not merely preload it',
    );
    expect(
      log.entries.where(
        (e) =>
            e.scope == 'diagnostics' && e.message.contains('engine=mdk/libmdk'),
      ),
      hasLength(2),
    );
    final visibleTexture = find.descendant(
      of: find.byType(MdkVideo),
      matching: find.byType(Texture),
    );
    final render =
        videoCapture.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final frameWatch = Stopwatch()..start();
    var chroma = false;
    while (!chroma && frameWatch.elapsed < const Duration(seconds: 4)) {
      await tester.pump(const Duration(milliseconds: 50));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (visibleTexture.evaluate().isEmpty) continue;
      final capture = await render.toImage(pixelRatio: 0.25);
      try {
        final pixels = await capture.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (pixels == null) continue;
        for (var x = capture.width ~/ 3; x < capture.width * 2 ~/ 3; x += 3) {
          final i = ((capture.height ~/ 2) * capture.width + x) * 4;
          if ((pixels.getUint8(i) - pixels.getUint8(i + 1)).abs() > 30) {
            chroma = true;
            break;
          }
        }
      } finally {
        capture.dispose();
      }
    }
    expect(visibleTexture, findsOneWidget);
    expect(
      chroma,
      isTrue,
      reason: 'E2 must have rendered test-pattern pixels, not only progressed',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('replacement open reports native EOF after texture recreation', (
    tester,
  ) async {
    final (fixture, engine, adapter) = await start(tester);
    final completed = adapter.stream.completed.firstWhere((value) => value);
    await adapter.open(
      Media(fixture.url, start: const Duration(milliseconds: 82500)),
    );
    await completed.timeout(const Duration(seconds: 14));
    expect(engine.mediaStatus.end, isTrue);
    expect(adapter.state.position.inMilliseconds, closeTo(90000, 1000));
  });

  testWidgets(
    'upstream accurate flags seek across real continuous HLS segments',
    (tester) async {
      final (fixture, engine, _) = await start(tester);
      const target = 60321;
      final result = await engine
          .seek(target, precise: true)
          .timeout(const Duration(seconds: 15));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // ignore: avoid_print
      print(
        'ACCURATE result=$result startTime=${engine.mediaInfo.startTimeMs} actual=${engine.positionMs} target=$target',
      );
      expect(result, greaterThanOrEqualTo(0));
      expect(
        result,
        closeTo(target, 1000),
        reason: 'Callback timestamps must be media-relative',
      );
      expect(engine.positionMs, closeTo(target + 300, 600));
      expect(fixture.segments.any((index) => index >= 29), isTrue);
    },
  );
  testWidgets('paused seek keeps pause and resumes from the actual landing', (
    tester,
  ) async {
    final (_, engine, adapter) = await start(tester);
    await adapter.pause();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await adapter
        .seek(const Duration(milliseconds: 20321))
        .timeout(const Duration(seconds: 15));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final pausedPosition = engine.positionMs;
    expect(pausedPosition, closeTo(20321, 300));
    expect(adapter.state.playing, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(engine.positionMs, closeTo(pausedPosition, 80));
    await adapter.play();
    await _waitUntil(() => engine.positionMs >= pausedPosition + 300);
    expect(adapter.state.position.inMilliseconds, greaterThan(pausedPosition));
  });

  testWidgets('seek after EOF resumes both decoding and progress sampling', (
    tester,
  ) async {
    final (_, engine, adapter) = await start(tester);
    await adapter.seek(const Duration(milliseconds: 88500));
    await _waitUntil(
      () => adapter.state.completed,
      timeout: const Duration(seconds: 15),
    );
    await adapter
        .seek(const Duration(milliseconds: 20000))
        .timeout(const Duration(seconds: 15));
    await adapter.play();
    await _waitUntil(() => engine.positionMs > 20400);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // ignore: avoid_print
    print(
      'EOF-REPLAY native=${engine.positionMs} reported=${adapter.state.position.inMilliseconds}',
    );
    expect(
      adapter.state.position.inMilliseconds,
      closeTo(engine.positionMs, 100),
    );
    expect(adapter.state.completed, isFalse);
  });

  testWidgets('drag to exact duration does not masquerade as a failed jump', (
    tester,
  ) async {
    final (_, engine, adapter) = await start(tester);
    final target = adapter.state.duration;
    Object? failure;
    try {
      await adapter.seek(target).timeout(const Duration(seconds: 15));
    } catch (error) {
      failure = error;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // ignore: avoid_print
    print(
      'END-BOUNDARY target=${target.inMilliseconds} native=${engine.positionMs} completed=${adapter.state.completed} failure=$failure',
    );
    expect(failure, isNull);
    expect(engine.positionMs, closeTo(target.inMilliseconds, 500));
  });
  testWidgets(
    'overlapping EOF seeks settle both futures and keep the newer target',
    (tester) async {
      final (fixture, engine, adapter) = await start(tester);
      await adapter.seek(const Duration(milliseconds: 88500));
      await _waitUntil(
        () => adapter.state.completed,
        timeout: const Duration(seconds: 15),
      );
      final gate = fixture.manifestGate = Completer<void>();
      final started = fixture.manifestStarted = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final first = adapter.seek(const Duration(seconds: 20));
      await started.future.timeout(const Duration(seconds: 5));
      final second = adapter.seek(const Duration(seconds: 30));
      gate.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 10));
      await adapter.play();
      await _waitUntil(() => engine.positionMs > 30300);
      // ignore: avoid_print
      print(
        'OVERLAP native=${engine.positionMs} reported=${adapter.state.position.inMilliseconds}',
      );
      expect(engine.positionMs, lessThan(32000));
    },
  );
}
