// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/player_tracks.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/subtitle.dart';
import 'package:webhtv_pc/services/subtitle_service.dart';
import 'package:webhtv_pc/ui/player_controller.dart';

import 'support/player_navigation_fixture.dart';

const _urlA = 'https://subs.test/a.srt';
const _urlB = 'https://subs.test/b.ass';
const _urlBad = 'https://subs.test/bad.srt';

SubtitleDocument _doc(String url) => SubtitleDocument(
  text: '1\n00:00:01,000 --> 00:00:02,000\n$url\n',
  format: url.endsWith('.ass') ? 'ass' : 'srt',
  encoding: 'utf-8',
  sourceUrl: url,
  byteLength: url.length,
);

class _Loader implements SubtitleLoader {
  final calls = <String>[];
  final failUrls = <String>{};
  @override
  Future<SubtitleDocument> load(
    SubtitleInfo subtitle, {
    Map<String, String> headers = const {},
  }) async {
    calls.add(subtitle.url);
    if (failUrls.contains(subtitle.url)) {
      throw StateError('download failed');
    }
    return _doc(subtitle.url);
  }
}

class _NativeIO extends NavigationNativeIO {
  _NativeIO() {
    properties.addAll({
      'sid': 'auto',
      'secondary-sid': 'no',
      'track-list': '[]',
      'demuxer': '',
      'demuxer-lavf-format': '',
    });
  }

  final mpvCommands = <List<String>>[];
  final propertyWrites = <(String, String)>[];
  final addedFiles = <String>[];
  final _tracks = <Map<String, Object?>>[];
  int _nextId = 1;
  bool rejectSecondaryWrite = false;
  Completer<void>? secondaryWriteGate;

  void seedEmbeddedTracks(List<SubtitleTrack> tracks) {
    for (final t in tracks) {
      final parsed = int.tryParse(t.id);
      if (parsed != null && parsed >= _nextId) _nextId = parsed + 1;
      _tracks.add({'id': t.id, 'type': 'sub', 'external': false});
    }
    properties['track-list'] = jsonEncode(_tracks);
    final current = Tracks(subtitle: tracks);
    media.state = media.state.copyWith(tracks: current);
    media.tracksController.add(current);
  }

  @override
  Future<int> get handle async => 0;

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
    propertyWrites.add((property, value));
    if (property == 'secondary-sid' && secondaryWriteGate != null) {
      final gate = secondaryWriteGate!;
      secondaryWriteGate = null;
      await gate.future;
    }
    if (property == 'secondary-sid' && rejectSecondaryWrite) {
      return;
    }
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
    mpvCommands.add(List<String>.of(command));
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
  }) async {
    _tracks.clear();
    properties['track-list'] = '[]';
    properties['sid'] = 'auto';
    properties['secondary-sid'] = 'no';
    await media.open(playable, play: play);
  }


}

