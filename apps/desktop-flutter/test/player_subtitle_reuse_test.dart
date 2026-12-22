// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/subtitle.dart';
import 'package:webhtv_pc/services/subtitle_service.dart';
import 'package:webhtv_pc/ui/player_controller.dart';

import 'support/player_navigation_fixture.dart';
import 'support/libmpv_guard.dart';

const _a = 'https://subs.test/a.srt';
const _b = 'https://subs.test/b.ass';
const _bad = 'https://subs.test/bad.srt';

SubtitleInfo _info(String url, String name) => SubtitleInfo(
  url: url,
  name: name,
  format: url.endsWith('.ass') ? 'ass' : 'srt',
);

SubtitleDocument _document(String url) => SubtitleDocument(
  text: '1\n00:00:01,000 --> 00:00:02,000\n$url\n',
  format: url.endsWith('.ass') ? 'ass' : 'srt',
  encoding: 'utf-8',
  sourceUrl: url,
  byteLength: url.length,
);

class _Loader implements SubtitleLoader {
  final calls = <String>[];
  final gates = <String, Completer<SubtitleDocument>>{};

  @override
  Future<SubtitleDocument> load(
    SubtitleInfo subtitle, {
    Map<String, String> headers = const {},
  }) {
    calls.add(subtitle.url);
    return gates[subtitle.url]?.future ?? Future.value(_document(subtitle.url));
  }
}

class _CountingLoader implements SubtitleLoader {
  _CountingLoader(this.delegate);
  final SubtitleLoader delegate;
  final calls = <String>[];
  @override
  Future<SubtitleDocument> load(
    SubtitleInfo subtitle, {
    Map<String, String> headers = const {},
  }) {
    calls.add(subtitle.url);
    return delegate.load(subtitle, headers: headers);
  }
}

class _NativeSubtitleIO extends NavigationNativeIO {
  _NativeSubtitleIO() {
    properties.addAll({
      'sid': 'auto',
      'track-list': '[]',
      'demuxer': '',
      'demuxer-lavf-format': '',
      'pause': 'yes',
      'speed': '1.75',
      'aid': '2',
      'secondary-sid': '3',
    });
  }

  final propertyWrites = <(String, String)>[];
  final mpvCommands = <List<String>>[];
  final rejectedFiles = <String>{};
  final demuxerValuesDuringAdd = <(String, String)>[];
  final subtitleTrackCalls = <SubtitleTrack>[];
  bool rejectNextAdd = false;
  Completer<void>? commandGate;
  int opens = 0;
  int _nextId = 1;
  final _tracks = <Map<String, Object?>>[];
  final addedFiles = <String>[];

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
    properties[property] = value;
  }

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    mpvCommands.add(List<String>.of(command));
    if (command.first != 'sub-add') return;
    await commandGate?.future;
    final path = command[1];
    addedFiles.add(path);
    demuxerValuesDuringAdd.add((
      properties['demuxer'] ?? '',
      properties['demuxer-lavf-format'] ?? '',
    ));
    if (rejectNextAdd || rejectedFiles.contains(path)) {
      rejectNextAdd = false;
      throw StateError('MPV rejected subtitle');
    }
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
  Future<void> setSubtitleTrack(
    SubtitleTrack track, {
    bool synchronized = true,
  }) async {
    subtitleTrackCalls.add(track);
    if (track.uri) addedFiles.add(track.id);
  }

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async {
    opens++;
    _tracks.clear();
    properties['track-list'] = '[]';
    properties['sid'] = 'auto';
    await media.open(playable, play: play);
  }
}

class _PlainMediaIO extends PlatformPlayer {
  _PlainMediaIO() : super(configuration: const PlayerConfiguration());

  final subtitleTrackCalls = <SubtitleTrack>[];
  final addedFiles = <String>[];

  @override
  Future<void> setSubtitleTrack(
    SubtitleTrack track, {
    bool synchronized = true,
  }) async {
    subtitleTrackCalls.add(track);
    if (track.uri) addedFiles.add(track.id);
  }

