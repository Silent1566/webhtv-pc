import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webhtv_pc/core/edited_hls_timeline.dart';
import 'package:webhtv_pc/services/mdk/mdk_engine.dart';
import 'package:webhtv_pc/services/mdk_player.dart';

import 'support/mdk/fake_engine.dart';

class _ControlledSeekEngine extends FakeMdkEngine {
  int result = 8000;
  bool? lastPrecise;
  Completer<int>? pendingSeek;

  @override
  Future<int> seek(int positionMs, {bool precise = true}) async {
    seekPositions.add(positionMs);
    lastPrecise = precise;
    if (pendingSeek case final pending?) return pending.future;
    if (result >= 0) positionValue = result;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _ControlledSeekEngine engine;
  late MdkPlatformPlayer adapter;

  setUp(() {
    engine = _ControlledSeekEngine()
      ..info = const MdkMediaInfo(durationMs: 90000)
      ..prepareResult = 5000
      ..positionValue = 5000;
    MdkEngineProvider.factory = () => engine;
    adapter = MdkPlatformPlayer();
  });

  tearDown(() async {
    await adapter.dispose();
    MdkEngineProvider.factory = FvpMdkEngine.create;
  });

  test(
    'negative native seek result rejects without publishing the target',
    () async {
      await adapter.open(
        Media('https://example.invalid/one.m3u8'),
        play: false,
      );
      engine.result = -10;
      await expectLater(
        adapter.seek(const Duration(seconds: 70)),
        throwsA(isA<StateError>()),
      );
      expect(adapter.state.position, const Duration(seconds: 5));
    },
  );

  test(
    'successful seek publishes the observed native position, not its request',
    () async {
      await adapter.open(
        Media('https://example.invalid/one.m3u8'),
        play: false,
      );
      engine.result = 8000;
      await adapter.seek(const Duration(seconds: 9));
      expect(adapter.state.position, const Duration(seconds: 8));
    },
  );

  test(
    'buffer is the absolute end position, not MDK buffered duration',
    () async {
      await adapter.open(
        Media('https://example.invalid/one.m3u8'),
        play: false,
      );
      engine.bufferedValue = 3000;
      engine.emitStatus(const MdkMediaStatus(loaded: true));
      await Future<void>.delayed(Duration.zero);
      expect(adapter.state.position, const Duration(seconds: 5));
      expect(adapter.state.buffer, const Duration(seconds: 8));
    },
  );

  test(
    'replacement open stops the old engine before replacing media',
    () async {
      await adapter.open(Media('https://example.invalid/one.m3u8'));
      await adapter.open(Media('https://example.invalid/two.m3u8'));
      final stopIndex = engine.calls.lastIndexOf('setPlaybackState:stopped');
      final mediaIndex = engine.calls.lastIndexOf(
        'setMedia:https://example.invalid/two.m3u8',
      );
      expect(stopIndex, greaterThanOrEqualTo(0));
      expect(stopIndex, lessThan(mediaIndex));
    },
  );

  test('an old seek result cannot overwrite a newly opened episode', () async {
    await adapter.open(Media('https://example.invalid/one.m3u8'), play: false);
    engine.pendingSeek = Completer<int>();
    final oldSeek = adapter.seek(const Duration(seconds: 70));
    await Future<void>.delayed(Duration.zero);
    engine.prepareResult = 1000;
    engine.positionValue = 1000;
    await adapter.open(Media('https://example.invalid/two.m3u8'), play: false);
    engine.pendingSeek!.complete(70000);
    await oldSeek;
    expect(adapter.state.playlist.medias.single.uri, contains('two.m3u8'));
    expect(adapter.state.position, const Duration(seconds: 1));
  });

  test(
    'reopened media reports native EOF without a texture callback',
    () async {
      final completions = <bool>[];
      final subscription = adapter.stream.completed.listen(completions.add);
      addTearDown(subscription.cancel);
      final media = Media('https://example.invalid/one.m3u8');
      await adapter.open(media);
      await adapter.open(media);
      engine.positionValue = 89980;
      engine.emitStatus(const MdkMediaStatus(buffering: true), notify: false);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(
        adapter.state.completed,
        isFalse,
        reason: 'An empty buffer is not EOF',
      );
      engine.emitStatus(const MdkMediaStatus(end: true), notify: false);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(adapter.state.completed, isTrue);
      engine.emitStatus(const MdkMediaStatus(end: true));
      await Future<void>.delayed(Duration.zero);
      expect(completions.where((completed) => completed), hasLength(1));
    },
  );

  test('seek after EOF restarts the stopped progress sampler', () async {
    await adapter.open(Media('https://example.invalid/one.m3u8'));
    engine.positionValue = 89980;
    engine.emitStatus(const MdkMediaStatus(end: true));
    await Future<void>.delayed(Duration.zero);
    expect(adapter.state.completed, isTrue);
    engine.prepareResult = 8000;
    engine.positionValue = 8000;
    await adapter.seek(const Duration(seconds: 8));
    expect(engine.preparePositions.last, 8000);
    await adapter.play();
    engine.positionValue = 9000;
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(adapter.state.position, const Duration(seconds: 9));
  });

  test('user seek selects the upstream accurate policy', () async {
    await adapter.open(Media('https://example.invalid/one.m3u8'));
    await adapter.seek(const Duration(seconds: 8));
    expect(engine.lastPrecise, isTrue);
  });

  test('a newer seek in the same episode owns the reported landing', () async {
    await adapter.open(Media('https://example.invalid/one.m3u8'));
    final pending = Completer<int>();
    engine.pendingSeek = pending;
    final oldSeek = adapter.seek(const Duration(seconds: 70));
    await Future<void>.delayed(Duration.zero);
    engine.pendingSeek = null;
    engine.result = 10000;
    await adapter.seek(const Duration(seconds: 10));
    pending.complete(70000);
    await oldSeek;
    expect(adapter.state.position, const Duration(seconds: 10));
  });

  test('exact duration is clamped inside the native half-open range', () async {
    await adapter.open(Media('https://example.invalid/one.m3u8'));
    engine.result = 89980;
    await adapter.seek(const Duration(seconds: 90));
    expect(engine.seekPositions.last, 89999);
    expect(adapter.state.position.inMilliseconds, 89980);
  });

  test(
    'old engine errors during preparation cannot poison the replacement',
    () async {
      await adapter.open(Media('https://example.invalid/one.m3u8'));
      final errors = <String>[];
      final subscription = adapter.stream.error.listen(errors.add);
      addTearDown(subscription.cancel);
      engine.holdPrepare = true;
      final opening = adapter.open(Media('https://example.invalid/two.m3u8'));
      await Future<void>.delayed(Duration.zero);
      engine.emitEvent(1, 'old-stream', 'late error');
      await Future<void>.delayed(Duration.zero);
      expect(errors, isEmpty);
      engine.pendingPrepares.last.complete(-1);
      await expectLater(opening, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      expect(errors.single, contains('two.m3u8'));
    },
  );
  test('EOF replay preserves the canonical playlist start position', () async {
    await adapter.open(
      Media(
        'https://example.invalid/one.m3u8',
        start: const Duration(seconds: 1),
      ),
    );
    engine.positionValue = 89980;
    engine.emitStatus(const MdkMediaStatus(end: true));
    await Future<void>.delayed(Duration.zero);
    engine.prepareResult = 8000;
    engine.positionValue = 8000;
    await adapter.seek(const Duration(seconds: 8));
    expect(
      adapter.state.playlist.medias.single.start,
      const Duration(seconds: 1),
    );
    await adapter.jump(0);
    expect(engine.preparePositions.last, 1000);
  });
  test(
    'EOF during seek cannot stop the decoder before the seek callback',
    () async {
      await adapter.open(Media('https://example.invalid/one.m3u8'));
      engine.pendingSeek = Completer<int>();
      final seeking = adapter.seek(const Duration(milliseconds: 89999));
      await Future<void>.delayed(Duration.zero);
      engine.positionValue = 89980;
      engine.emitStatus(const MdkMediaStatus(end: true));
      await Future<void>.delayed(Duration.zero);
      expect(adapter.state.completed, isFalse);
      expect(engine.playbackState, MdkPlaybackState.playing);
      engine.pendingSeek!.complete(89980);
      await seeking;
      expect(adapter.state.completed, isTrue);
      expect(adapter.state.position.inMilliseconds, 89980);
    },
  );
  test(
    'stale EOF callbacks cannot complete the currently loaded media',
    () async {
      await adapter.open(Media('https://example.invalid/first.m3u8'));
      await adapter.open(Media('https://example.invalid/second.m3u8'));
      engine.emitStatus(const MdkMediaStatus(end: true));
      engine.emitStatus(const MdkMediaStatus(loaded: true), notify: false);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.state.completed, isFalse);
    },
  );

  test(
    'losing verified edited timestamps restores native progress and duration',
    () async {
      await adapter.dispose();
      final uri = Uri.parse('https://example.invalid/verified.ts');
      final evidence = EditedHlsTimeline([
        (uri: uri, startMs: 2000, durationMs: 4000),
      ]);
      final packet = Uint8List(188 * 3)
        ..[0] = 0x47
        ..[188] = 0x47
        ..[376] = 0x47;
      final ticks = 5000 * 90;
      packet.setRange(188, 206, [
        0x47,
        0x41,
        0,
        0x10,
        0,
        0,
        1,
        0xe0,
        0,
        0,
        0x80,
        0x80,
        5,
        0x21 | ((ticks >> 29) & 0x0e),
        (ticks >> 22) & 0xff,
        1 | ((ticks >> 14) & 0xfe),
        (ticks >> 7) & 0xff,
        1 | ((ticks << 1) & 0xfe),
      ]);
      evidence.capture(uri)!(packet);
      var active = true;
      adapter = MdkPlatformPlayer(
        observeEditedHlsTimelineFor: (_) =>
            () => active ? evidence : null,
      );
      engine = _ControlledSeekEngine()
        ..info = const MdkMediaInfo(durationMs: 12000)
        ..prepareResult = 5000
        ..positionValue = 5000;
      await adapter.open(Media('https://example.invalid/edited.m3u8'));
      expect(adapter.state.position.inMilliseconds, 2000);
      expect(adapter.state.duration.inMilliseconds, 6000);
      engine.positionValue = 10000;
      engine.emitStatus(const MdkMediaStatus(loaded: true));
      await Future<void>.delayed(Duration.zero);
      expect(
        adapter.state.position.inMilliseconds,
        10000,
        reason: 'Unmapped media must not remain frozen on the last edit sample',
      );
      expect(adapter.state.duration.inMilliseconds, 12000);
      active = false;
      engine.positionValue = 11000;
      engine.emitStatus(const MdkMediaStatus(loaded: true));
      await Future<void>.delayed(Duration.zero);
      expect(adapter.state.position.inMilliseconds, 11000);
      expect(adapter.state.completed, isFalse);
    },
  );
  group('resume with discontinuous HLS packet time', () {
    EditedHlsTimeline evidence() {
      final uri = Uri.parse('https://example.invalid/observed.ts');
      final timeline = EditedHlsTimeline([
        (uri: uri, startMs: 10000, durationMs: 2000),
      ]);
      const pts = 7000 * 90;
      final bytes = Uint8List(188 * 3)
        ..[0] = 0x47
        ..[376] = 0x47;
      bytes.setRange(188, 206, [
        0x47,
        0x41,
        0,
        0x10,
        0,
        0,
        1,
        0xe0,
        0,
        0,
        0x80,
        0x80,
        5,
        0x21 | ((pts >> 29) & 0x0e),
        (pts >> 22) & 0xff,
        1 | ((pts >> 14) & 0xfe),
        (pts >> 7) & 0xff,
        1 | ((pts << 1) & 0xfe),
      ]);
      timeline.capture(uri)!(bytes);
      return timeline;
    }

    Future<void> openWith({
      required int retryLanding,
      required bool hasEvidence,
    }) async {
      await adapter.dispose();
      engine = _ControlledSeekEngine()
        ..info = const MdkMediaInfo(durationMs: 12000, startTimeMs: 1000)
        ..prepareReply = (position) => position == 11500 ? -8 : retryLanding;
      final timeline = evidence();
      adapter = MdkPlatformPlayer(
        observeEditedHlsTimelineFor: (_) =>
            () => hasEvidence ? timeline : null,
      );
      await adapter.open(
        Media(
          'https://example.invalid/discontinuous.m3u8',
          start: const Duration(milliseconds: 11500),
        ),
        play: false,
      );
    }

    test(
      'a late HLS resume retries once and reports the proven landing',
      () async {
        await openWith(retryLanding: 7550, hasEvidence: true);
        expect(engine.preparePositions, [11500, 7500]);
        expect(adapter.state.position.inMilliseconds, 11550);
        expect(adapter.state.completed, isFalse);
        expect(adapter.state.playing, isFalse);
      },
    );

    test('a negative resume with no packet evidence is not retried', () async {
      await expectLater(
        openWith(retryLanding: 7550, hasEvidence: false),
        throwsStateError,
      );
      expect(engine.preparePositions, [11500]);
      expect(adapter.state.duration, Duration.zero);
    });

    test('a wrong retry landing does not claim playback success', () async {
      await expectLater(
        openWith(retryLanding: 400, hasEvidence: true),
        throwsStateError,
      );
      expect(engine.preparePositions, [11500, 7500]);
      expect(adapter.state.duration, Duration.zero);
    });
  });
}
