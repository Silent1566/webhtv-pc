import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/live_playlist.dart';
import 'package:webhtv_pc/core/live_timeshift.dart';

void main() {
  for (final placeholder in ['{time}', '%7Btime%7D', '%7bTiMe%7d', '{TiMe}']) {
    test('raw/encoded time 占位替换全部且仅在有效 HTTP(S) 接口启用: $placeholder', () {
      final spec = LiveTimeshiftSpec.fromJson({
        'url':
            'HTTPS://resolver.test:443/seek?time=$placeholder&again=$placeholder',
        'start': 1700000000000,
        'window': 600000,
      })!;
      expect(spec.isValidAt(1700003600000), isTrue);
      expect(
        spec.urlFor(1700003100000),
        'HTTPS://resolver.test:443/seek?time=1700003100000&again=1700003100000',
      );
    });
  }

  for (final invalid in <Object?>[
    null,
    [],
    0,
    true,
    {
      'url': 'https://resolver.test/{time}',
      'start': '1700000000000',
      'window': 600000,
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 1700000000000.5,
      'window': 600000,
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 1700000000000,
      'window': '600000',
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 1700000000000,
      'window': double.infinity,
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 9223372036854775808.0,
      'window': 600000,
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 1700000000000,
      'window': 0,
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 1700003600000,
      'window': 600000,
    },
    {
      'url': 'https://resolver.test/{time}',
      'start': 1800000000000,
      'window': 600000,
    },
    {
      'url': 'https://resolver.test/no-token',
      'start': 1700000000000,
      'window': 600000,
    },
    {'url': 'file:///tmp/{time}', 'start': 1700000000000, 'window': 600000},
    {
      'url': 'ws://resolver.test/{time}',
      'start': 1700000000000,
      'window': 600000,
    },
    {'url': '/relative/{time}', 'start': 1700000000000, 'window': 600000},
    {'url': 'https:///bad/{time}', 'start': 1700000000000, 'window': 600000},
    {
      'url': 'https://resolver.test:0/{time}',
      'start': 1700000000000,
      'window': 600000,
    },
    {
      'url': 'https://resolver.test:65536/{time}',
      'start': 1700000000000,
      'window': 600000,
    },
    {
      'url': 'https://user:pass@resolver.test/{time}',
      'start': 1700000000000,
      'window': 600000,
    },
    {
      'url': 'https://resolver.test/white space/{time}',
      'start': 1700000000000,
      'window': 600000,
    },
  ]) {
    test('无效或未就绪时移不展示且不抛异常: $invalid', () {
      expect(
        LiveTimeshiftSpec.fromJson(invalid)?.isValidAt(1700003600000) ?? false,
        isFalse,
      );
    });
  }

  test('窗口起点取 max(start, now-window)，默认/末端回直播，负数和过早 epoch 夹紧', () {
    const spec = LiveTimeshiftSpec(
      url: 'https://resolver.test/{time}',
      startMs: 1000000,
      windowMs: 600000,
    );
    final early = spec.windowAt(1100000);
    expect(early.startMs, 1000000);
    expect(early.durationMs, 100000);
    expect(early.seekEpoch(-1), 1000000);
    expect(early.seekEpoch(null), 0);
    expect(early.seekEpoch(100000), 0);
    expect(early.seekEpoch(100001), 0);
    expect(early.clampEpoch(1), 1000000);
    final later = spec.windowAt(2000000);
    expect(later.startMs, 1400000);
    expect(later.durationMs, 600000);
    expect(later.positionFor(1500000), 100000);
  });

  test('format 提示仅映射受支持容器，未知或注入参数保持自动探测', () {
    expect(liveTimeshiftDemuxerFor('application/x-mpegURL'), 'hls');
    expect(liveTimeshiftDemuxerFor('video/mp2t'), 'mpegts');
    expect(liveTimeshiftDemuxerFor('lavfi:movie=/etc/passwd'), isNull);
  });
  test('JSON 频道显式 timeshift 能力穿过清单解析而不丢失', () {
    final spec = {
      'url': 'https://fixture.test/resolve?time=%7Btime%7D',
      'start': 1700000000000,
      'window': 600000,
    };
    final playlist = parseLivePlaylist(
      'fixture',
      jsonEncode([
        {
          'name': '测试组',
          'channel': [
            {
              'name': '测试频道',
              'urls': ['https://fixture.test/live.m3u8'],
              'timeshift': spec,
            },
          ],
        },
      ]),
    );
    expect(playlist.allChannels.single.toJson()['timeshift'], spec);
  });
  test('普通 M3U catchup 不自动获得 JSON 时移能力', () {
    final playlist = parseLivePlaylist(
      'fixture',
      [
        '#EXTM3U',
        '#EXTINF:-1 catchup="append",普通频道',
        'https://fixture.test/live.m3u8',
      ].join(String.fromCharCode(10)),
    );
    expect(
      playlist.allChannels.single.toJson().containsKey('timeshift'),
      isFalse,
    );
  });
}
