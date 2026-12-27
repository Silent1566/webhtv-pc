import 'package:webhtv_pc/core/danmaku.dart';
import 'package:webhtv_pc/services/companion/danmaku.dart';
import 'package:webhtv_pc/services/companion/playback.dart';

void check(bool ok, String why) { if (!ok) throw StateError(why); }

void main() {
  const list = [
    DanmakuItem(timeMs: 0, text: '太早'),
    DanmakuItem(timeMs: 1000, text: '下界'),
    DanmakuItem(timeMs: 16000, text: '片尾灯光'),
    DanmakuItem(timeMs: 16001, text: '未来'),
  ];
  CompanionDanmaku? bind({
    String title = '雾中行 第二季', String episode = '第3集',
    int? number, bool direct = false,
  }) => CompanionDanmaku.bind(
    generation: 12, selection: 3, items: list,
    title: '雾中行 第二季', year: 2023, season: 2, episode: 3, isTv: true,
    episodeLabel: '第03集', fromEpisodeSource: direct,
    matchTitle: title, matchEpisode: episode, matchNumber: number,
  );
  final live = bind()!;
  final values = live.window(generation: 12, selection: 3, items: list, positionMs: 16700, offsetMs: 700);
  check(values.map((e)=>e.text).join(',') == '下界,片尾灯光' && values.last.atMs == 16700, 'wrong offset');
  check(bind(episode:'第4集') == null && bind(number: 9) == null, 'other episode');
  check(bind(episode:'未知') == null && bind(episode:'') == null, 'no match');
  check(bind(title:'另一个故事') == null && bind(title:'雾中行 第一季') == null, 'other season');
  check(bind(title:'雾中行 第二季 (2024)') == null, 'other year');
  check(bind(episode:'', title:'', direct:true) != null, 'episode source');
  for (final (generation, selection, items) in [(13,3,list),(12,4,list),(12,3,list.toList())]) {
    check(live.window(generation:generation, selection:selection, items:items, positionMs:16700, offsetMs:700).isEmpty,
          'old source or episode');
  }
  final p = CompanionPlayback(
    title:'雾中行', episodeLabel:'E3', isTv:true, positionMs:16700, durationMs:40000, isPlaying:true, episodeIndex:2,
    viewerComments:[
      for (var n = 0; n < 31; n++) (atMs:11010+n, text: '我看到$n'),
      (atMs:16000, text: '😊' * 95), (atMs:16500, text: 'https://test.invalid/'),
      (atMs:16500, text: '@name'), (atMs:16500, text: 'uid:Alice'),
    ],
  );
  check(p.viewerItems.length == 12 && (p.viewerItems.last['text'] as String).runes.length == 80, 'text and item limits');
  check(p.viewerItems.first['text'] == '我看到20', 'order');
  check(bind(episode: 'S01E03') == null, 'wrong season in episode');
  check(bind(episode: '第4集', number: 3) == null, 'conflicting episode metadata');
  final file = CompanionPlayback(title:'影库.file.mkv', episodeLabel:'私人剧集.mkv', isTv:true,
      positionMs:10, durationMs:10000, isPlaying:true, episodeIndex:0);
  check(!file.mediaRef.toString().contains('.mkv'), 'raw file name');
}
