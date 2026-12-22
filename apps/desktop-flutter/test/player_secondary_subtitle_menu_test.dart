// ignore_for_file: invalid_use_of_protected_member

/// 次字幕菜单：入口开关、候选剔除、MPV 确认选中态、失败保留旧值、同轨碰撞清除与非 MPV 诚实降级。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:webhtv_pc/core/player_options.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/subtitle.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/danmaku_service.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/player_page.dart';
import 'package:webhtv_pc/ui/theme.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/libmpv_guard.dart';
import 'support/player_page_harness.dart';

// ---------------------------------------------------------------------------
// 假内核：非 NativePlayer（MDK 口径）与 NativePlayer（MPV 口径）
// ---------------------------------------------------------------------------

class _FakeMedia extends PlatformPlayer {
  _FakeMedia(this.original) : super(configuration: original.configuration) {
    stream = original.stream;
  }

  final PlatformPlayer original;

  @override
  Future<int> get handle => original.handle;

  void _report(Duration position, {bool playing = true}) {
    state = state.copyWith(
      position: position,
      duration: const Duration(seconds: 1000),
      playing: playing,
      completed: false,
    );
    original.durationController.add(state.duration);
    original.positionController.add(position);
    original.playingController.add(playing);
    original.completedController.add(false);
  }

  void reportSubtitleTracks(List<SubtitleTrack> subtitle) {
    final tracks = Tracks(subtitle: subtitle);
    state = state.copyWith(tracks: tracks);
    original.tracksController.add(tracks);
  }

  void reportCurrentTrack(Track track) {
    state = state.copyWith(track: track);
    original.trackController.add(track);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async =>
      _report(const Duration(seconds: 42), playing: play);

  @override
  Future<void> seek(Duration position) async =>
      _report(position, playing: state.playing);

  @override
  Future<void> play() async => _report(state.position);

  @override
  Future<void> pause() async => _report(state.position, playing: false);

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    reportCurrentTrack(state.track.copyWith(subtitle: track));
  }

  @override
  Future<void> dispose() async {
    unawaited(original.dispose());
    await super.dispose();
  }
}

class _FakeNativeMedia implements NativePlayer {
  _FakeNativeMedia(this.original);

  final PlatformPlayer original;
  @override
  PlayerState state = const PlayerState();
  @override
  PlayerStream get stream => original.stream;
  @override
  PlayerConfiguration get configuration => original.configuration;
  @override
  List<Future<void> Function()> get release => original.release;
  @override
  Completer<void> get videoControllerCompleter =>
      original.videoControllerCompleter;
  @override
  bool get isVideoControllerAttached => original.isVideoControllerAttached;
  @override
  set isVideoControllerAttached(bool value) =>
      original.isVideoControllerAttached = value;
  @override
  Future<int> get handle => original.handle;
  @override
  StreamController<Track> get trackController => original.trackController;
  @override
  StreamController<Tracks> get tracksController => original.tracksController;

  final properties = <String, String>{
    'sid': 'no',
    'secondary-sid': 'no',
    'track-list': '[]',
    'demuxer': '',
    'demuxer-lavf-format': '',
  };
  final _tracks = <Map<String, Object?>>[];
  final addedFiles = <String>[];
  int _nextId = 1;
  bool rejectSecondaryWrite = false;

  void _report(Duration position, {bool playing = true}) {
    state = state.copyWith(
      position: position,
      duration: const Duration(seconds: 1000),
      playing: playing,
      completed: false,
    );
    original.durationController.add(state.duration);
    original.positionController.add(position);
    original.playingController.add(playing);
    original.completedController.add(false);
  }

  void reportSubtitleTracks(List<SubtitleTrack> subtitle) {
    final tracks = Tracks(subtitle: subtitle);
    state = state.copyWith(tracks: tracks);
    _tracks
      ..clear()
      ..addAll([
        for (final t in subtitle) {'id': t.id, 'type': 'sub', 'external': false},
      ]);
    for (final t in subtitle) {
      final parsed = int.tryParse(t.id);
      if (parsed != null && parsed >= _nextId) _nextId = parsed + 1;
    }
    properties['track-list'] = jsonEncode(_tracks);
    original.tracksController.add(tracks);
  }

