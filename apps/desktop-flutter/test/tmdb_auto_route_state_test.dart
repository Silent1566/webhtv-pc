/// 自动线路在 AppState 层的解析与失败切换（`docs/phase4/design/03` §5.7）。
///
/// 钉住三件事：
/// 1. 配置里存的是 `auto`，**读出来**的海报/后景地址是具体线路（消费者不必认识自动）；
/// 2. 设置页看到的「当前实际线路」来自同一个解析结果；
/// 3. 图片连续失败会换线，单张失败不会。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:webhtv_pc/core/tmdb_config.dart';
import 'package:webhtv_pc/core/tmdb_route.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/tmdb_service.dart';
import 'package:webhtv_pc/state/app_state.dart';

class _ImageHostClient extends http.BaseClient {
  _ImageHostClient({this.broken = const {}, this.firstRouteGate});

  final Set<String> broken;
  final Completer<void>? firstRouteGate;
  final List<Uri> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    if (request.url.host == 'images.tmdb.org') {
      await firstRouteGate?.future;
    }
    if (broken.contains(request.url.host)) {
      throw const SocketException('route down');
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(List<int>.filled(1024, 1)),
      200,
      request: request,
    );
  }
}

Future<AppState> _createState(
  WidgetTester tester, {
  bool bootstrap = true,
  _ImageHostClient? client,
  Set<String> broken = const {},
  String apiBase = 'auto',
  String imageBase = 'auto',
  bool disposeOnTearDown = true,
}) async {
  final temp = Directory.systemTemp.createTempSync('tmdb-auto-state-');
  final paths = AppPaths.resolve(
    overrides: {
      'config': '${temp.path}/config',
      'data': '${temp.path}/data',
      'cache': '${temp.path}/cache',
      'state': '${temp.path}/logs',
    },
  );
  Directory(paths.configDir).createSync(recursive: true);
  File(paths.settingsPath).writeAsStringSync(
    jsonEncode({
      'tmdb': {
        'enabled': true,
        'apiBase': apiBase,
        'apiKey': 'key',
        'imageBase': imageBase,
        'backdropBase': imageBase,
        'language': 'zh-CN',
      },
    }),
  );
  final state = AppState(
    paths: paths,
    log: LogService(),
    externalPlayerDetector: () => const [],
    warmAutoRoutes: false,
    tmdbService: TmdbService(
      config: () => const TmdbConfig(apiKey: 'key'),
      client: client ?? _ImageHostClient(broken: broken),
    ),
  );
  addTearDown(() {
    if (disposeOnTearDown) state.dispose();
    temp.deleteSync(recursive: true);
  });
  if (bootstrap) await tester.runAsync(state.bootstrap);
  return state;
}