  @override
  Future<void> dispose({bool synchronized = true}) => super.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _disposeController(PlayerController controller, PlatformPlayer media) {
  addTearDown(() async {
    controller.dispose();
    await Future<void>.delayed(Duration.zero);
    final files = switch (media) {
      _NativeSubtitleIO value => value.addedFiles,
      _PlainMediaIO value => value.addedFiles,
      _ => const <String>[],
    };
    for (final path in files) {
      final file = File(path);
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // Test and controller cleanup may reach the same temporary file.
      }
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skipWithoutLibmpv = libmpvUnavailableReason;
  if (skipWithoutLibmpv == null) {
    MediaKit.ensureInitialized(
      libmpv: Platform.environment['WEBHTV_TEST_LIBMPV'],
    );
  }

  test(
    'translated subtitle uses the active session only, not the source loader',
    () async {
      final loader = _Loader();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_a, 'A')]);
      final original = controller.externalOptions.single;
      expect(await controller.selectSubtitle(original), isTrue);
      const text = '1\n00:00:01,000 --> 00:00:02,000\n字幕译文\n';
      expect(await controller.applyTranslatedSubtitle(text, 'srt'), isTrue);
      final translated = controller.selectedSubtitle!;
      expect(controller.selectedSubtitleDocument?.text, text);
      expect(await File(media.addedFiles.last).readAsString(), text);
      expect(await controller.selectSubtitle(original), isTrue);
      expect(await controller.selectSubtitle(translated), isTrue);
      expect(controller.selectedSubtitleDocument?.text, text);
      expect(loader.calls, [_a]);
      expect(media.addedFiles, hasLength(2));
      expect(await controller.applyTranslatedSubtitle(text, '../srt'), isFalse);
      expect(controller.selectedSubtitle, translated);
    },
    skip: skipWithoutLibmpv,
  );

