/// 真机冒烟：在**真实应用进程**里验证固定版本的 libmdk 能解码本地媒体。
///
/// 为什么必须在 integration_test 里跑：`package:fvp/mdk.dart` 的 prepare/seek
/// 完成回调由 fvp 原生层 post 回 Dart isolate。`flutter test` 的 flutter_tester
/// 没有这套引擎回调，prepare 永远不返回（实测 30s 超时）。真实应用进程里插件
/// 注册完整，四个断言才有意义。
///
/// 运行（Windows，先构建过一次以便 native 库存在）：
///   flutter test integration_test/mdk_native_smoke_test.dart -d windows
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webhtv_pc/services/mdk/mdk_engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('libmdk 解码本地 MP4：首帧、位置前进、暂停冻结、seek', (tester) async {
    final fixture = File('../../packages/test-fixtures/media/sample.mp4');
    expect(fixture.existsSync(), isTrue, reason: '媒体夹具必须存在');

    final engine = FvpMdkEngine.create();
    addTearDown(engine.disposeAsync);

    engine.setProperty('avio.headers', '');
    engine.setMedia(fixture.absolute.path);
    final prepared = await engine.prepare(positionMs: 0);
    expect(prepared, greaterThanOrEqualTo(0), reason: 'prepare 必须成功');

    final info = engine.mediaInfo;
    expect(info.video, isNotEmpty, reason: '必须识别到视频流');
    expect(info.durationMs, greaterThan(0), reason: '必须拿到时长');

    engine.setPlaybackState(MdkPlaybackState.playing);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(engine.positionMs, greaterThan(0), reason: '播放中位置必须前进');

    engine.setPlaybackState(MdkPlaybackState.paused);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final frozen = engine.positionMs;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(engine.positionMs, frozen, reason: '暂停后位置必须冻结');

    final seeked = await engine.seek(info.durationMs ~/ 2);
    expect(seeked, greaterThanOrEqualTo(0), reason: 'seek 必须成功');
  });

  testWidgets('libmdk 解码代理形态 HLS：无后缀分片 + 206 + master 两层', (tester) async {
    final segment = File('../../packages/test-fixtures/media/segment-000.ts')
        .readAsBytesSync();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      // 代理的真实形态：入口无后缀 /p/<token>（master），变体 /p/<token>/i/0，
      // 分片也是**无后缀**的 /p/<token>/i/<n> —— 正是这一点会让 ffmpeg 的
      // extension_picky 拒绝取分片。
      final path = request.uri.path;
      final isPlaylist = path == '/p/tok' || path == '/p/tok/i/0';
      if (isPlaylist) {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        final base = 'http://127.0.0.1:${server.port}';
        response.add(
          utf8.encode(
            path == '/p/tok'
                ? '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n'
                      '$base/p/tok/i/0\n'
                : '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n'
                      '#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:6.000000,\n'
                      '$base/p/tok/i/1\n#EXT-X-ENDLIST\n',
          ),
        );
      } else {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-${segment.length - 1}/${segment.length}',
        );
        response.add(segment);
      }
      await response.close();
    });

    final engine = FvpMdkEngine.create();
    addTearDown(engine.disposeAsync);

    // 与适配器一致：网络属性 + 空 header 必须先于 setMedia。
    engine.setProperty('avio.headers', '');
    for (final entry in const {
      'avformat.extension_picky': '0',
      'avformat.allowed_segment_extensions': 'ALL',
      'avformat.allowed_extensions': 'ALL',
      'avio.reconnect': '1',
      'avio.reconnect_delay_max': '7',
    }.entries) {
      engine.setProperty(entry.key, entry.value);
    }
    engine.setMedia('http://127.0.0.1:${server.port}/p/tok');
    final prepared = await engine.prepare(positionMs: 0);
    expect(
      prepared,
      greaterThanOrEqualTo(0),
      reason: '代理形态的 HLS 必须能 prepare（回归：extension_picky 拒绝无后缀分片）',
    );

    final info = engine.mediaInfo;
    expect(info.video, isNotEmpty);
    expect(info.durationMs, greaterThan(0));

    engine.setPlaybackState(MdkPlaybackState.playing);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(engine.positionMs, greaterThan(0), reason: 'HLS 播放中位置必须前进');
  });
}
