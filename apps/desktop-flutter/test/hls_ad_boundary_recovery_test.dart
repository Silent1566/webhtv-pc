import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/edited_hls_timeline.dart';
import 'package:webhtv_pc/core/hls_ad_boundary_recovery.dart';

final _first = Uri.parse('https://fixture.invalid/first.ts');
final _afterCut = Uri.parse('https://fixture.invalid/after-cut.ts');

EditedHlsTimeline _timeline() => EditedHlsTimeline(
  [
    (uri: _first, startMs: 0, durationMs: 2000),
    (uri: _afterCut, startMs: 2000, durationMs: 3000),
  ],
  editCutBoundariesMs: [2000],
);

void main() {
  test('seeking at cache timeout defers the signal until eligible once', () {
    final guard = HlsAdBoundaryRecovery(
      mediaGeneration: 1,
      timeline: _timeline(),
    );
    final now = DateTime.utc(2026);
    bool stall(int seconds, bool eligible) => guard.observeCache(
      pausedForCache: true,
      positionMs: 2000,
      now: now.add(Duration(seconds: seconds)),
      canRecover: eligible,
    );
    expect(stall(0, true), isFalse);
    expect(stall(15, false), isFalse);
    expect(stall(16, true), isTrue);
    expect(stall(17, true), isFalse);
  });

  test(
    'near-tail reload releases fresh natural EOF after a manual landing',
    () {
      final recovery = HlsAdBoundaryRecovery(
        mediaGeneration: 1,
        timeline: EditedHlsTimeline(
          [
            (uri: _first, startMs: 0, durationMs: 4000),
            (uri: _afterCut, startMs: 4000, durationMs: 1000),
          ],
          editCutBoundariesMs: [4000],
        ),
      );
      recovery.beginSeek(targetMs: 4000, kind: HlsAdSeekKind.manual);
      recovery.observePosition(
        generation: 1,
        sequence: 1,
        positionMs: 4000,
        playing: false,
      );
      expect(recovery.reserveReload(targetMs: 4000), isTrue);
      recovery.fileStarted(2);
      recovery.fileLoaded(2);
      recovery.restarted(2);
      recovery.observePosition(
        generation: 2,
        sequence: 2,
        positionMs: 4000,
        playing: true,
      );
      expect(
        recovery.shouldSuppressNativeEnd(generation: 2, sequence: 2),
        isTrue,
      );
      recovery.observePosition(
        generation: 2,
        sequence: 3,
        positionMs: 5000,
        playing: false,
      );
      expect(
        recovery.shouldSuppressNativeEnd(generation: 2, sequence: 2),
        isTrue,
      );
      expect(
        recovery.shouldSuppressNativeEnd(generation: 2, sequence: 3),
        isFalse,
      );
    },
  );

  test('manual seek and automatic skip retain distinct intent', () {
    final recovery = HlsAdBoundaryRecovery(
      mediaGeneration: 4,
      timeline: _timeline(),
    );
    expect(
      recovery.beginSeek(targetMs: 2600, kind: HlsAdSeekKind.manual),
      isTrue,
    );
    expect(recovery.seekKind, HlsAdSeekKind.manual);
    expect(
      recovery.beginSeek(targetMs: 2800, kind: HlsAdSeekKind.automaticSkip),
      isTrue,
    );
    expect(recovery.seekKind, HlsAdSeekKind.automaticSkip);
  });

  test(
    'position reads issued before seek cannot trigger stale end or stall',
    () {
      final recovery = HlsAdBoundaryRecovery(
        mediaGeneration: 4,
        timeline: _timeline(),
      );
      final beforeSeek = recovery.nextPositionSampleSequence();
      expect(
        recovery.observePosition(
          generation: 4,
          sequence: beforeSeek,
          positionMs: 5000,
          playing: false,
        ),
        isTrue,
      );
      expect(
        recovery.beginSeek(targetMs: 2600, kind: HlsAdSeekKind.manual),
        isTrue,
      );
      expect(
        recovery.observePosition(
          generation: 4,
          sequence: beforeSeek,
          positionMs: 5000,
          playing: false,
        ),
        isFalse,
      );
      expect(
        recovery.shouldSuppressNativeEnd(generation: 4, sequence: beforeSeek),
        isTrue,
      );
      final afterSeek = recovery.nextPositionSampleSequence();
      expect(
        recovery.observePosition(
          generation: 4,
          sequence: afterSeek,
          positionMs: 2600,
          playing: true,
        ),
        isTrue,
      );
      expect(
        recovery.shouldSuppressNativeEnd(generation: 4, sequence: afterSeek),
        isTrue,
      );
    },
  );

  test('stale position samples cannot surface false EOF at an ad cut', () {
    final recovery = HlsAdBoundaryRecovery(
      mediaGeneration: 4,
      timeline: _timeline(),
    );
    expect(
      recovery.beginSeek(targetMs: 2600, kind: HlsAdSeekKind.manual),
      isTrue,
    );
    expect(
      recovery.observePosition(
        generation: 4,
        sequence: 10,
        positionMs: 2000,
        playing: false,
      ),
      isTrue,
    );
    expect(
      recovery.observePosition(
        generation: 4,
        sequence: 9,
        positionMs: 5000,
        playing: false,
      ),
      isFalse,
    );
    expect(
      recovery.shouldSuppressNativeEnd(generation: 4, sequence: 9),
      isTrue,
    );
    expect(
      recovery.shouldSuppressNativeEnd(generation: 3, sequence: 10),
      isTrue,
    );
  });

  test(
    'one reload per generation requires a fresh landing and forward progress',
    () {
      final recovery = HlsAdBoundaryRecovery(
        mediaGeneration: 7,
        timeline: _timeline(),
      );
      recovery.observePosition(
        generation: 7,
        sequence: 20,
        positionMs: 2000,
        playing: false,
      );
      expect(recovery.reserveReload(targetMs: 2600), isTrue);
      expect(recovery.reserveReload(targetMs: 2600), isFalse);
      expect(recovery.fileStarted(8), isTrue);
      expect(recovery.fileLoaded(8), isTrue);
      expect(recovery.restarted(8), isTrue);
      expect(
        recovery.observePosition(
          generation: 8,
          sequence: 20,
          positionMs: 2600,
          playing: true,
        ),
        isFalse,
      );
      expect(
        recovery.observePosition(
          generation: 8,
          sequence: 21,
          positionMs: 2600,
          playing: true,
        ),
        isTrue,
      );
      expect(recovery.phase, HlsAdRecoveryPhase.awaitingProgress);
      expect(
        recovery.observePosition(
          generation: 8,
          sequence: 22,
          positionMs: 2851,
          playing: true,
        ),
        isTrue,
      );
      expect(recovery.phase, HlsAdRecoveryPhase.ready);
      recovery.bindMedia(generation: 9, timeline: _timeline());
      expect(recovery.reserveReload(targetMs: 2600), isFalse);
      expect(
        recovery.observePosition(
          generation: 9,
          sequence: 30,
          positionMs: 2000,
          playing: false,
        ),
        isTrue,
      );
      expect(recovery.reserveReload(targetMs: 2600), isTrue);
    },
  );

  test(
    'cache timeout arms only near a cut and rearms after buffering clears',
    () {
      final recovery = HlsAdBoundaryRecovery(
        mediaGeneration: 2,
        timeline: _timeline(),
        cacheTimeout: const Duration(seconds: 15),
      );
      final now = DateTime.utc(2026);
      expect(
        recovery.observeCache(pausedForCache: true, positionMs: 2000, now: now),
        isFalse,
      );
      expect(
        recovery.observeCache(
          pausedForCache: true,
          positionMs: 2000,
          now: now.add(const Duration(seconds: 15)),
        ),
        isTrue,
      );
      expect(
        recovery.observeCache(
          pausedForCache: true,
          positionMs: 2000,
          now: now.add(const Duration(seconds: 16)),
        ),
        isFalse,
      );
      expect(
        recovery.observeCache(
          pausedForCache: false,
          positionMs: 2200,
          now: now.add(const Duration(seconds: 17)),
        ),
        isFalse,
      );
      expect(
        recovery.observeCache(
          pausedForCache: true,
          positionMs: 2000,
          now: now.add(const Duration(seconds: 18)),
        ),
        isFalse,
      );
      expect(
        recovery.observeCache(
          pausedForCache: true,
          positionMs: 2000,
          now: now.add(const Duration(seconds: 33)),
        ),
        isTrue,
      );
      expect(
        recovery.observeCache(
          pausedForCache: true,
          positionMs: 5000,
          now: now.add(const Duration(seconds: 50)),
        ),
        isFalse,
      );
    },
  );

  test('reload rejects stale positions and positions outside edit cuts', () {
    final recovery = HlsAdBoundaryRecovery(
      mediaGeneration: 2,
      timeline: _timeline(),
    );
    expect(recovery.reserveReload(targetMs: 2600), isFalse);
    expect(
      recovery.observePosition(
        generation: 2,
        sequence: 1,
        positionMs: 600,
        playing: false,
      ),
      isTrue,
    );
    expect(recovery.reserveReload(targetMs: 600), isFalse);
    expect(
      recovery.observePosition(
        generation: 2,
        sequence: 2,
        positionMs: 2000,
        playing: false,
      ),
      isTrue,
    );
    expect(recovery.isAtEditedAdBoundary(2000), isTrue);
    expect(recovery.reserveReload(targetMs: 2600), isTrue);
  });

  test('cache timeout never fires at natural EOF', () {
    final recovery = HlsAdBoundaryRecovery(
      mediaGeneration: 2,
      timeline: _timeline(),
    );
    final now = DateTime.utc(2026);
    expect(
      recovery.observeCache(pausedForCache: true, positionMs: 5000, now: now),
      isFalse,
    );
    expect(
      recovery.observeCache(
        pausedForCache: true,
        positionMs: 5000,
        now: now.add(const Duration(seconds: 60)),
      ),
      isFalse,
    );
  });

  test('near-EOF seek does not suppress a fresh natural end', () {
    final timeline = EditedHlsTimeline(
      [(uri: _first, startMs: 0, durationMs: 5000)],
      editCutBoundariesMs: [2000],
    );
    final recovery = HlsAdBoundaryRecovery(
      mediaGeneration: 3,
      timeline: timeline,
    );
    expect(
      recovery.beginSeek(targetMs: 4900, kind: HlsAdSeekKind.manual),
      isTrue,
    );
    final sequence = recovery.nextPositionSampleSequence();
    expect(
      recovery.observePosition(
        generation: 3,
        sequence: sequence,
        positionMs: 5000,
        playing: false,
      ),
      isTrue,
    );
    expect(
      recovery.shouldSuppressNativeEnd(generation: 3, sequence: sequence),
      isFalse,
    );
    expect(recovery.targetMs, isNull);
    expect(recovery.seekKind, isNull);
  });
}
