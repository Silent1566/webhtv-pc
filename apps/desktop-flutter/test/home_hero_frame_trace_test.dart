import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/home_hero_startup_cache.dart';
import 'package:webhtv_pc/services/startup_trace.dart';
import 'package:webhtv_pc/ui/home_hero_frame_trace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('首图回调只采样一次，启动耗时和局部耗时共用终点且各报告一次', () {
    const stages = {'entry': 16, 'interactive': 6186};
    var now = 7200;
    final trace = HomeHeroFrameTrace(
      nowMs: () => now++,
      stageMs: (stage) => stages[stage],
    );
    now = 7850;
    trace
      ..decoded()
      ..decoded();
    now = 7882;
    trace
      ..handedOff()
      ..handedOff();

    now = 7932;
    final fields = trace.report().split(' ');
    expect(now, 7933);
    expect(
      fields,
      unorderedEquals([
        'event=home_first_image',
        'primed=false',
        'cache=shared',
        'toPresentedMs=82',
        'handoffMs=32',
        'shellToFrameMs=50',
        'totalMs=732',
        'entryToFrameMs=7916',
        'interactiveToFrameMs=1746',
      ]),
    );
  });

  test('首图回调独立判断各启动基准，保留真实零值，不报告未来阶段', () {
    final stages = {'entry': 0};
    HomeHeroFrameTrace trace() => HomeHeroFrameTrace(
      nowMs: () => 40,
      stageMs: (stage) => stages[stage],
    );

    final entryOnly = trace().report();
    expect(entryOnly, contains('entryToFrameMs=40'));
    expect(entryOnly, isNot(contains('interactiveToFrameMs=')));

    stages.clear();
    final pending = trace();
    stages['interactive'] = 40;
    final interactiveOnly = pending.report();
    expect(interactiveOnly, isNot(contains('entryToFrameMs=')));
    expect(interactiveOnly, contains('interactiveToFrameMs=0'));

    stages['interactive'] = 41;
    expect(trace().report(), isNot(contains('interactiveToFrameMs=')));
  });

  test('未记录启动阶段时重复读取首图报告不补打点、不捏造耗时', () {
    final before = StartupTrace.summary;
    final trace = HomeHeroFrameTrace();
    for (final line in [trace.report(), trace.report()]) {
      expect(line, startsWith('event=home_first_image '));
      expect(line, contains('totalMs='));
      expect(line, isNot(contains('entryToFrameMs=')));
      expect(line, isNot(contains('interactiveToFrameMs=')));
    }
    expect(StartupTrace.summary, before);
  });

  testWidgets('异步首图在空闲期交接给外壳，不空等一次帧末', (tester) async {
    var calls = 0;
    final trace = HomeHeroFrameTrace()..decoded();
    handOffHeroBackdrop(() {
      trace.handedOff();
      calls++;
    });
    expect(calls, 1);
    await tester.pump();
    expect(calls, 1);
    expect(trace.report(), contains('handoffMs='));
    expect(trace.report(), contains('shellToFrameMs='));
  });

  testWidgets('同步热缓存命中时绝不在 build 内更新外壳', (tester) async {
    var delivered = false;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          handOffHeroBackdrop(() => delivered = true);
          expect(delivered, isFalse);
          return const SizedBox.shrink();
        },
      ),
    );
    expect(delivered, isTrue);
  });

  test('预解码在正式交接前就失败时，正式监听仍收到一次错误且不展示坏图', () async {
    final dir = await Directory.systemTemp.createTemp('hero-trace-failure-');
    addTearDown(() => dir.delete(recursive: true));
    final damaged = await File('${dir.path}/broken.png')
        .writeAsBytes([1, 2, 3]);
    final key = FileImage(damaged);
    addTearDown(() => key.evict());
    final primed = PrimedHeroFrame(key, HomeHeroFrameTrace());
    final failed = Completer<Object>();
    final first = ImageStreamListener((image, _) {
      image.dispose();
      fail('损坏的文件不能解码成首帧');
    }, onError: (error, _) => failed.complete(error));
    primed.stream.addListener(first);
    final error = await failed.future;
    primed.stream.removeListener(first);
    final failures = <Object>[];
    var frames = 0;
    final display = ImageStreamListener((image, _) {
      image.dispose();
      frames++;
    }, onError: (error, _) => failures.add(error));
    primed.stream.addListener(display);
    primed.dispose();
    primed.stream.removeListener(display);
    expect(frames, 0);
    expect(failures, [same(error)]);
  });

  test('首图冷加载一次，普通 FileImage 与计时器共享 pending 和热缓存', () async {
    final dir = await Directory.systemTemp.createTemp('hero-trace-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/local.png');
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff009955), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 16);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    await file.writeAsBytes(data!.buffer.asUint8List());
    final key = FileImage(file);
    addTearDown(() => key.evict());
    final cold = HomeHeroFrameTrace();
    final early = PrimedHeroFrame(key, cold);
    final first = early.stream;
    final pending = key.resolve(ImageConfiguration.empty);
    expect(first.key, same(pending.key));
    final ready = Completer<void>();
    final listener = ImageStreamListener((frame, _) {
      frame.dispose();
      cold.decoded();
      ready.complete();
    }, onError: ready.completeError);
    first.addListener(listener);
    early.dispose();
    await ready.future;
    first.removeListener(listener);
    final coldLine = cold.report();
    expect(coldLine, contains('cache=cold'));
    expect(coldLine, contains('primed=true'));
    expect(coldLine, contains('readMs='));
    expect(coldLine, contains('decodeMs='));
    expect(coldLine, contains('toPresentedMs='));
    expect(coldLine, isNot(contains(dir.path)));
    final hot = HomeHeroFrameTrace();
    final second = hot
        .provider(FileImage(file))
        .resolve(ImageConfiguration.empty);
    expect(second.key, same(first.key));
    hot.decoded();
    final hotLine = hot.report();
    expect(hotLine, contains('cache=shared'));
    expect(hotLine, isNot(contains('readMs=')));
    expect(hotLine, isNot(contains('decodeMs=')));
  });

  test('已校验的首项直接用原图字节解码，复用 FileImage 键且不二次打开文件', () async {
    final dir = await Directory.systemTemp.createTemp('hero-verified-');
    addTearDown(() => dir.delete(recursive: true));
    final key = FileImage(File('${dir.path}/never-written.png'));
    addTearDown(() => key.evict());
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff009955), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 16);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final trace = HomeHeroFrameTrace();
    final primed = PrimedHeroFrame(key, trace, verifiedBytes: data!.buffer.asUint8List());
    addTearDown(primed.dispose);
    final normal = key.resolve(ImageConfiguration.empty);
    expect(normal.key, same(primed.stream.key));
    final done = Completer<(int, int)>();
    final listener = ImageStreamListener((frame, _) {
      done.complete((frame.image.width, frame.image.height));
      frame.dispose();
    }, onError: done.completeError);
    normal.addListener(listener);
    addTearDown(() => normal.removeListener(listener));
    expect(await done.future, (32, 16));
    expect(trace.report(), contains('cache=verified'));
    expect(trace.report(), isNot(contains('readMs=')));
    expect(trace.report(), contains('bufferMs='));
  });

  if (const bool.fromEnvironment('WEBHTV_OFFLINE_BENCH')) {
    testWidgets('离线高清首图：独立冷键下文件与已验证字节到解码回调', (tester) async {
      const pairs = 6;
      final png = (await tester.runAsync(_hdHeroPng))!;
      expect(png.length, inInclusiveRange(128 * 1024, 6 * 1024 * 1024));
      final dir = Directory.systemTemp.createTempSync('hero-hd-ab-');
      final keys = <FileImage>{};
      try {
        for (var i = 0; i < pairs; i++) {
          final metrics = <String>[];
          // 同一份原图交替 AB/BA；冷的是 ImageCache，不是系统文件缓存。
          for (final verified in [i.isOdd, i.isEven]) {
            try {
              final result = await tester.runAsync(
                () => _coldHeroSample(dir, png, keys, i, verified: verified),
              );
              metrics.add(result!);
            } finally {
              // 只用模拟帧释放 ImageCache 延至帧末销毁的句柄，不计时。
              tester.binding.scheduleFrame();
              await tester.pump();
            }
          }
          debugPrint(
            'OFFLINE_HERO_AB clock=wall end=decode_callback imageCache=cold '
            'pair=${i + 1} pixels=1920x1080 pngBytes=${png.length} '
            'shared=${metrics.length} ${metrics.join(' ')}',
          );
        }
        expect(keys, hasLength(pairs * 2));
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  }
}

Future<Uint8List> _hdHeroPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = ui.Paint();
  final random = Random(42);
  for (var y = 0.0; y < 1080; y += 6) {
    for (var x = 0.0; x < 1920; x += 6) {
      paint.color = ui.Color(0xff000000 | random.nextInt(1 << 24));
      canvas.drawRect(ui.Rect.fromLTWH(x, y, 6, 6), paint);
    }
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(1920, 1080);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return Uint8List.sublistView(data!);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Future<String> _coldHeroSample(
  Directory dir,
  Uint8List png,
  Set<FileImage> keys,
  int pair, {
  required bool verified,
}) async {
  const scope = 'offline-hero';
  const timeout = Duration(seconds: 10);
  final mode = verified ? 'verified' : 'file';
  final candidate = HomeHeroStartupCandidate(
    key: '$pair-$mode',
    sourceUrl: 'https://fixture.invalid/hero.png',
    title: 'HD',
    bytes: png,
  );
  final cache = HomeHeroStartupCache(directory: dir);
  await cache.save(scope, [candidate]); // 合成、写盘、保存时试解码均不计时。

  final wall = Stopwatch();
  final lead = Completer<(CachedHomeHero, Uint8List?, int)>();
  void receive(CachedHomeHero hero, [Uint8List? bytes]) {
    lead.complete((hero, bytes, wall.elapsedMicroseconds));
  }

  final decoded = Completer<(int, int, bool)>();
  final listener = ImageStreamListener((frame, synchronous) {
    wall.stop(); // 普通 FileImage 收到首个解码结果，不代表物理上屏。
    try {
      decoded.complete((frame.image.width, frame.image.height, synchronous));
    } finally {
      frame.dispose();
    }
  }, onError: decoded.completeError);

  FileImage? key;
  PrimedHeroFrame? primed;
  ImageStream? normal;
  wall.start();
  final reading = cache.readAsync(
    scope,
    onFirst: verified ? null : receive,
    onValidatedLead: verified ? receive : null,
  );
  try {
    // 首条到达就开始解码，不等待整批返回。字节组的 leadUs 包含转移。
    final (hero, bytes, leadUs) = await lead.future.timeout(timeout);
    key = FileImage(File(hero.filePath));
    final cold = imageCache.statusForKey(key).untracked;
    final trace = HomeHeroFrameTrace();
    final startUs = wall.elapsedMicroseconds;
    primed = PrimedHeroFrame(key, trace, verifiedBytes: bytes);
    final pending = imageCache.statusForKey(key).pending;
    normal = FileImage(File(hero.filePath)).resolve(ImageConfiguration.empty);
    normal.addListener(listener);
    final frame = await decoded.future.timeout(timeout);
    final totalUs = wall.elapsedMicroseconds;

    expect(keys.add(key), isTrue);
    expect(cold, isTrue);
    expect(pending, isTrue);
    expect(normal.key, same(primed.stream.key));
    expect(key.resolve(ImageConfiguration.empty).key, same(normal.key));
    expect(frame, (1920, 1080, false));
    expect(hero.key, candidate.key);
    expect((hero.width, hero.height), (1920, 1080));
    expect((await reading).single.filePath, hero.filePath);
    expect(listEquals(bytes, png), verified);
    final report = trace.report();
    expect(report, contains(verified ? 'cache=verified' : 'cache=cold'));
    expect(report.contains('readMs='), !verified);
    expect(report.contains('bufferMs='), verified);
    expect(leadUs, greaterThan(0));
    expect(totalUs, greaterThan(startUs));
    // resolveUs 包含文件读取或建缓冲；decodeMs 从缓冲就绪起，含调度。
    final decode = RegExp(r'decodeMs=(\d+)').firstMatch(report);
    expect(decode, isNotNull);
    return '${mode}LeadUs=$leadUs ${mode}ResolveUs=${totalUs - startUs} '
        '${mode}DecodeMs=${decode![1]} ${mode}TotalUs=$totalUs';
  } finally {
    normal?.removeListener(listener);
    primed?.dispose();
    if (key != null) imageCache.evict(key);
    await reading;
    if (key != null) expect(imageCache.statusForKey(key).untracked, isTrue);
  }
}