  test(
    'native subtitle switching reuses loaded MPV ids without reloading',
    () async {
      final loader = _Loader();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
        initialRate: 1.75,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_a, 'A'), _info(_b, 'B')]);
      final originalA = controller.externalOptions[0];

      expect(await controller.selectSubtitle(originalA), isTrue);
      expect(
        await controller.selectSubtitle(controller.externalOptions[1]),
        isTrue,
      );
      expect(await controller.selectSubtitle(originalA), isTrue);

      expect(loader.calls, [_a, _b]);
      expect(media.mpvCommands.map((command) => command.first), [
        'sub-add',
        'sub-add',
      ]);
      expect(
        media.propertyWrites
            .where((write) => write.$1 == 'sid')
            .map((write) => write.$2),
        ['1'],
      );
      expect(media.properties['sid'], '1');
      expect(controller.selectedSubtitle?.url, _a);
      expect(controller.selectedSubtitleDocument?.sourceUrl, _a);
      expect(media.opens, 0);
      expect(media.subtitleTrackCalls, isEmpty);
    },
  );

  test('reselecting an external subtitle pins it first with latest metadata and cached track', () async {
    final loader = _Loader();
    final media = _NativeSubtitleIO();
    final controller = PlayerController(
      player: Player(platformPlayer: media),
      subtitleLoader: loader,
    );
    _disposeController(controller, media);
    controller.setExternalSubtitles([_info(_a, 'A'), _info(_b, 'B')]);
    final a = controller.externalOptions[0];
    final b = controller.externalOptions[1];
    expect(await controller.selectSubtitle(a), isTrue);
    expect(await controller.selectSubtitle(b), isTrue);
    expect(controller.externalOptions.map((option) => option.url), [_b, _a]);
    final updated = SubtitleOption(
      id: 'external:provider',
      label: 'A updated',
      kind: SubtitleSourceKind.external,
      url: _a,
      format: 'srt',
      providerId: 'provider-new',
      sourceLabel: 'Latest source',
    );
    expect(await controller.selectSubtitle(updated), isTrue);
    expect(controller.externalOptions.map((option) => option.url), [_a, _b]);
    expect(controller.externalOptions.first.label, 'A updated');
    expect(controller.externalOptions.first.providerId, 'provider-new');
    expect(controller.externalOptions.first.sourceLabel, 'Latest source');
    expect(controller.selectedSubtitle?.id, a.id);
    expect(controller.selectedSubtitle?.label, 'A updated');
    expect(loader.calls, [_a, _b]);
    expect(media.mpvCommands, hasLength(2));
    expect(media.properties['sid'], '1');
  });

  test(
    'a rejected external add preserves the last selected subtitle',
    () async {
      final loader = _Loader();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_b, 'B'), _info(_bad, 'Bad')]);
      expect(
        await controller.selectSubtitle(controller.externalOptions[0]),
        isTrue,
      );
      media.rejectNextAdd = true;

      expect(
        await controller.selectSubtitle(controller.externalOptions[1]),
        isFalse,
      );
      expect(controller.selectedSubtitle?.url, _b);
      expect(controller.selectedSubtitleDocument?.sourceUrl, _b);
      expect(controller.subtitleError, isNotNull);
      expect(media.properties['sid'], '1');
    },
  );

  test(
    'different URLs sharing external zero are treated as different sources',
    () async {
      final loader = _Loader();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_a, 'A')]);
      final first = controller.externalOptions.single;
      expect(await controller.selectSubtitle(first), isTrue);

      controller.setExternalSubtitles([_info(_b, 'B')]);
      final second = controller.externalOptions.single;
      expect(second.id, first.id);
      expect(second.url, _b);
      expect(await controller.selectSubtitle(second), isTrue);

      expect(loader.calls, [_a, _b]);
      expect(media.mpvCommands, hasLength(2));
      expect(controller.selectedSubtitle?.url, _b);
      expect(controller.selectedSubtitleDocument?.sourceUrl, _b);
    },
  );

  test(
    'a delayed older subtitle selection cannot override a newer one',
    () async {
      final loader = _Loader()..gates[_a] = Completer<SubtitleDocument>();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_a, 'A'), _info(_b, 'B')]);

      final oldSelection = controller.selectSubtitle(
        controller.externalOptions[0],
      );
      expect(
        await controller.selectSubtitle(controller.externalOptions[1]),
        isTrue,
      );
      loader.gates[_a]!.complete(_document(_a));

      expect(await oldSelection, isFalse);
      expect(controller.selectedSubtitle?.url, _b);
      expect(media.mpvCommands, hasLength(1));
      expect(media.mpvCommands.single[1], endsWith('.ass'));
    },
  );

  test('opening new media invalidates external track reuse', () async {
    final loader = _Loader();
    final media = _NativeSubtitleIO();
    final controller = PlayerController(
      player: Player(platformPlayer: media),
      subtitleLoader: loader,
    );
    _disposeController(controller, media);
    controller.setExternalSubtitles([_info(_a, 'A')]);
    final option = controller.externalOptions.single;
    expect(await controller.selectSubtitle(option), isTrue);
    final oldFile = File(media.addedFiles.single);
    expect(oldFile.existsSync(), isTrue);

    final opened = await controller.open(
      'https://video.test/new.mkv',
      awaitFirstFrame: false,
      play: false,
    );
    expect(opened.succeeded, isTrue);
    expect(await controller.selectSubtitle(option), isTrue);

    expect(loader.calls, [_a, _a]);
    expect(media.mpvCommands, hasLength(2));
    expect(media.opens, 1);
    expect(oldFile.existsSync(), isFalse);
  });

  test(
    'a delayed old-media subtitle load cannot add after media open',
    () async {
      final loader = _Loader()..gates[_a] = Completer<SubtitleDocument>();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_a, 'A')]);

      final pending = controller.selectSubtitle(
        controller.externalOptions.single,
      );
      final opened = await controller.open(
        'https://video.test/next.mkv',
        awaitFirstFrame: false,
        play: false,
      );
      expect(opened.succeeded, isTrue);
      loader.gates[_a]!.complete(_document(_a));

      expect(await pending, isFalse);
      expect(media.mpvCommands, isEmpty);
      expect(controller.selectedSubtitle, isNull);
    },
  );

  test('HLS demuxer overrides are cleared only during sub-add', () async {
    final loader = _Loader();
    final media = _NativeSubtitleIO()
      ..properties['demuxer'] = 'lavf'
      ..properties['demuxer-lavf-format'] = 'mpegts';
    final controller = PlayerController(
      player: Player(platformPlayer: media),
      subtitleLoader: loader,
    );
    _disposeController(controller, media);
    controller.setExternalSubtitles([_info(_a, 'A')]);

    expect(
      await controller.selectSubtitle(controller.externalOptions.single),
      isTrue,
    );

    expect(media.demuxerValuesDuringAdd, [('', '')]);
    expect(media.properties['demuxer'], 'lavf');
    expect(media.properties['demuxer-lavf-format'], 'mpegts');
  });

  test(
    'native subtitle commands leave playback and other tracks untouched',
    () async {
      final loader = _Loader();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
        initialRate: 1.75,
      );
      _disposeController(controller, media);
      final rateBefore = controller.rate;
      controller.setExternalSubtitles([_info(_a, 'A')]);

      expect(
        await controller.selectSubtitle(controller.externalOptions.single),
        isTrue,
      );

      expect(media.media.state.playing, isFalse);
      expect(controller.rate, rateBefore);
      expect(media.opens, 0);
      expect(media.properties['pause'], 'yes');
      expect(media.properties['speed'], '1.75');
      expect(media.properties['aid'], '2');
      expect(media.properties['secondary-sid'], '3');
      expect(
        media.propertyWrites.map((write) => write.$1),
        isNot(contains('aid')),
      );
      expect(
        media.propertyWrites.map((write) => write.$1),
        isNot(contains('secondary-sid')),
      );
    },
  );

  test('headless libmpv switches SRT and ASS in one paused media session', () async {
    final player = Player(
      configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
    );
    final native = player.platform! as NativePlayer;
    await native.setProperty('ao', 'null');
    await native.setProperty('vo', 'null');
    final files = Directory.systemTemp.createTempSync(
      'webhtv-subtitle-native-',
    );
    final srt = File('${files.path}/a.srt')
      ..writeAsStringSync('1\n00:00:01,000 --> 00:00:04,000\nSRT A\n');
    final ass = File('${files.path}/b.ass')
      ..writeAsStringSync(
        '[Script Info]\nScriptType: v4.00+\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,ASS B\n',
      );
    final invalid = File('${files.path}/bad.srt')
      ..writeAsStringSync('<html>not a subtitle</html>');
    final service = SubtitleService();
    final loader = _CountingLoader(service);
    final controller = PlayerController(player: player, subtitleLoader: loader);
    native.isVideoControllerAttached = false;
    addTearDown(() async {
      final released = Completer<void>();
      native.release.add(() async => released.complete());
      controller.dispose();
      await released.future.timeout(const Duration(seconds: 10));
      service.close();
      if (files.existsSync()) files.deleteSync(recursive: true);
    });
    final mediaPath = File('../../packages/test-fixtures/media/sample.mp4')
        .absolute
        .path;
    expect(
      (await controller.open(
        mediaPath,
        awaitFirstFrame: false,
        play: false,
      )).succeeded,
      isTrue,
    );
    await controller.setRate(1.75);
    await player.seek(const Duration(seconds: 2));
    controller.setExternalSubtitles([
      _info(srt.path, 'SRT A'),
      _info(ass.path, 'ASS B'),
    ]);
    final sourceA = controller.externalOptions[0];
    final sourceB = controller.externalOptions[1];
    expect(
      await controller.selectSubtitle(sourceA),
      isTrue,
      reason: controller.subtitleError,
    );
    final sidA = await native.getProperty('sid');
    expect(
      await controller.selectSubtitle(sourceB),
      isTrue,
      reason: controller.subtitleError,
    );
    final sidB = await native.getProperty('sid');
    expect(sidB, isNot(sidA));
    expect(
      await controller.selectSubtitle(sourceA),
      isTrue,
      reason: controller.subtitleError,
    );
    expect(
      controller.rawSubtitleTrackInfos.map((t) => t.id),
      containsAll([sidA, sidB]),
    );
    expect(
      controller.embeddedOptions.map((o) => o.id),
      isNot(contains('embedded:$sidA')),
    );
    expect(
      controller.embeddedOptions.map((o) => o.id),
      isNot(contains('embedded:$sidB')),
    );
    expect(await controller.selectSecondarySubtitle(sidB), isTrue);
    expect(await native.getProperty('secondary-sid'), sidB);
    expect(await native.getProperty('sid'), sidA);
    final lines = await player.stream.subtitle
        .firstWhere(
          (cue) =>
              cue.join(' ').contains('SRT A') &&
              cue.join(' ').contains('ASS B'),
        )
        .timeout(
          const Duration(seconds: 3),
          onTimeout: () => player.state.subtitle,
        );
    const expected = ['SRT A', 'ASS B'];
    final primary = await native.getProperty('sub-text');
    final secondary = await native.getProperty('secondary-sub-text');
    debugPrint(
      '[cue] sid=$sidA secondary-sid=$sidB sub-text=$primary secondary-sub-text=$secondary stream=$lines',
    );
    expect([primary, secondary], expected);
    expect(lines, expected);
    final beforePosition = double.parse(await native.getProperty('time-pos'));
    final beforePlaylist = await native.getProperty('playlist-pos');
    final beforeAid = await native.getProperty('aid');
    expect(
      await controller.selectSubtitle(sourceA),
      isTrue,
      reason: controller.subtitleError,
    );
    expect(loader.calls, [srt.path, ass.path]);
    expect(await native.getProperty('sid'), sidA);
    expect(player.state.track.subtitle.id, sidA);
    expect(await native.getProperty('secondary-sid'), sidB);
    expect(await native.getProperty('playlist-pos'), beforePlaylist);
    expect(await native.getProperty('aid'), beforeAid);
    expect(await native.getProperty('pause'), 'yes');
    expect(double.parse(await native.getProperty('speed')), 1.75);
    expect(
      double.parse(await native.getProperty('time-pos')),
      closeTo(beforePosition, 0.05),
    );
    expect(controller.selectedSubtitleDocument?.sourceUrl, srt.path);
    expect(
      await controller.selectSubtitle(
        externalSubtitleOptions([_info(invalid.path, 'Invalid')]).single,
      ),
      isFalse,
    );
    expect(await native.getProperty('sid'), sidA);
    expect(controller.selectedSubtitle?.url, srt.path);
    expect(controller.subtitleError, isNotNull);
    expect(controller.externalOptions.map((option) => option.url), [
      srt.path,
      ass.path,
    ]);
    expect(
      await controller.selectSubtitle(sourceB),
      isTrue,
      reason: controller.subtitleError,
    );
    expect(await native.getProperty('sid'), sidB);
    expect(await native.getProperty('secondary-sid'), 'no');
    expect(controller.secondarySubtitleId, 'no');
    expect(loader.calls.where((file) => file == ass.path), hasLength(1));
  }, skip: skipWithoutLibmpv);

  test(
    'secondary document reads only confirmed current-session cache',
    () async {
      final loader = _Loader();
      final media = _NativeSubtitleIO();
      final controller = PlayerController(
        player: Player(platformPlayer: media),
        subtitleLoader: loader,
      );
      _disposeController(controller, media);
      controller.setExternalSubtitles([_info(_a, 'A'), _info(_b, 'B')]);
      expect(controller.secondarySubtitleDocument, isNull);
      final a = controller.externalOptions[0];
      final b = controller.externalOptions[1];
      expect(await controller.selectSubtitle(a), isTrue);
      expect(await controller.selectSubtitle(b), isTrue);
      expect(await controller.selectSubtitle(a), isTrue);
      expect(await controller.selectSecondarySubtitle('2'), isTrue);
      final snapshot = controller.secondarySubtitleDocument;
      expect(snapshot?.sourceUrl, _b);
      expect(identical(controller.secondarySubtitleDocument, snapshot), isTrue);
      expect(loader.calls, [_a, _b]);
      expect(await controller.selectSecondarySubtitle('999'), isFalse);
      expect(identical(controller.secondarySubtitleDocument, snapshot), isTrue);
      expect(await controller.selectSecondarySubtitle('no'), isTrue);
      expect(controller.secondarySubtitleDocument, isNull);
      expect(await controller.selectSecondarySubtitle('2'), isTrue);
      final opened = await controller.open(
        'https://video.test/next.mkv',
        awaitFirstFrame: false,
        play: false,
      );
      expect(opened.succeeded, isTrue);
      expect(controller.secondarySubtitleDocument, isNull);
      expect(await controller.selectSecondarySubtitle('2'), isFalse);
      expect(controller.secondarySubtitleDocument, isNull);
      expect(loader.calls, [_a, _b]);
    },
  );

  test('non-native players continue to use setSubtitleTrack', () async {
    final loader = _Loader();
    final media = _PlainMediaIO();
    final controller = PlayerController(
      player: Player(platformPlayer: media),
      subtitleLoader: loader,
    );
    _disposeController(controller, media);
    controller.setExternalSubtitles([_info(_a, 'A')]);

    expect(
      await controller.selectSubtitle(controller.externalOptions.single),
      isTrue,
    );

    expect(loader.calls, [_a]);
    expect(media.subtitleTrackCalls, hasLength(1));
    expect(media.subtitleTrackCalls.single.uri, isTrue);
    expect(media.subtitleTrackCalls.single.id, endsWith('.srt'));
    expect(controller.selectedSubtitleDocument?.sourceUrl, _a);
  });
}
