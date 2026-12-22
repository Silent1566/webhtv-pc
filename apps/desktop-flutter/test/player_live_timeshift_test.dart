// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'live_timeshift_session_test.dart' show shiftFixture, replay;
import 'player_live_controls_test.dart'
    show mount, unmount, flush, MediaIO, MediaJournal;
import 'support/test_fonts.dart';

class ShiftMediaIO extends MediaIO {
  ShiftMediaIO(MediaIO previous) : super(previous.original, previous.journal) {
    state = previous.state;
  }
  final playFlags = <bool>[];
  void playing(bool value) {
    state = state.copyWith(playing: value);
    if (!disposed) original.playingController.add(value);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    playFlags.add(play);
    await super.open(playable, play: play);
    playing(play);
  }

  @override
  Future<void> pause() async => playing(false);
  @override
  Future<void> play() async => playing(true);
}

Future<ShiftMediaIO> mountShift(
  WidgetTester tester,
  PlayerPage page, {
  Size size = const Size(1024, 640),
  ThemeData? theme,
  GlobalKey? capture,
}) async {
  final previous = await mount(
    tester,
    page,
    size: size,
    theme: theme,
    capture: capture,
  );
  final next = ShiftMediaIO(previous);
  debugPlayerController(
    tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
  ).player.platform = next;
  return next;
}

Finder get shiftSlider =>
    find.byKey(const ValueKey('player-live-timeshift-slider'));

class LoopbackShiftHttp extends HttpOverrides {
  final clients = <HttpClient>[];
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context)
      ..findProxy = (uri) {
        if (uri.host != '127.0.0.1') {
          throw const SocketException('non-loopback denied');
        }
        return 'DIRECT';
      };
    clients.add(client);
    return client;
  }

  void close() {
    for (final client in clients) {
      client.close(force: true);
    }
  }
}

class ShiftSocketFixture {
  ShiftSocketFixture(this.server) {
    subscription = server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      sockets.add(socket);
      connections++;
      socket.listen((_) {}, onDone: () => closed++);
    });
  }
  final HttpServer server;
  late final StreamSubscription<HttpRequest> subscription;
  final sockets = <WebSocket>[];
  int connections = 0;
  int closed = 0;
  String get url => 'ws://127.0.0.1:${server.port}/danmaku';
  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
    await subscription.cancel();
  }
}

