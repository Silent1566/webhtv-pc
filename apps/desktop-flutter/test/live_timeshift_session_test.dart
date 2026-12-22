import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/live_timeshift.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/request_cancellation.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/ui/live_playback_session.dart';

import 'live_playback_session_test.dart' show FixtureLiveService, FixtureState;

class ShiftLiveService extends FixtureLiveService {
  final requests = <String>[];
  final gates = <Completer<LiveTimeshiftResult>>[];
  final cancellations = <RequestCancellation?>[];
  @override
  Future<LiveTimeshiftResult> resolveTimeshift({
    required String url,
    required LiveSource source,
    required String channelUrl,
    HeaderMap? channelHeaders,
    List<HeaderRule> globalHeaders = const [],
    RequestCancellation? cancellation,
  }) {
    requests.add(url);
    cancellations.add(cancellation);
    final gate = Completer<LiveTimeshiftResult>();
    gates.add(gate);
    return gate.future;
  }
}

class ShiftFixture {
  ShiftFixture._(this.service, this.state, this.session, this.clock);
  final ShiftLiveService service;
  final FixtureState state;
  final LivePlaybackSession session;
  final List<int> clock;
}

ShiftFixture shiftFixture({bool valid = true}) {
  final dir = Directory.systemTemp.createTempSync('webhtv-live-shift-session-');
  final service = ShiftLiveService();
  final state = FixtureState(
    paths: AppPaths.resolve(
      overrides: {
        'config': '${dir.path}/config',
        'data': '${dir.path}/data',
        'cache': '${dir.path}/cache',
        'state': '${dir.path}/state',
      },
    ),
    log: LogService(),
    liveService: service,
  );
  final clock = [1700003600000];
  final source = LiveSource(
    name: '源',
    type: 3,
    url: 'https://fixture.test/live.json',
  );
  final channels = [
    LiveChannel(
      name: '时移频道',
      group: '组',
      urls: [
        'https://fixture.test/live-1.m3u8',
        'https://fixture.test/live-2.m3u8',
      ],
      timeshift: valid
          ? const LiveTimeshiftSpec(
              url: 'https://fixture.test/resolve?time={time}',
              startMs: 1700000000000,
              windowMs: 600000,
            )
          : null,
    ),
    LiveChannel(
      name: '普通频道',
      group: '组',
      urls: ['https://fixture.test/ordinary.m3u8'],
    ),
  ];
  final playlist = LivePlaylist(
    sourceName: source.name,
    groups: [LiveGroup(name: '组', channels: channels)],
  );
  final session = LivePlaybackSession(
    state: state,
    source: source,
    playlist: playlist,
    channel: channels.first,
    clock: () => clock.single,
  );
  addTearDown(() async {
    session.dispose();
    state.dispose();
    service.close();
    if (dir.existsSync()) await dir.delete(recursive: true);
  });
  return ShiftFixture._(service, state, session, clock);
}

LiveTimeshiftResult replay(String name) => LiveTimeshiftResult(
  url: 'https://fixture.test/$name.m3u8',
  headers: {'User-Agent': 'result-agent'},
  format: 'm3u8',
);

