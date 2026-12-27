import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/companion/client.dart';
import 'package:webhtv_pc/services/companion/playback.dart';
import 'package:webhtv_pc/services/companion/preferences.dart';
import 'package:webhtv_pc/services/companion/session.dart';
import 'package:webhtv_pc/ui/companion_panel.dart';
import 'package:webhtv_pc/ui/theme.dart';

import 'support/test_fonts.dart';

const _actor = (id: 'luna', name: '小满');
const _capture = Key('synthetic-player');
final _phase = Platform.environment['COMPANION_ROOM_CAPTURE'];

// Only the remote peer is synthetic. Use the real client, session and widget.
class _Room {
  late final HttpServer server;
  WebSocket? peer;
  final typing = <bool>[];
  Map<String, dynamic>? sent;
  String get address => 'http://127.0.0.1:${server.port}';
  int taps = 0;
  int closes = 0;
  int pauses = 0;
  int ends = 0;
  final firstEndResponseSent = Completer<void>();
  late final session = CompanionSession(
    read: () => CompanionPlayback(
      title: '海岸线',
      positionMs: 452000,
      durationMs: 1450000,
      isPlaying: false,
      episodeIndex: 0,
      isTv: false,
      viewerComments: const [(atMs: 451000, text: '观众原句')],
    ),
    pause: () async {
      pauses++;
    },
  );