void main() {
  testWidgets('在途手动测速共享一轮，完成后仍可手动重试', (tester) async {
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    final client = _ImageHostClient(firstRouteGate: gate);
    final state = await _createState(tester, client: client);
    await tester.runAsync(() async {
      var notifications = 0;
      state.addListener(() => notifications++);
      final first = state.refreshTmdbAutoRoutes();
      final callers = List.generate(8, (_) => state.refreshTmdbAutoRoutes());
      expect(callers.every((future) => identical(future, first)), isTrue);
      final heldRequests = client.requests.length;
      gate.complete();
      final sentences = await Future.wait([first, ...callers]);
      expect(heldRequests, 1);
      expect(sentences.toSet(), hasLength(1));
      expect(notifications, 1);
      for (final route in tmdbImageAutoCandidates) {
        expect(
          client.requests.where(
            (url) => url.toString() == tmdbImageProbeUrl(route),
          ),
          hasLength(1),
        );
      }
      expect(await state.refreshTmdbAutoRoutes(), contains('自动线路已测速'));
      expect(client.requests, hasLength(tmdbImageAutoCandidates.length * 2));
      expect(notifications, 2);
    });
  });

  testWidgets('突发失败与手动测速不启动并行探测，冷却线路不重复通知', (tester) async {
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    final client = _ImageHostClient(
      firstRouteGate: gate,
      broken: {'images.tmdb.org'},
    );
    final state = await _createState(tester, client: client);
    await tester.runAsync(() async {
      var notifications = 0;
      state.addListener(() => notifications++);
      for (var i = 0; i < 20; i++) {
        state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/$i.jpg');
      }
      final manual = state.refreshTmdbAutoRoutes();
      final heldRequests = client.requests.length;
      final heldNotifications = notifications;
      gate.complete();
      await manual;
      await pumpEventQueue();
      expect(heldRequests, 1);
      expect(heldNotifications, 1);
      expect(client.requests, hasLength(tmdbImageAutoCandidates.length));
      expect(notifications, 2);
      expect(state.tmdbRouteStatus().imageHost, isNot('images.tmdb.org'));
    });
  });

  testWidgets('相同图片重复回报不算两张，另一张失败仍触发换线', (tester) async {
    final state = await _createState(tester, broken: {'images.tmdb.org'});
    var notifications = 0;
    state.addListener(() => notifications++);
    for (var i = 0; i < 10; i++) {
      state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/one.jpg');
    }
    final duplicateNotifications = notifications;
    final duplicateHost = state.tmdbRouteStatus().imageHost;
    state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/two.jpg');
    await tester.runAsync(pumpEventQueue);
    expect(duplicateNotifications, 0);
    expect(duplicateHost, 'images.tmdb.org');
    expect(state.tmdbRouteStatus().imageHost, isNot('images.tmdb.org'));
  });

  testWidgets('测速完成后自动失败重测防抖，手动测速可恢复线路', (tester) async {
    final broken = <String>{'images.tmdb.org'};
    final client = _ImageHostClient(broken: broken);
    final state = await _createState(tester, client: client);
    await tester.runAsync(() async {
      await state.refreshTmdbAutoRoutes();
      final route = state.tmdbRouteStatus().imageBase;
      state.reportTmdbImageFailure('$route/one.jpg');
      state.reportTmdbImageFailure('$route/two.jpg');
      await pumpEventQueue();
      expect(client.requests, hasLength(tmdbImageAutoCandidates.length));
      broken.clear();
      await state.refreshTmdbAutoRoutes();
      expect(client.requests, hasLength(tmdbImageAutoCandidates.length * 2));
      // 已恢复的官方线路再次两张失败，不能仍被当成冷却中而忽略。
      var notifications = 0;
      state.addListener(() => notifications++);
      state.reportTmdbImageFailure(
        'https://images.tmdb.org/t/p/w342/new-one.jpg',
      );
      state.reportTmdbImageFailure(
        'https://images.tmdb.org/t/p/w342/new-two.jpg',
      );
      expect(notifications, 1);
    });
  });

  testWidgets('设置切换丢弃旧测速结果，新的自动设置可重新测速', (tester) async {
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    final client = _ImageHostClient(firstRouteGate: gate);
    final state = await _createState(tester, client: client);
    await tester.runAsync(() async {
      final pending = state.refreshTmdbAutoRoutes();
      await state.saveTmdbConfig(
        state.tmdbUserConfig.copyWith(imageBase: 'https://image.tmdb.org'),
      );
      var notifications = 0;
      state.addListener(() => notifications++);
      // 取消本身必须能结束调用，不依赖底层 HTTP 返回。
      await pending;
      expect(client.requests, hasLength(1));
      expect(notifications, 0);
      await state.saveTmdbConfig(
        state.tmdbUserConfig.copyWith(imageBase: 'auto'),
      );
      expect(state.tmdbRouteStatus().imageHost, 'images.tmdb.org');
      final next = state.refreshTmdbAutoRoutes();
      gate.complete();
      expect(await next, contains('自动线路已测速'));
      expect(client.requests, hasLength(1 + tmdbImageAutoCandidates.length));
    });
  });

  testWidgets('dispose 取消在途测速并停止后续候选请求', (tester) async {
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    final client = _ImageHostClient(firstRouteGate: gate);
    final state = await _createState(
      tester,
      client: client,
      disposeOnTearDown: false,
    );
    await tester.runAsync(() async {
      final pending = state.refreshTmdbAutoRoutes();
      state.dispose();
      await pending;
      gate.complete();
      expect(client.requests, hasLength(1));
      state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/one.jpg');
      state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/two.jpg');
      await state.refreshTmdbAutoRoutes();
      expect(client.requests, hasLength(1));
    });
  });

  testWidgets('配置导入切换取消旧测速，不清除新配置的在途闸门', (tester) async {
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    final client = _ImageHostClient(firstRouteGate: gate);
    final state = await _createState(tester, client: client);
    await tester.runAsync(() async {
      final previous = state.refreshTmdbAutoRoutes();
      final imported = await state.importConfig(
        '{"sites":[{"key":"local-test","name":"Local test","type":99,"api":"https://example.invalid"}]}',
      );
      expect(imported, isTrue, reason: state.lastError?.toString());
      final next = state.refreshTmdbAutoRoutes();
      await previous;
      final shared = state.refreshTmdbAutoRoutes();
      final sharedNext = identical(next, shared);
      final heldRequests = client.requests.length;
      gate.complete();
      await Future.wait([next, shared]);
      expect(sharedNext, isTrue);
      expect(heldRequests, 2);
      expect(client.requests, hasLength(1 + tmdbImageAutoCandidates.length));
    });
  });

  testWidgets('设置加载前不探测自动线路，加载后仍能测速', (tester) async {
    final client = _ImageHostClient();
    final state = await _createState(tester, bootstrap: false, client: client);

    final pending = await tester.runAsync(state.refreshTmdbAutoRoutes);
    expect(pending, 'TMDB 设置尚未加载');
    expect(client.requests, isEmpty);

    await tester.runAsync(state.bootstrap);
    final ready = await tester.runAsync(state.refreshTmdbAutoRoutes);
    expect(ready, contains('自动线路已测速'));
    expect(client.requests, isNotEmpty);
  });

  testWidgets('设置加载前的图片失败不抛异常，也不计入加载后的换线阈值', (tester) async {
    final client = _ImageHostClient(broken: {'images.tmdb.org'});
    final state = await _createState(tester, bootstrap: false, client: client);
    var notifications = 0;
    state.addListener(() => notifications++);

    state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/early.jpg');
    expect(notifications, 0);
    expect(client.requests, isEmpty);

    await tester.runAsync(state.bootstrap);
    state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/first.jpg');
    await tester.runAsync(pumpEventQueue);
    expect(state.tmdbRouteStatus().imageHost, 'images.tmdb.org');
    expect(client.requests, isEmpty);
  });

  testWidgets('自动图片线路：配置存 auto，读出来是具体地址', (tester) async {
    final state = await _createState(tester);

    expect(state.tmdbUserConfig.imageBase, 'auto');
    expect(state.tmdbUserConfig.apiBase, 'auto');
    expect(state.tmdbConfig.imageBase, 'https://images.tmdb.org/t/p/w342');
    expect(state.tmdbConfig.backdropBase, 'https://images.tmdb.org/t/p/w1280');

    final status = state.tmdbRouteStatus();
    expect(status.imageAuto, isTrue);
    expect(status.apiAuto, isTrue);
    expect(status.imageHost, 'images.tmdb.org');
    expect(status.imageLabel, contains('自动'));
    expect(status.apiLabel, contains('自动'));
  });

  testWidgets('非自动配置原样透传（不会被解析改写）', (tester) async {
    final state = await _createState(
      tester,
      apiBase: 'https://api.tmdb.org',
      imageBase: 'https://jsnzkpg4.pages.dev/https://image.tmdb.org',
    );
    expect(
      state.tmdbConfig.imageBase,
      'https://jsnzkpg4.pages.dev/https://image.tmdb.org/t/p/w342',
    );
    final status = state.tmdbRouteStatus();
    expect(status.imageAuto, isFalse);
    expect(status.imageLabel, isNot(contains('自动')));
  });

  testWidgets('单张图片失败不换线，连续两张才换', (tester) async {
    final state = await _createState(tester, broken: {'images.tmdb.org'});

    state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/one.jpg');
    expect(state.tmdbConfig.imageBase, 'https://images.tmdb.org/t/p/w342');

    state.reportTmdbImageFailure('https://images.tmdb.org/t/p/w342/two.jpg');
    // 换线后异步重测一次：图片主机必须不再是坏掉的那条。
    await tester.runAsync(pumpEventQueue);
    expect(state.tmdbRouteStatus().imageHost, isNot('images.tmdb.org'));
    expect(
      state.tmdbConfig.imageBase,
      isNot(startsWith('https://images.tmdb.org')),
    );
  });

  testWidgets('重新测速返回人话并避开坏线路', (tester) async {
    final state = await _createState(tester, broken: {'images.tmdb.org'});
    final sentence = await tester.runAsync(state.refreshTmdbAutoRoutes);
    expect(sentence, contains('自动线路已测速'));
    expect(state.tmdbRouteStatus().imageHost, isNot('images.tmdb.org'));
  });

  testWidgets('图片不是自动时，重新测速什么都不做', (tester) async {
    final state = await _createState(
      tester,
      imageBase: 'https://images.tmdb.org',
    );
    final sentence = await tester.runAsync(state.refreshTmdbAutoRoutes);
    expect(sentence, '当前不是自动线路');
  });
}