void main() {
  test('窗口只对显式有效能力展示，普通直播没有时移入口', () {
    final f = shiftFixture();
    expect(f.session.hasTimeshift, isTrue);
    expect(f.session.timeshiftWindow!.durationMs, 600000);
    expect(shiftFixture(valid: false).session.hasTimeshift, isFalse);
  });

  test('慢 resolver 不修改现行播放；成功仍等待 native open 确认', () async {
    final f = shiftFixture();
    final revision = f.session.playbackRevision;
    final pending = f.session.seekTimeshift(120000);
    expect(f.session.timeshiftLoading, isTrue);
    expect(f.session.playbackRevision, revision);
    expect(f.session.request.url, 'https://fixture.test/live-1.m3u8');
    f.service.gates.single.complete(replay('replay'));
    expect(await pending, isTrue);
    expect(f.session.isTimeshiftReplaying, isFalse);
    expect(f.session.request.url, 'https://fixture.test/replay.m3u8');
    expect(f.session.request.isLive, isTrue);
    expect(f.session.request.format, 'm3u8');
    f.session.confirmPlayback(f.session.playbackRevision);
    expect(f.session.isTimeshiftReplaying, isTrue);
  });

  test('拖動按绝对 epoch 定位，窗口前移只夹紧，不改变目标时间', () async {
    final f = shiftFixture();
    final target = f.session.timeshiftWindow!.seekEpoch(120000);
    f.clock[0] += 10000;
    final pending = f.session.seekTimeshiftEpoch(target);
    expect(
      f.service.requests.single,
      'https://fixture.test/resolve?time=$target',
    );
    f.service.gates.single.complete(replay('target'));
    await pending;
    f.session.confirmPlayback(f.session.playbackRevision);
    expect(f.session.timeshiftPosition(Duration.zero), 110000);
    f.clock[0] += 1000;
    expect(f.session.timeshiftPosition(const Duration(seconds: 1)), 110000);
  });

  test('最新请求获胜，旧 resolver 迟到和旧 open confirm 都无效', () async {
    final f = shiftFixture();
    final first = f.session.seekTimeshift(120000);
    final second = f.session.seekTimeshift(240000);
    expect(f.service.cancellations.first!.isCancelled, isTrue);
    f.service.gates[1].complete(replay('new'));
    expect(await second, isTrue);
    final newRevision = f.session.playbackRevision;
    f.service.gates[0].complete(replay('old'));
    expect(await first, isFalse);
    expect(f.session.request.url, 'https://fixture.test/new.m3u8');
    f.session.confirmPlayback(newRevision - 1);
    expect(f.session.isTimeshiftReplaying, isFalse);
    f.session.confirmPlayback(newRevision);
    expect(f.session.isTimeshiftReplaying, isTrue);
  });

  test('新拖动令上一请求已发起但未确认的 open 过期', () async {
    final f = shiftFixture();
    final first = f.session.seekTimeshift(120000);
    f.service.gates[0].complete(replay('first'));
    await first;
    final oldRevision = f.session.playbackRevision;
    final second = f.session.seekTimeshift(240000);
    expect(f.session.isPlaybackCurrent(oldRevision), isFalse);
    f.session.confirmPlayback(oldRevision);
    expect(f.session.isTimeshiftReplaying, isFalse);
    f.service.gates[1].complete(replay('second'));
    await second;
    f.session.confirmPlayback(f.session.playbackRevision);
    expect(f.session.isTimeshiftReplaying, isTrue);
  });

  test('错误 resolver 保留已确认回看和播放修订', () async {
    final f = shiftFixture();
    final first = f.session.seekTimeshift(120000);
    f.service.gates[0].complete(replay('first'));
    await first;
    f.session.confirmPlayback(f.session.playbackRevision);
    final revision = f.session.playbackRevision;
    final failed = f.session.seekTimeshift(240000);
    f.service.gates[1].completeError(AppError(AppErrorKind.liveHttp, '失败'));
    expect(await failed, isFalse);
    expect(f.session.playbackRevision, revision);
    expect(f.session.request.url, 'https://fixture.test/first.m3u8');
    expect(f.session.isTimeshiftReplaying, isTrue);
    expect(f.session.timeshiftError, isNotNull);
  });

  for (final action in ['channel', 'line', 'dispose']) {
    test('切换 $action 使在途时移失效，迟到不能覆盖新状态', () async {
      final f = shiftFixture();
      final pending = f.session.seekTimeshift(120000);
      switch (action) {
        case 'channel':
          f.session.selectChannel(f.session.playlist.allChannels.last);
        case 'line':
          f.session.selectLine(1);
        case 'dispose':
          f.session.dispose();
      }
      final revision = f.session.playbackRevision;
      f.service.gates.single.complete(replay('late'));
      expect(await pending, isFalse);
      expect(f.session.playbackRevision, revision);
      expect(f.session.request.url, isNot('https://fixture.test/late.m3u8'));
    });
  }

  test('回直播是 resolver epoch=0，暂停状态与来源/线路保留', () async {
    final f = shiftFixture();
    final first = f.session.seekTimeshift(120000, playWhenReady: false);
    f.service.gates[0].complete(replay('paused'));
    await first;
    expect(f.session.requestPlayWhenReady, isFalse);
    f.session.confirmPlayback(f.session.playbackRevision);
    final pending = f.session.seekTimeshift(null, playWhenReady: false);
    expect(f.service.requests.last, 'https://fixture.test/resolve?time=0');
    f.service.gates[1].complete(replay('live'));
    await pending;
    f.session.confirmPlayback(f.session.playbackRevision);
    expect(f.session.isTimeshiftReplaying, isFalse);
    expect(f.session.lineIndex, 0);
    expect(f.session.channel.name, '时移频道');
    expect(f.session.requestPlayWhenReady, isFalse);
  });

  test('直播暂停时以 raw position 锚定墙钟，窗口仍滑动；恢复不残留暂停锚', () {
    final f = shiftFixture();
    f.session.observeTimeshiftPlayback(
      position: const Duration(seconds: 10),
      playing: false,
    );
    expect(f.session.timeshiftPosition(const Duration(seconds: 10)), 600000);
    f.clock[0] += 30000;
    expect(f.session.timeshiftPosition(const Duration(seconds: 10)), 570000);
    f.session.observeTimeshiftPlayback(
      position: const Duration(seconds: 40),
      playing: true,
    );
    expect(f.session.timeshiftPosition(const Duration(seconds: 40)), 600000);
  });
}