Future<void> awaitShiftSocket(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 80 && !done(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

Finder get liveButton =>
    find.byKey(const ValueKey('player-live-timeshift-return'));

Future<void> dragTo(WidgetTester tester, double fraction) async {
  final slider = tester.widget<Slider>(shiftSlider);
  final target = slider.max * fraction;
  slider.onChangeStart!(target);
  slider.onChanged!(target);
  slider.onChangeEnd!(target);
  await tester.pump();
}

Future<void> captureShift(
  WidgetTester tester,
  GlobalKey key,
  String name,
) async {
  final path = Platform.environment['WEBHTV_TIMESHIFT_CAPTURE_DIR'];
  if (path == null || path.isEmpty) return;
  await tester.pump(const Duration(milliseconds: 250));
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$path/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  setUp(dismissAllToasts);
  tearDown(dismissAllToasts);
  setUpAll(() async {
    await loadFixtureFonts(cjkFamily: 'Noto Sans CJK SC');
    await loadFixtureFonts(cjkFamily: 'Roboto');
    expectFontsAvailableOrSkip();
  });

  testWidgets('回看暂停当前 WebSocket 弹幕、回直播恢复原选源而非默认源', (tester) async {
    final server = (await tester.runAsync(
      () async => ShiftSocketFixture(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ),
    ))!;
    final previous = HttpOverrides.current;
    final network = LoopbackShiftHttp();
    final f = shiftFixture();
    try {
      // 客户端创建先留 flutter_test 默认网络隔离；只对本地 WebSocket 放行。
      final initial = f.session.request.copyWith(
        danmaku: [DanmakuSource(url: server.url, name: '选择的直播源')],
      );
      HttpOverrides.global = network;
      await mountShift(
        tester,
        PlayerPage(state: f.state, request: initial, liveSession: f.session),
      );
      await awaitShiftSocket(tester, () => server.connections == 1);
      await dragTo(tester, .3);
      f.service.gates[0].complete(replay('without-realtime'));
      await flush(tester);
      await awaitShiftSocket(tester, () => server.closed == 1);
      expect(f.session.isTimeshiftReplaying, isTrue);
      await tester.pump(const Duration(seconds: 2));
      expect(server.connections, 1);
      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: const Offset(300, 300));
      await pointer.moveTo(const Offset(301, 300));
      await tester.pump();
      await tester.tap(liveButton);
      await tester.pump();
      f.service.gates[1].complete(replay('with-realtime'));
      await flush(tester);
      await awaitShiftSocket(tester, () => server.connections == 2);
      expect(f.session.isTimeshiftReplaying, isFalse);
      await unmount(tester);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(server.close);
      network.close();
      HttpOverrides.global = previous;
    }
  });

  for (final brightness in Brightness.values) {
    for (final width in [800.0, 1024.0]) {
      testWidgets('显式 JSON 时移滑窗可达、窄窗无溢出 $brightness $width', (tester) async {
        final f = shiftFixture();
        final capture = GlobalKey();
        final io = await mountShift(
          tester,
          PlayerPage(
            state: f.state,
            request: f.session.request,
            liveSession: f.session,
          ),
          size: Size(width, 640),
          theme: buildAppTheme(brightness),
          capture: capture,
        );
        expect(shiftSlider.hitTestable(), findsOneWidget);
        expect(tester.widget<TextButton>(liveButton).onPressed, isNull);
        final rect = tester.getRect(shiftSlider);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        await captureShift(
          tester,
          capture,
          'live-${brightness.name}-${width.toInt()}',
        );
        // 真正的鼠标拖动释放后只解析一次；拖动中不会向 native 做局部 seek。
        final gesture = await tester.startGesture(
          Offset(rect.center.dx, rect.center.dy),
        );
        await gesture.moveTo(
          Offset(rect.left + rect.width * .35, rect.center.dy),
        );
        await tester.pump();
        expect(f.service.requests, isEmpty);
        await gesture.up();
        await tester.pump();
        expect(f.service.requests, hasLength(1));
        expect(io.opened, hasLength(1));
        expect(find.byType(CircularProgressIndicator), findsWidgets);
        f.service.gates.single.complete(replay('replay'));
        await flush(tester);
        expect(io.opened.last, 'https://fixture.test/replay.m3u8');
        expect(io.openedHeaders.last['User-Agent'], 'result-agent');
        expect(f.session.isTimeshiftReplaying, isTrue);
        expect(f.session.request.isLive, isTrue);
        expect(
          f.session.request.episodeTarget,
          'https://fixture.test/live-1.m3u8',
        );
        expect(tester.widget<TextButton>(liveButton).onPressed, isNotNull);
        await captureShift(
          tester,
          capture,
          'replay-${brightness.name}-${width.toInt()}',
        );
        await tester.tap(liveButton);
        await tester.pump();
        expect(f.service.requests.last, 'https://fixture.test/resolve?time=0');
        f.service.gates.last.complete(replay('back-live'));
        await flush(tester);
        expect(f.session.isTimeshiftReplaying, isFalse);
        expect(io.opened.last, 'https://fixture.test/back-live.m3u8');
        expect(tester.takeException(), isNull);
        await unmount(tester);
      });
    }
  }

  testWidgets('普通或无效源不展示 JSON 时移控件，不污染 EPG/点播进度行', (tester) async {
    final f = shiftFixture(valid: false);
    await mountShift(
      tester,
      PlayerPage(
        state: f.state,
        request: f.session.request,
        liveSession: f.session,
      ),
    );
    expect(shiftSlider, findsNothing);
    expect(liveButton, findsNothing);
    await unmount(tester);
  });

  testWidgets('慢响应/错误响应不换媒体且按钮保持可恢复', (tester) async {
    final f = shiftFixture();
    final io = await mountShift(
      tester,
      PlayerPage(
        state: f.state,
        request: f.session.request,
        liveSession: f.session,
      ),
    );
    final current = List<String>.of(io.opened);
    await dragTo(tester, .3);
    await tester.pump(const Duration(seconds: 1));
    expect(io.opened, current);
    f.service.gates.single.completeError(AppError(AppErrorKind.liveHttp, '失败'));
    await flush(tester);
    expect(io.opened, current);
    expect(f.session.isTimeshiftReplaying, isFalse);
    expect(
      toastCenter.toasts.map((toast) => toast.message),
      contains('时移请求失败，已保持当前播放'),
    );
    await unmount(tester);
  });

  testWidgets('resolver 等待时用户暂停，重开仍保持暂停；暂停窗口继续滑动', (tester) async {
    final f = shiftFixture();
    final io = await mountShift(
      tester,
      PlayerPage(
        state: f.state,
        request: f.session.request,
        liveSession: f.session,
      ),
    );
    await dragTo(tester, .3);
    await io.pause();
    await tester.pump();
    f.service.gates.single.complete(replay('paused'));
    await flush(tester);
    expect(io.playFlags.last, isFalse);
    expect(f.session.isTimeshiftReplaying, isTrue);
    final before = tester.widget<Slider>(shiftSlider).value;
    f.clock[0] += 30000;
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<Slider>(shiftSlider).value, before - 30000);
    await unmount(tester);
  });

  testWidgets('键盘滑窗左右/Home/End 走 resolver，普通直播不新增全局 seek', (tester) async {
    final f = shiftFixture();
    await mountShift(
      tester,
      PlayerPage(
        state: f.state,
        request: f.session.request,
        liveSession: f.session,
      ),
    );
    Focus.of(tester.element(shiftSlider)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(
      f.service.requests.single,
      'https://fixture.test/resolve?time=1700003590000',
    );
    f.service.gates.last.complete(replay('keyboard'));
    await flush(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(f.service.requests.last, 'https://fixture.test/resolve?time=0');
    f.service.gates.last.complete(replay('end-live'));
    await flush(tester);
    expect(f.session.isTimeshiftReplaying, isFalse);
    await unmount(tester);
  });

  testWidgets('回看 EOF 自动解析回直播，普通直播 EOF 不轮播线路', (tester) async {
    final f = shiftFixture();
    final io = await mountShift(
      tester,
      PlayerPage(
        state: f.state,
        request: f.session.request,
        liveSession: f.session,
      ),
    );
    io.progress(1000, completed: true);
    await flush(tester);
    expect(f.service.requests, isEmpty);
    await dragTo(tester, .3);
    f.service.gates.single.complete(replay('replay'));
    await flush(tester);
    io.progress(1000, completed: true);
    await flush(tester);
    expect(f.service.requests, hasLength(2));
    expect(f.service.requests.last, 'https://fixture.test/resolve?time=0');
    await tester.pump(const Duration(milliseconds: 500));
    expect(f.service.requests, hasLength(2));
    f.service.gates.last.complete(replay('eof-live'));
    await flush(tester);
    expect(f.session.isTimeshiftReplaying, isFalse);
    expect(io.opened.last, 'https://fixture.test/eof-live.m3u8');
    expect(io.playFlags.last, isTrue);
    expect(
      debugPlayerController(
        tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
      ).isPlaying,
      isTrue,
    );
    await unmount(tester);
  });

  testWidgets('EOF 回直播 resolver 等待时用户播放后暂停仍保持暂停', (tester) async {
    final f = shiftFixture();
    final io = await mountShift(
      tester,
      PlayerPage(
        state: f.state,
        request: f.session.request,
        liveSession: f.session,
      ),
    );
    await dragTo(tester, .3);
    f.service.gates.single.complete(replay('replay'));
    await flush(tester);
    io.progress(1000, completed: true);
    await flush(tester);
    expect(f.service.requests, hasLength(2));
    // media-kit 的 playing stream 会 distinct 掉冗余 false；走用户可达控件表达新意图。
    await tester.tap(find.byTooltip('播放（空格）'));
    await tester.pump();
    expect(find.byTooltip('暂停（空格）'), findsOneWidget);
    await tester.tap(find.byTooltip('暂停（空格）'));
    await tester.pump();
    f.service.gates.last.complete(replay('paused-eof-live'));
    await flush(tester);
    expect(io.playFlags.last, isFalse);
    expect(
      debugPlayerController(
        tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
      ).isPlaying,
      isFalse,
    );
    expect(f.session.isTimeshiftReplaying, isFalse);
    await unmount(tester);
  });

  for (final action in ['channel', 'line', 'unmount']) {
    testWidgets('resolver 在途 $action 后迟到不打开旧媒体', (tester) async {
      final f = shiftFixture();
      final io = await mountShift(
        tester,
        PlayerPage(
          state: f.state,
          request: f.session.request,
          liveSession: f.session,
        ),
      );
      await dragTo(tester, .3);
      switch (action) {
        case 'channel':
          f.session.selectChannel(f.session.playlist.allChannels.last);
        case 'line':
          f.session.selectLine(1);
        case 'unmount':
          await unmount(tester);
      }
      await flush(tester);
      final count = io.opened.length;
      f.service.gates.single.complete(replay('late'));
      await flush(tester);
      expect(io.opened, isNot(contains('https://fixture.test/late.m3u8')));
      expect(io.opened.length, count);
      if (action != 'unmount') await unmount(tester);
    });
  }

  testWidgets('native open 在途时新拖动立即优先，旧媒体迟到不能提交状态', (tester) async {
    final f = shiftFixture();
    final journal = MediaJournal();
    final firstNative = Completer<void>();
    journal.gates['https://fixture.test/first.m3u8'] = firstNative;
    final page = PlayerPage(
      state: f.state,
      request: f.session.request,
      liveSession: f.session,
    );
    final previous = await mount(tester, page, journalOverride: journal);
    final io = ShiftMediaIO(previous);
    debugPlayerController(
      tester.state<State<PlayerPage>>(find.byType(PlayerPage)),
    ).player.platform = io;
    await dragTo(tester, .3);
    f.service.gates[0].complete(replay('first'));
    await flush(tester);
    expect(journal.opened.last, 'https://fixture.test/first.m3u8');
    await dragTo(tester, .6);
    f.service.gates[1].complete(replay('second'));
    await flush(tester);
    expect(journal.opened.last, 'https://fixture.test/second.m3u8');
    expect(f.session.isTimeshiftReplaying, isTrue);
    firstNative.complete();
    await flush(tester);
    expect(f.session.request.url, 'https://fixture.test/second.m3u8');
    expect(journal.opened.last, 'https://fixture.test/second.m3u8');
    await unmount(tester);
  });
}