  void reportCurrentTrack(Track track) {
    state = state.copyWith(track: track);
    properties['sid'] = track.subtitle.id;
    original.trackController.add(track);
  }

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async => properties[property] ?? '';

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    if (property == 'secondary-sid' && rejectSecondaryWrite) return;
    // Match real libmpv: refuse sid == secondary-sid.
    if (property == 'sid' &&
        value != 'no' &&
        value != 'auto' &&
        properties['secondary-sid'] == value) {
      return;
    }
    properties[property] = value;
  }

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    if (command.first != 'sub-add') return;
    final path = command[1];
    addedFiles.add(path);
    final id = _nextId++;
    _tracks.add({
      'id': id,
      'type': 'sub',
      'external': true,
      'external-filename': path,
      'selected': true,
    });
    properties['track-list'] = jsonEncode(_tracks);
    properties['sid'] = '$id';
  }

  @override
  Future<void> observeProperty(
    String property,
    Future<void> Function(String) listener, {
    bool waitForInitialization = true,
  }) async {}

  @override
  Future<void> unobserveProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {}

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async => _report(const Duration(seconds: 42), playing: play);

  @override
  Future<void> seek(Duration position, {bool synchronized = true}) async =>
      _report(position, playing: state.playing);

  @override
  Future<void> play({bool synchronized = true}) async =>
      _report(state.position);

  @override
  Future<void> pause({bool synchronized = true}) async =>
      _report(state.position, playing: false);

  @override
  Future<void> setSubtitleTrack(
    SubtitleTrack track, {
    bool synchronized = true,
  }) async {
    reportCurrentTrack(state.track.copyWith(subtitle: track));
  }

  @override
  Future<void> dispose({bool synchronized = true}) async {
    unawaited(original.dispose());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoDanmaku implements DanmakuLoader {
  @override
  Future<DanmakuDocument> load(
    DanmakuSource source, {
    Map<String, String> headers = const {},
    bool useCache = true,
  }) async => DanmakuDocument(
    items: const [],
    format: 'xml',
    encoding: 'utf-8',
    sourceUrl: source.url,
    byteLength: 0,
    skipped: 0,
  );

  @override
  void invalidate([String? url]) {}
}

class _Fixture {
  _Fixture(this.state, this.pageKey);
  final AppState state;
  final Key pageKey;
}

int _pageSeq = 0;
int _frameOwner = 0;
_FakeMedia? _kernel;
_FakeNativeMedia? _nativeKernel;

const PlaybackRequest _request = PlaybackRequest(
  url: 'http://127.0.0.1:9/never.m3u8',
  title: '示例剧集',
  siteKey: 'fixture',
  vodId: 'demo-1',
  vodName: '示例剧集',
  episodeName: 'E3',
  flag: '线路一',
);

Future<void> _settle(WidgetTester tester) async {
  for (var round = 0; round < 2; round++) {
    await settlePlayerPage(tester, times: 4);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

Future<void> _closePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump(const Duration(milliseconds: 100));
  dismissAllToasts();
}

Future<_Fixture> _mountFixture(
  WidgetTester tester, {
  PlayerOptions? seedOptions,
  bool native = false,
}) async {
  dismissAllToasts();
  _kernel = null;
  _nativeKernel = null;
  final temp = Directory.systemTemp.createTempSync('webhtv-secondary-menu');
  final state = AppState(
    paths: AppPaths.resolve(
      overrides: {
        'config': '${temp.path}/webhtv-pc',
        'data': '${temp.path}/webhtv-pc',
        'cache': '${temp.path}/webhtv-pc/cache',
        'state': '${temp.path}/webhtv-pc/logs',
      },
    ),
    log: LogService(),
  );
  addTearDown(() {
    state.dispose();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });
  await tester.runAsync(state.bootstrap);
  if (seedOptions != null) {
    await tester.runAsync(() => state.setPlayerOptions(seedOptions));
  }
  tester.view.physicalSize = const Size(1280, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  installMediaKitMocks(tester);
  installWindowManagerMocks(tester);

  final owner = ++_frameOwner;
  final fixture = _Fixture(state, ValueKey('player-page-${++_pageSeq}'));
  var active = true;
  addTearDown(() => active = false);
  tester.binding.addPersistentFrameCallback((_) {
    if (!active || owner != _frameOwner) return;
    final video = find.byType(Video);
    if (video.evaluate().isEmpty) return;
    final player = tester.widget<Video>(video).controller.player;
    if (native) {
      if (player.platform is _FakeNativeMedia) return;
      final fake = _FakeNativeMedia(player.platform!);
      player.platform = fake;
      _nativeKernel = fake;
    } else {
      if (player.platform is _FakeMedia) return;
      final fake = _FakeMedia(player.platform!);
      player.platform = fake;
      _kernel = fake;
    }
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [child ?? const SizedBox.shrink(), const ToastHost()],
      ),
      home: PlayerPage(
        key: fixture.pageKey,
        state: state,
        request: _request,
        danmakuLoader: _NoDanmaku(),
      ),
    ),
  );
  await _settle(tester);
  expect(tester.takeException(), isNull);
  return fixture;
}

Future<void> _reportTracks(
  WidgetTester tester, {
  required List<SubtitleTrack> subtitle,
  SubtitleTrack? current,
}) async {
  if (_nativeKernel != null) {
    _nativeKernel!.reportSubtitleTracks(subtitle);
    if (current != null) _nativeKernel!.reportCurrentTrack(Track(subtitle: current));
  } else {
    expect(_kernel, isNotNull, reason: '假内核没有装上');
    _kernel!.reportSubtitleTracks(subtitle);
    if (current != null) _kernel!.reportCurrentTrack(Track(subtitle: current));
  }
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

Future<void> _openSubtitleMenu(WidgetTester tester) async {
  final page = tester.state<State<PlayerPage>>(find.byType(PlayerPage));
  debugRevealPlayerControls(page);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.byTooltip('字幕轨'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  expect(find.text('关闭字幕'), findsOneWidget, reason: '字幕菜单没有打开');
}

bool _checked(WidgetTester tester, String label) {
  final tile = find.ancestor(
    of: find.text(label),
    matching: find.byType(ListTile),
  );
  expect(tile, findsOneWidget, reason: '弹层里找不到「$label」这一行');
  return tester
      .widgetList(find.descendant(of: tile, matching: find.byIcon(Icons.check)))
      .isNotEmpty;
}

Future<void> _tapRow(WidgetTester tester, String label) async {
  final target = find.text(label);
  expect(target, findsOneWidget, reason: '弹层里找不到「$label」');
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

const SubtitleTrack _trackZh = SubtitleTrack('1', '简体', 'zh');
const SubtitleTrack _trackEn = SubtitleTrack('2', 'English', 'en');
const SubtitleTrack _trackJa = SubtitleTrack('3', '日本語', 'ja');

void main() {
  group('次字幕菜单', () {
    testWidgets(
      '无字幕轨：菜单照开，但不给次字幕分组',
      skip: libmpvUnavailableReason != null,
      (tester) async {
        await _mountFixture(tester, native: true);
        await _openSubtitleMenu(tester);

        expect(find.text('关闭字幕'), findsOneWidget);
        expect(find.text('次字幕'), findsNothing);
        expect(find.text('搜索字幕…'), findsOneWidget);
        expect(find.text('选择本地字幕文件…'), findsOneWidget);
        expect(find.text('字幕内容'), findsNothing);
        expect(find.text('翻译字幕'), findsNothing);

        await _closePage(tester);
      },
    );

    testWidgets(
      '只有一条字幕轨：不给次字幕分组（不做点了没东西的死入口）',
      skip: libmpvUnavailableReason != null,
      (tester) async {
        await _mountFixture(tester, native: true);
        await _reportTracks(tester, subtitle: [_trackZh], current: _trackZh);
        await _openSubtitleMenu(tester);

        expect(find.text('简体（zh）'), findsOneWidget);
        expect(find.text('次字幕'), findsNothing);

        await _closePage(tester);
      },
    );

    testWidgets(
      '非 MPV 内核保留主字幕选择并明确提示不支持次字幕',
      skip: libmpvUnavailableReason != null,
      (tester) async {
        final fixture = await _mountFixture(tester, native: false);
        await _reportTracks(
          tester,
          subtitle: [_trackZh, _trackEn],
          current: _trackZh,
        );
        expect(fixture.state.playerOptions.secondarySubtitleId, 'no');

        await _openSubtitleMenu(tester);
        expect(find.textContaining('次字幕仅支持 MPV'), findsOneWidget);
        expect(find.text('English · en'), findsNothing);
        expect(find.text('English（en）'), findsOneWidget);
        await _tapRow(tester, 'English（en）');
        expect(_kernel!.state.track.subtitle.id, '2');
        expect(fixture.state.playerOptions.secondarySubtitleId, 'no');

        await _closePage(tester);
      },
    );

    testWidgets(
      'MPV 两条字幕轨：出现次字幕分组，点选后内核确认生效且不污染全局设置',
      skip: libmpvUnavailableReason != null,
      (tester) async {
        final fixture = await _mountFixture(tester, native: true);
        await _reportTracks(
          tester,
          subtitle: [_trackZh, _trackEn, _trackJa],
          current: _trackZh,
        );

        await _openSubtitleMenu(tester);
        expect(find.text('次字幕'), findsOneWidget);
        expect(find.text('简体 · zh'), findsNothing);
        expect(find.text('English · en'), findsOneWidget);
        expect(_checked(tester, '关闭'), isTrue);
        expect(_checked(tester, 'English · en'), isFalse);

        await _tapRow(tester, 'English · en');
        expect(_nativeKernel!.properties['secondary-sid'], '2');
        expect(
          fixture.state.playerOptions.secondarySubtitleId,
          'no',
          reason: '运行时轨道号仅会话级保留，不得污染全局设置',
        );

        // 重开菜单：已确认生效的次字幕保持选中态。
        await _openSubtitleMenu(tester);
        expect(_checked(tester, 'English · en'), isTrue);
        expect(_checked(tester, '关闭'), isFalse);

        // 写入被拒绝时：保留之前的实际次字幕（2），不伪造选中（3），只提示错误。
        _nativeKernel!.rejectSecondaryWrite = true;
        await _tapRow(tester, '日本語 · ja');
        expect(find.textContaining('次字幕未生效'), findsOneWidget);
        expect(_nativeKernel!.properties['secondary-sid'], '2');

        dismissAllToasts();
        await tester.pump();
        await _openSubtitleMenu(tester);
        expect(_checked(tester, 'English · en'), isTrue);
        expect(_checked(tester, '日本語 · ja'), isFalse);

        await _closePage(tester);
      },
    );

    testWidgets(
      'MPV 主字幕切到当前次字幕轨：实际 secondary-sid 清为关闭且菜单同步',
      skip: libmpvUnavailableReason != null,
      (tester) async {
        await _mountFixture(tester, native: true);
        await _reportTracks(
          tester,
          subtitle: [_trackZh, _trackEn],
          current: _trackZh,
        );

        await _openSubtitleMenu(tester);
        await _tapRow(tester, 'English · en');
        expect(_nativeKernel!.properties['secondary-sid'], '2');

        await _openSubtitleMenu(tester);
        expect(_checked(tester, 'English · en'), isTrue);

        // 把主字幕切到同一条轨（2）：必须先清掉实际 secondary-sid=no 再切主轨。
        await _tapRow(tester, 'English（en）');
        expect(_nativeKernel!.properties['sid'], '2');
        expect(_nativeKernel!.properties['secondary-sid'], 'no');

        await _openSubtitleMenu(tester);
        expect(_checked(tester, '关闭'), isTrue);
        expect(find.text('English · en'), findsNothing);
        expect(find.text('简体 · zh'), findsOneWidget);

        await _closePage(tester);
      },
    );

    testWidgets(
      '已加载多条外挂字幕在主/次字幕菜单可见带来源标签，支持次字幕与键盘关闭（1024x640）',
      skip: libmpvUnavailableReason != null,
      (tester) async {
        final temp = Directory.systemTemp.createTempSync('webhtv-sub-menu-ext');
        final subA = File('${temp.path}/xunlei_zh.srt')
          ..writeAsStringSync('1\n00:00:01,000 --> 00:00:03,000\n中文字幕\n');
        final subB = File('${temp.path}/subdb_en.ass')
          ..writeAsStringSync(
            '[Script Info]\nScriptType: v4.00+\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,English Line\n',
          );
        addTearDown(() {
          if (_nativeKernel != null) {
            for (final path in _nativeKernel!.addedFiles) {
              final f = File(path);
              if (f.existsSync()) f.deleteSync();
            }
          }
          if (temp.existsSync()) temp.deleteSync(recursive: true);
        });

        await _mountFixture(tester, native: true);
        tester.view.physicalSize = const Size(1024, 640);
        tester.view.devicePixelRatio = 1;
        await tester.pump();

        final pageState = tester.state<State<PlayerPage>>(find.byType(PlayerPage));
        final controller = debugPlayerController(pageState);
        final optA = externalSubtitleOptions(
          [SubtitleInfo(url: subA.path, name: '简体双语', lang: 'zh', format: 'srt')],
          providerId: 'xunlei',
          sourceLabel: '迅雷字幕',
        ).single;
        final optB = externalSubtitleOptions(
          [SubtitleInfo(url: subB.path, name: 'English', lang: 'en', format: 'ass')],
          providerId: 'subtitledb',
          sourceLabel: 'SubtitleDB',
        ).single;
        for (final option in [optA, optB, optA]) {
          bool? result;
          unawaited(controller.selectSubtitle(option).then((ok) => result = ok));
          for (var round = 0; round < 40 && result == null; round++) {
            await tester.pump(const Duration(milliseconds: 20));
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
          expect(result, isTrue, reason: controller.subtitleError);
        }

        await _openSubtitleMenu(tester);
        expect(find.text('搜索字幕…'), findsOneWidget);
        expect(find.text('选择本地字幕文件…'), findsOneWidget);
        expect(find.text('主字幕'), findsOneWidget);
        expect(find.textContaining('共 2 条（外挂 2）'), findsOneWidget);
        expect(find.textContaining('迅雷字幕 · SRT'), findsOneWidget);
        expect(find.textContaining('SubtitleDB · ASS'), findsWidgets);
        expect(find.text('次字幕'), findsOneWidget);
        expect(find.text('English · en'), findsOneWidget);

        await _tapRow(tester, 'English · en');
        expect(_nativeKernel!.properties['sid'], '1');
        expect(_nativeKernel!.properties['secondary-sid'], '2');
        expect(controller.secondarySubtitleId, '2');
        expect(controller.selectedSubtitle?.url, subA.path);

        await _openSubtitleMenu(tester);
        expect(find.textContaining('当前次字幕'), findsOneWidget);
        expect(find.text('字幕内容'), findsOneWidget);
        expect(find.text('翻译字幕'), findsOneWidget);
        await _tapRow(tester, '字幕内容');
        await _settle(tester);
        expect(find.textContaining('中文字幕', findRichText: true), findsWidgets);
        expect(find.textContaining('English Line', findRichText: true), findsWidgets);
        await tester.tap(find.byKey(const ValueKey('subtitle-content-row-0')));
        await _settle(tester);
        expect(_nativeKernel!.state.position, const Duration(seconds: 1));

        await _openSubtitleMenu(tester);
        await _tapRow(tester, '翻译字幕');
        await _settle(tester);
        expect(find.text('翻译整轨'), findsOneWidget);
        expect(find.text('开启逐句翻译'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('翻译整轨'), findsNothing);
        expect(tester.takeException(), isNull);

        await _closePage(tester);
      },
    );
  });
}