  Future<void> serve() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        peer = await WebSocketTransformer.upgrade(request);
        peer!.listen((raw) {
          final event = jsonDecode(raw as String) as Map<String, dynamic>;
          final payload = event['payload'] as Map<String, dynamic>;
          if (event['type'] == 'watch.typing') {
            typing.add(payload['typing'] as bool);
          }
          if (event['type'] == 'chat.send') sent = payload;
        });
        return;
      }
      await request.drain<void>();
      final isEnd = request.uri.path.endsWith('/end');
      if (isEnd) ends++;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(
          request.uri.path.endsWith('/personas')
              ? [
                  {'id': _actor.id, 'name': _actor.name},
                ]
              : {'id': 'fixture'},
        ),
      );
      await request.response.close();
      if (isEnd && !firstEndResponseSent.isCompleted) {
        firstEndResponseSent.complete();
      }
    });
  }

  Future<void> mount(
    WidgetTester tester, {
    bool active = false,
    bool reduceMotion = false,
  }) async {
    if (active) {
      await tester.runAsync(
        () => session.start(CompanionClient(address, ''), _actor.id),
      );
      expect(session.connected, isTrue);
      await _until(tester, () => peer != null);
    }
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1366, 768);
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(Brightness.dark);
    final panel = Focus(
      canRequestFocus: false,
      child: CompanionPanel(session: session, onClose: () => closes++),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'FixtureCJK'),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: reduceMotion),
              child: RepaintBoundary(
                key: _capture,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => taps++,
                      child: const CustomPaint(
                        painter: _Coast(),
                        child: Align(
                          alignment: Alignment(0, .69),
                          child: Text(
                            '你看，末班车还没走。',
                            style: TextStyle(fontSize: 24, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(child: panel),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  // Let dart:io deliver local packets between fake widget frames.
  for (int i = 0; !ready() && i < 150; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  await tester.pump();
  expect(ready(), isTrue);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
}

Future<void> _captureScene(WidgetTester tester, String kind) async {
  if (_phase != 'after') return;
  expectFontsAvailableOrSkip();
  final root = tester.renderObject<RenderRepaintBoundary>(find.byKey(_capture));
  await tester.runAsync(() async {
    final dir = await Directory('${Directory.systemTemp.path}/ui')
        .create(recursive: true);
    final image = await root.toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${dir.path}/$kind-$_phase.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  late _Room room;
  setUpAll(() async {
    await loadFixtureFonts();
    await loadFixtureFonts(cjkFamily: 'Microsoft YaHei UI');
    await loadFixtureFonts(cjkFamily: 'Roboto');
  });
  setUp(() async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    room = _Room();
    await room.serve();
    CompanionPreferences.instance
      ..updateAddress(room.address)
      ..updateDefaultPersona(_actor);
    addTearDown(() async {
      await room.session.stop();
      await room.server.close(force: true);
      HttpOverrides.global = previous;
      CompanionPreferences.instance
        ..updateAddress(CompanionClient.defaultAddress)
        ..updateDefaultPersona(null);
    });
  });

  testWidgets('同一主题和视口的聊天记录', (tester) async {
    await room.mount(tester, active: true);
    final s = room.session;
    s.history.add((
      question: '为什么她又回到海边了？',
      reply: '还记得开头那张车票吗？她约好了，要在这里等最后一班车。',
    ));
    s
      ..question = '刚才车窗里闪过的是什么？'
      ..reply = '是那条**黄色围巾**。上次分别的时候，她把它留在了车站。'
      ..reaction = '等等，他真的来了！'
      ..emotion = 'happy'
      ..frameUnavailable = false
      ..visionNotice = '已识别画面 · 使用导入字幕';
    s.onUpdate!();
    await tester.pump();
    expect(find.text(s.history.single.reply, findRichText: true), findsOneWidget);
    expect(find.text(s.reaction, findRichText: true), findsOneWidget);
    s.messages.addAll([
      (id: 'q1', text: s.history.single.question, mine: true, live: false),
      (id: 'a1', text: s.history.single.reply, mine: false, live: false),
      (id: 'q2', text: s.question, mine: true, live: false),
      (id: 'a2', text: s.reply, mine: false, live: false),
      (id: 'r1', text: s.reaction, mine: false, live: true),
    ]);
    s.onUpdate!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byTooltip('发送'), findsOneWidget);
    await _captureScene(tester, 'chat');
  });

  testWidgets('按到达顺序显示，可引用旧回复、即时反应和取消引用', (tester) async {
    await room.mount(tester, active: true);
    final s = room.session;
    s.messages.addAll([
      (id: 'a', text: '第一条回复', mine: false, live: false),
      (id: 'b', text: '他来了！', mine: false, live: true),
      (id: 'c', text: '谁来了？', mine: true, live: false),
      (id: 'd', text: '最新回复', mine: false, live: false),
    ]);
    s
      ..question = '谁来了？'
      ..reply = '最新回复'
      ..reaction = '他来了！';
    s.onUpdate!();
    await tester.pumpAndSettle();
    var y = 0.0;
    for (final text in ['第一条回复', '他来了！', '谁来了？', '最新回复']) {
      final bubble = find.text(text, findRichText: true);
      expect(bubble, findsOneWidget);
      final top = tester.getTopLeft(bubble).dy;
      expect(top, greaterThan(y));
      y = top;
    }
    final quote = find.byTooltip('引用');
    expect(quote, findsNWidgets(3));
    await _tap(tester, quote.at(1));
    expect(s.quoteText, '他来了！');
    expect(find.textContaining('引用：他来了！'), findsOneWidget);
    final field = find.byType(TextField);
    await tester.enterText(field, '我的追问');
    await _tap(tester, find.byTooltip('取消引用'));
    expect(s.quoteText, isNull);
    expect(find.text('我的追问'), findsOneWidget);
    await _tap(tester, quote.first);
    expect(s.quoteText, '第一条回复');
    await _captureScene(tester, 'quote');
    await _tap(tester, find.byTooltip('发送'));
    await _until(tester, () => room.sent != null);
    expect(room.sent!['reply_to'], 'a');
    expect(room.sent!['text'], '我的追问');
    expect(find.byTooltip('取消引用'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
  });

  testWidgets('防剧透默认关，忙时禁用；草稿输入、清空和发送同步打字状态', (tester) async {
    await room.mount(tester, active: true);
    final s = room.session;
    final guard = find.text('防剧透');
    expect(s.spoilerGuard, isFalse);
    await _tap(tester, guard);
    expect(s.spoilerGuard, isTrue);
    final field = find.byType(TextField);
    await tester.enterText(field, '未发送');
    await _until(tester, () => room.typing.isNotEmpty);
    expect(room.typing, [true]);
    await tester.enterText(field, '');
    await _until(tester, () => room.typing.length == 2);
    expect(room.typing.last, isFalse);
    await tester.enterText(field, '到站了吗？');
    await _tap(tester, find.byTooltip('发送'));
    await _until(tester, () => room.typing.length == 4);
    expect(room.typing, [true, false, true, false]);
    expect(s.busy, isTrue);
    final button = find.ancestor(of: guard, matching: find.byType(TextButton));
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    await tester.enterText(field, '下一句');
    s.reply = '快到';
    s.onUpdate!();
    await tester.pump();
    expect(find.text('快到', findRichText: true), findsOneWidget);
    expect(find.byTooltip('引用'), findsNothing);
    expect(find.text('下一句'), findsOneWidget);
  });

  testWidgets('匹配弹幕逐次授权，结束、断线及换服务均不复用', (tester) async {
    await room.mount(tester);
    expect(find.textContaining('120 秒'), findsOneWidget);
    expect(find.textContaining('视频关键帧'), findsOneWidget);
    expect(find.textContaining('字幕变化'), findsOneWidget);
    expect(find.textContaining('临时上下文'), findsOneWidget);
    expect(find.text(room.address), findsOneWidget);
    expect(
      tester
          .widgetList<TextField>(find.byType(TextField))
          .where((f) => f.obscureText),
      hasLength(1),
    );
    await _tap(tester, find.text('获取角色'));
    final start = find.text('开始陪看');
    await _until(tester, () => start.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    await _captureScene(tester, 'consent');
    final consent = find.byType(Checkbox);
    bool allowed() => tester.widget<Checkbox>(consent).value!;
    for (final fragment in [
      '匹配弹幕',
      '15 秒',
      '12 条',
      '匿名',
      '参考',
      '文字',
      '已授权的视觉模型',
    ]) {
      expect(find.textContaining(fragment), findsWidgets);
    }
    expect(allowed(), isFalse);
    await _tap(tester, consent);
    await _tap(tester, start);
    await _until(tester, () => room.session.connected);
    expect(room.session.shareDanmaku, isTrue);
    await _tap(tester, find.text('结束陪看'));
    await _until(tester, () => room.ends == 1);
    expect(allowed(), isFalse);
    await _tap(tester, start);
    await _until(tester, () => room.session.connected);
    expect(room.session.shareDanmaku, isFalse);
    await _tap(tester, find.text('结束陪看'));
    await _until(tester, () => room.ends == 2);
    await _tap(tester, consent);
    await _tap(tester, start);
    await _until(tester, () => room.session.connected);
    expect(room.session.shareDanmaku, isTrue);
    await tester.runAsync(() async {
      room.peer!.close();
    });
    await _until(tester, () => room.ends == 3);
    expect(allowed(), isFalse);
    await _tap(tester, consent);
    await tester.enterText(find.byType(TextField).first, '${room.address}/');
    await tester.pump();
    expect(start, findsNothing);
    await _tap(tester, find.text('获取角色'));
    await _until(tester, () => start.evaluate().isNotEmpty);
    expect(allowed(), isFalse);
  });

  testWidgets('面板外穿透、内可拖动调宽和改变背景，收起保留会话与草稿', (tester) async {
    await room.mount(tester, active: true);
    await tester.tapAt(const Offset(120, 150));
    expect(room.taps, 1);
    final glass = find.byKey(const Key('companion-glass'));
    Rect bounds() => tester.getRect(glass);
    final initial = bounds();
    expect(initial.left, greaterThan(680));
    await tester.tapAt(initial.center);
    expect(room.taps, 1);
    await tester.drag(find.text(_actor.name).first, const Offset(-148, -28));
    await tester.pump();
    expect(bounds().left, lessThan(initial.left - 80));
    expect(bounds().top, lessThan(initial.top));
    final moved = bounds();
    await tester.dragFrom(
      moved.centerLeft + const Offset(5, 0),
      const Offset(-80, 0),
    );
    await tester.pump();
    expect(bounds().width, greaterThan(moved.width + 40));
    expect(bounds().right, closeTo(moved.right, 1));
    final slider = find.byType(Slider);
    final previous = tester.widget<Slider>(slider).value;
    await tester.drag(slider, const Offset(-64, 0));
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, lessThan(previous));
    await tester.enterText(find.byType(TextField), '下一句');
    await _tap(tester, find.byTooltip('收起影伴'));
    expect(room.session.connected, isTrue);
    await tester.tapAt(moved.center);
    expect(room.taps, 2);
    await _tap(tester, find.byTooltip('展开影伴'));
    expect(find.text('下一句'), findsOneWidget);
    tester.view.physicalSize = const Size(293, 312);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(bounds().left, greaterThanOrEqualTo(0));
    expect(bounds().bottomRight.dx, lessThanOrEqualTo(293));
    expect(bounds().bottom, lessThanOrEqualTo(312));
    await _tap(tester, find.byTooltip('关闭影伴'));
    expect(room.closes, 1);
  });

  testWidgets('角色状态、纯本地强调文本、流式跟随但不抢历史阅读', (tester) async {
    await room.mount(tester, active: true);
    final s = room.session;
    await tester.enterText(find.byType(TextField), '哪里？');
    await _tap(tester, find.byTooltip('发送'));
    expect(s.busy, isTrue);
    expect(find.bySemanticsLabel('小满 · 思考中'), findsWidgets);
    s
      ..emotion = 'surprised'
      ..reply = '是**那里**！![图](https://invalid.example/)';
    s.onUpdate!();
    await tester.pump();
    expect(find.bySemanticsLabel('小满 · 疑惑'), findsWidgets);
    expect(
      find.text('是那里！![图](https://invalid.example/)', findRichText: true),
      findsWidgets,
    );
    expect(find.byType(Image), findsNothing);
    final pending = s.messages.removeLast();
    for (int i = 0; i < 12; i++) {
      s.messages.addAll([
        (id: 'q$i', text: '问题 $i', mine: true, live: false),
        (id: 'a$i', text: '历史答案 $i', mine: false, live: false),
      ]);
    }
    s.messages.add(pending);
    s.reply = '在车站。';
    s.onUpdate!();
    await tester.pumpAndSettle();
    final last = find.text('在车站。', findRichText: true);
    expect(last.hitTestable(), findsWidgets);
    s.reply = '列车正缓缓驶来。' * 12;
    s.onUpdate!();
    await tester.pumpAndSettle();
    final reply = find.text(s.reply, findRichText: true);
    expect(reply.hitTestable(), findsWidgets);
    await tester.drag(reply.first, const Offset(0, 140));
    await tester.pumpAndSettle();
    final previous = find.text('历史答案 11', findRichText: true).first;
    expect(previous.hitTestable(), findsOneWidget);
    final position = tester.getTopLeft(previous);
    s.reply += '窗外可以看到大海。' * 30;
    s.onUpdate!();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(previous), position);
    await _tap(tester, find.byTooltip('回到最新消息'));
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(find.text(s.reply, findRichText: true).first).dy,
      lessThan(tester.getTopLeft(find.byType(TextField)).dy),
    );
  });

  testWidgets('播放建议只能手动确认', (tester) async {
    await room.mount(tester, active: true);
    void suggest() => room.peer!.add(
      jsonEncode({
        'type': 'watch.control_suggestion',
        'payload': {
          'watch_session_id': 'fixture',
          'action': 'pause',
          'reason': '需要暂停一下吗？',
        },
      }),
    );
    suggest();
    await _until(tester, () => room.session.suggestion != null);
    await tester.pumpAndSettle();
    await _tap(tester, find.text('忽略'));
    expect(room.pauses, 0);
    suggest();
    await _until(tester, () => room.session.suggestion != null);
    await tester.pumpAndSettle();
    expect(room.pauses, 0);
    await _tap(tester, find.text('确认暂停'));
    expect(room.pauses, 1);
  });

  testWidgets('收起仍可飘过一次角色短句，不飘分片、历史或长文，定位清空并穿透', (tester) async {
    await room.mount(tester, active: true);
    final s = room.session;
    void burst(String text) {
      s.burstText = text;
      s.burstSerial++;
      s.onUpdate!();
    }

    final overlay = find.byKey(const Key('companion-burst'));
    burst('未开启');
    await tester.pump();
    expect(overlay, findsNothing);
    await _tap(tester, find.text('短句飘字'));
    await _tap(tester, find.byTooltip('收起影伴'));
    s.reply = '半句';
    s.onUpdate!();
    await tester.pump();
    expect(overlay, findsNothing);
    burst('长篇' * 80);
    await tester.pump();
    expect(overlay, findsNothing);
    burst('等等，**他真的来了**！');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('等等，他真的来了！'), findsOneWidget);
    expect(find.text('观众原句'), findsNothing);
    final point = tester.getCenter(overlay);
    expect(point.dy, lessThan(210));
    await tester.tapAt(point);
    expect(room.taps, 1);
    await _captureScene(tester, 'collapsed');
    s.onUpdate!();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getCenter(overlay).dx, lessThan(point.dx));
    await tester.pump(const Duration(seconds: 7));
    await tester.pump();
    s.onUpdate!();
    await tester.pump();
    expect(overlay, findsNothing);
    burst('再来一句');
    await tester.pump();
    expect(overlay, findsOneWidget);
    await tester.runAsync(() async {
      s.seek();
    });
    await tester.pump();
    expect(overlay, findsNothing);
  });

  testWidgets('减弱动态时短句静止，结束立即清空', (tester) async {
    await room.mount(tester, active: true, reduceMotion: true);
    await _tap(tester, find.text('短句飘字'));
    final s = room.session;
    s
      ..emotion = 'happy'
      ..burstText = '这片海真美'
      ..burstSerial = 1;
    s.onUpdate!();
    await tester.pump();
    final hint = find.text('这片海真美');
    final point = tester.getCenter(hint);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.getCenter(hint), point);
    final stop = find.text('结束陪看');
    await tester.ensureVisible(stop);
    await tester.pump();
    // The real HTTP exchange and its timeouts must start outside FakeAsync.
    await tester.runAsync(() => tester.tap(stop));
    await tester.pump();
    expect(hint, findsNothing);
    await tester.runAsync(
      () => room.firstEndResponseSent.future.timeout(const Duration(seconds: 5)),
    );
    expect(room.ends, 1);
  });

  testWidgets('窄屏大字时保留结束和关闭入口', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await room.mount(tester, active: true);
    final s = room.session;
    s.messages.add((id: 'old', text: '很长的引用' * 20, mine: false, live: true));
    s.selectQuote('old');
    tester.view.physicalSize = const Size(320, 300);
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭影伴').hitTestable(), findsOneWidget);
    expect(find.text('结束陪看').hitTestable(), findsOneWidget);
    expect(find.text('防剧透').hitTestable(), findsOneWidget);
    expect(find.byTooltip('取消引用').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('飘字加入与消失不打断输入焦点', (tester) async {
    await room.mount(tester, active: true);
    await _tap(tester, find.text('短句飘字'));
    await tester.enterText(find.byType(TextField), '正在输入');
    final input = tester.widget<EditableText>(find.byType(EditableText));
    expect(input.focusNode.hasFocus, isTrue);
    room.session
      ..burstText = '海边'
      ..burstSerial = 1;
    room.session.onUpdate!();
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    await tester.pump(const Duration(seconds: 7));
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
  });
}

// Fixed, fully synthetic frame. No player, media assets, desktop or network images.
class _Coast extends CustomPainter {
  const _Coast();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 1366, size.height / 768);
    final p = Paint();
    const sky = Rect.fromLTWH(0, 0, 1366, 768);
    canvas.drawRect(
      sky,
      p
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xff25304d),
            Color(0xff7779ab),
            Color(0xffffb889),
            Color(0xff525788),
            Color(0xff10182c),
          ],
          stops: [0, .34, .54, .65, 1],
        ).createShader(sky),
    );
    p.shader = null;
    canvas.drawCircle(
      const Offset(410, 345),
      72,
      p..color = const Color(0xffffebbb),
    );
    canvas.drawPath(
      Path()
        ..moveTo(0, 300)
        ..quadraticBezierTo(238, 350, 360, 418)
        ..lineTo(560, 418)
        ..lineTo(837, 320)
        ..lineTo(916, 340)
        ..lineTo(1210, 219)
        ..lineTo(1366, 257)
        ..lineTo(1366, 442)
        ..lineTo(0, 442)
        ..close(),
      p..color = const Color(0xff67618a),
    );
    for (int i = 0; i < 44; i++) {
      final w = 18 + (i * 61) % 154;
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(377.0 + i * 29 % 69, 448.0 + i * 4),
          width: w.toDouble(),
          height: 2,
        ),
        p..color = const Color(0x77ffca9a),
      );
    }
    for (double x = 20; x < 1366; x += 181) {
      canvas.drawRect(
        Rect.fromLTWH(x, 391, 15, 180),
        p..color = const Color(0xff2c2b48),
      );
    }
    canvas.drawRect(const Rect.fromLTWH(0, 385, 1366, 11), p);
    for (double x = 516; x < 1366; x += 166) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, 337, 163, 48),
          const Radius.circular(6),
        ),
        p..color = const Color(0xff423750),
      );
      for (double i = x + 8; i < x + 144; i += 22) {
        canvas.drawRect(
          Rect.fromLTWH(i, 347, 16, 16),
          p..color = const Color(0xffffce8d),
        );
      }
    }
    canvas.drawPath(
      Path()
        ..moveTo(0, 469)
        ..lineTo(392, 629)
        ..lineTo(830, 555)
        ..lineTo(1366, 406)
        ..lineTo(1366, 768)
        ..lineTo(0, 768)
        ..close(),
      p..color = const Color(0xff111829),
    );
  }

  @override
  bool shouldRepaint(_Coast oldDelegate) => false;
}