class _MdkLikeIO extends PlatformPlayer {
  _MdkLikeIO() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> setSubtitleTrack(
    SubtitleTrack track, {
    bool synchronized = true,
  }) async {}
  @override
  Future<void> dispose({bool synchronized = true}) => super.dispose();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _cleanup(PlayerController controller, _NativeIO media) {
  addTearDown(() async {
    controller.dispose();
    await Future<void>.delayed(Duration.zero);
    for (final path in media.addedFiles) {
      final file = File(path);
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // Temporary subtitle cleanup is best-effort.
      }
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('raw secondary options only contain positive numeric tracks', () async {
    final media = _NativeIO();
    final controller = PlayerController(player: Player(platformPlayer: media));
    _cleanup(controller, media);
    media.seedEmbeddedTracks([
      const SubtitleTrack('1', '中文', 'zh'),
      const SubtitleTrack('0', null, null),
      const SubtitleTrack('auto', null, null),
      const SubtitleTrack('no', null, null),
      const SubtitleTrack('/tmp/unloaded.srt', null, null),
      SubtitleTrack.uri('/tmp/not-added.srt'),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.rawSubtitleTrackInfos.map((t) => t.id), ['1']);
  });

  test('nonexistent numeric ID cannot become a secondary on readback alone', () async {
    final media = _NativeIO();
    final controller = PlayerController(player: Player(platformPlayer: media));
    _cleanup(controller, media);
    expect(await controller.selectSecondarySubtitle('8'), isFalse);
    expect(media.properties['secondary-sid'], 'no');
    expect(controller.rejectedMpvProperties, isNotEmpty);
  });

  test('SubtitleOption carries optional providerId and sourceLabel metadata', () {
    final options = externalSubtitleOptions(
      const [SubtitleInfo(url: _urlA, name: '中字', lang: 'zh', format: 'srt')],
      providerId: 'xunlei',
      sourceLabel: '迅雷字幕',
    );
    expect(options.single.providerId, 'xunlei');
    expect(options.single.sourceLabel, '迅雷字幕');
  });

  test(
    'add A -> add B -> choose A reuses track, dedupes, lists both in rawSubtitleTrackInfos, and supports B as secondary',
    () async {
      final loader = _Loader()..failUrls.add(_urlBad);
      final media = _NativeIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _cleanup(controller, media);
      media.seedEmbeddedTracks([const SubtitleTrack('1', '内嵌中文', 'zh')]);
      await Future<void>.delayed(Duration.zero);

      final optA = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlA, name: '字幕 A', lang: 'zh', format: 'srt')],
        providerId: 'xunlei',
        sourceLabel: '迅雷字幕',
      ).single;
      final optB = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlB, name: '字幕 B', lang: 'en', format: 'ass')],
        providerId: 'subtitledb',
        sourceLabel: 'SubtitleDB',
      ).single;
      final optBad = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlBad, name: '坏字幕', lang: 'en', format: 'srt')],
        providerId: 'assrt',
        sourceLabel: 'ASSRT',
      ).single;

      expect(await controller.selectSubtitle(optA), isTrue);
      expect(await controller.selectSubtitle(optB), isTrue);
      expect(await controller.selectSubtitle(optA), isTrue);
      // Failed candidate must not pollute externalOptions or replace primary.
      expect(await controller.selectSubtitle(optBad), isFalse);

      expect(loader.calls, [_urlA, _urlB, _urlBad]);
      expect(media.mpvCommands.where((c) => c.first == 'sub-add'), hasLength(2));
      expect(controller.externalOptions.map((o) => o.url), [_urlA, _urlB]);
      expect(controller.externalOptions[0].sourceLabel, '迅雷字幕');
      expect(controller.externalOptions[1].sourceLabel, 'SubtitleDB');
      expect(controller.selectedSubtitle?.url, _urlA);

      // Embedded remains only track 1; raw includes embedded 1 + loaded external 2 & 3.
      expect(controller.embeddedSubtitleTrackInfos.map((t) => t.id), ['embedded:1']);
      expect(
        controller.rawSubtitleTrackInfos.map((t) => t.id),
        ['1', '2', '3'],
      );
      expect(controller.supportsSecondarySubtitle, isTrue);

      // Select B (track 3) as secondary while A (track 2) stays primary.
      expect(await controller.selectSecondarySubtitle('3'), isTrue);
      expect(media.properties['sid'], '2');
      expect(media.properties['secondary-sid'], '3');
      expect(controller.secondarySubtitleId, '3');
      expect(controller.selectedSubtitle?.url, _urlA);
    },
  );

  test(
    'switching primary to current secondary clears actual secondary-sid on MPV',
    () async {
      final loader = _Loader();
      final media = _NativeIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _cleanup(controller, media);

      final optA = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlA, name: '字幕 A', lang: 'zh', format: 'srt')],
      ).single;
      final optB = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlB, name: '字幕 B', lang: 'en', format: 'ass')],
      ).single;

      expect(await controller.selectSubtitle(optA), isTrue);
      expect(await controller.selectSubtitle(optB), isTrue);
      expect(await controller.selectSubtitle(optA), isTrue);
      expect(await controller.selectSecondarySubtitle('2'), isTrue);
      expect(controller.secondarySubtitleId, '2');

      // Switch primary to B (track 2): must clear secondary-sid BEFORE sid=2.
      expect(await controller.selectSubtitle(optB), isTrue);
      expect(media.properties['sid'], '2');
      expect(media.properties['secondary-sid'], secondarySubtitleOffId);
      expect(controller.secondarySubtitleId, secondarySubtitleOffId);
    },
  );

  test(
    'failed secondary selection preserves previous actual secondarySubtitleId',
    () async {
      final loader = _Loader();
      final media = _NativeIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _cleanup(controller, media);
      media.seedEmbeddedTracks([const SubtitleTrack('3', '日文', 'ja')]);
      await Future<void>.delayed(Duration.zero);

      final optA = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlA, name: '字幕 A', lang: 'zh', format: 'srt')],
      ).single;
      final optB = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlB, name: '字幕 B', lang: 'en', format: 'ass')],
      ).single;
      expect(await controller.selectSubtitle(optA), isTrue);
      expect(await controller.selectSubtitle(optB), isTrue);
      expect(await controller.selectSubtitle(optA), isTrue);
      expect(await controller.selectSecondarySubtitle('5'), isTrue);
      expect(controller.secondarySubtitleId, '5');

      media.rejectSecondaryWrite = true;
      expect(await controller.selectSecondarySubtitle('3'), isFalse);
      expect(controller.secondarySubtitleId, '5');
    },
  );

  test(
    'open and stop invalidate stale secondary selection and reset secondarySubtitleId',
    () async {
      final loader = _Loader();
      final media = _NativeIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _cleanup(controller, media);

      final optA = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlA, name: '字幕 A', lang: 'zh', format: 'srt')],
      ).single;
      final optB = externalSubtitleOptions(
        const [SubtitleInfo(url: _urlB, name: '字幕 B', lang: 'en', format: 'ass')],
      ).single;
      expect(await controller.selectSubtitle(optA), isTrue);
      expect(await controller.selectSubtitle(optB), isTrue);
      expect(await controller.selectSubtitle(optA), isTrue);

      final gate = Completer<void>();
      media.secondaryWriteGate = gate;
      final staleSecondary = controller.selectSecondarySubtitle('2');
      await Future<void>.delayed(Duration.zero);
      final openFuture = controller.open(
        'https://video.test/next.mkv',
        awaitFirstFrame: false,
        play: false,
      );
      gate.complete();
      expect(await staleSecondary, isFalse);
      expect((await openFuture).succeeded, isTrue);
      expect(controller.secondarySubtitleId, secondarySubtitleOffId);
    },
  );

  test('non-NativePlayer (MDK) reports supportsSecondarySubtitle false', () async {
    final media = _MdkLikeIO();
    final controller = PlayerController(player: Player(platformPlayer: media));
    addTearDown(controller.dispose);
    expect(controller.supportsSecondarySubtitle, isFalse);
    expect(await controller.selectSecondarySubtitle('2'), isFalse);
    expect(controller.secondarySubtitleId, secondarySubtitleOffId);
  });

}
