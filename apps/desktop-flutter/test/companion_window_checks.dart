import 'dart:io';

import 'package:webhtv_pc/core/audio_ai/srt_cues.dart';
import 'package:webhtv_pc/services/companion/playback.dart';

void check(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

SrtCue cue(int index, int start, int end, String text) =>
    SrtCue(index: index, startMs: start, endMs: end, text: text);

CompanionPlayback playback(
  List<SrtCue> cues, {
  int position = 5000,
  int delay = 0,
  bool playing = true,
  bool realtime = false,
}) => CompanionPlayback(
  title: 'Synthetic episode',
  positionMs: position,
  durationMs: 60000,
  isPlaying: playing,
  episodeIndex: 0,
  isTv: false,
  cues: cues,
  delayMs: delay,
  realtime: realtime,
);

void main() {
  final positiveDelay = playback(
    [cue(1, 1000, 3000, 'positive delay')],
    position: 3050,
    delay: 100,
  );
  check(
    positiveDelay.currentText == 'positive delay',
    'positive delay should retain a caption displayed at the corrected position',
  );
  check(
    positiveDelay.watchCues.single['start_ms'] == 1100 &&
        positiveDelay.watchCues.single['end_ms'] == 3050,
    'active corrected caption should be clipped at observation time',
  );
  check(
    positiveDelay.cues.isEmpty,
    'active captions must stay out of MCP cues',
  );

  final negativeDelay = playback(
    [cue(2, 1000, 3200, 'negative delay')],
    position: 3050,
    delay: -100,
  );
  check(
    negativeDelay.currentText == 'negative delay' &&
        negativeDelay.watchCues.single['end_ms'] == 3050,
    'negative delay must use the corrected interval and clip active end',
  );

  final justStarted = playback(
    [cue(3, 5000, 9000, 'just started')],
    position: 5000,
    playing: false,
  );
  check(
    justStarted.currentText == 'just started' &&
        justStarted.watchCues.single['start_ms'] == 5000 &&
        justStarted.watchCues.single['end_ms'] == 5000,
    'paused caption at its exact start must be observed as a zero-length row',
  );

  final justFinished = playback([
    cue(4, 1000, 5000, 'just finished'),
  ], position: 5000);
  check(
    justFinished.currentText.isEmpty &&
        justFinished.watchCues.single['end_ms'] == 5000,
    'exclusive end must not be current but finished line remains observable',
  );

  final overlap = playback([
    cue(5, 1000, 9000, 'first overlap'),
    cue(6, 2000, 8000, 'second overlap'),
    cue(7, 5001, 9000, 'future'),
  ], position: 5000);
  check(
    overlap.currentText == 'first overlap\nsecond overlap',
    'only currently visible overlapping captions should be joined in order',
  );
  check(
    overlap.watchCues.map((row) => row['text']).join('|') ==
        'first overlap|second overlap',
    'watch rows should follow current start order, not unplayed end time',
  );

  final invalid = playback([
    cue(8, 4000, 3000, 'reversed'),
    cue(9, 5001, 6000, 'future'),
    cue(10, -200000, -199000, 'overdue'),
    cue(11, 1000, 6000, 'https://private.invalid'),
    cue(12, 1000, 6000, '   '),
  ], position: 5000);
  check(
    invalid.hasTextTrack &&
        invalid.currentText.isEmpty &&
        invalid.watchCues.isEmpty &&
        invalid.cues.isEmpty,
    'track presence uses raw cues while invalid, future, old, or sensitive lines are filtered',
  );
  check(
    playback(
          [cue(500, 1, 2, 'diagnostic')],
          position: 5000,
          realtime: true,
        ).realtime &&
        !playback(const [], position: 5000).realtime,
    'realtime is a local diagnostic flag',
  );
  check(
    !playback(const [], position: 5000).hasTextTrack,
    'empty raw track must report no text track',
  );

  final capInput = <SrtCue>[
    for (var i = 0; i < 31; i++) cue(100 + i, 1000 + i, 4000 + i, 'ended$i'),
    cue(200, 3000, 9000, 'active one'),
    cue(201, 3500, 9500, 'active two'),
  ];
  final capped = playback(capInput, position: 5000);
  check(
    capped.watchCues.length == 30 &&
        capped.watchCues.any((row) => row['text'] == 'active one') &&
        capped.watchCues.any((row) => row['text'] == 'active two'),
    'watch window must cap at 30 and retain active rows ahead of history',
  );
  final manyActive = playback([
    for (var i = 0; i < 31; i++) cue(300 + i, 1000 + i, 9000, 'active$i'),
  ], position: 5000);
  check(
    manyActive.watchCues.length == 30 &&
        manyActive.watchCues.first['text'] == 'active1' &&
        manyActive.watchCues.last['text'] == 'active30' &&
        manyActive.currentText.split('\n').first == 'active1' &&
        manyActive.currentText.split('\n').last == 'active30',
    'more than thirty simultaneous captions keep the latest thirty by start order',
  );

  check(
    capped.cues.length == 30 &&
        capped.cues.first['text'] == 'ended1' &&
        capped.cues.last['text'] == 'ended30',
    'MCP keeps the latest 30 completed cues with its old semantics',
  );
  check(
    !capped.snapshot.containsKey('realtime') &&
        capped.snapshot['cues'] == capped.cues &&
        capped.cues.every(
          (row) => row.keys.toSet().containsAll({'start_ms', 'end_ms', 'text'}),
        ) &&
        capped.cues.every(
          (row) => row['end_ms'] is int && row['text'] is String,
        ),
    'MCP snapshot retains its old R2-compatible cue object format',
  );

  final nearWindow = playback([
    cue(300, -1, 0, 'zero duration source'),
    cue(301, -2, -1, 'too old'),
    cue(302, 120001, 120002, 'future'),
  ], position: 120000);
  check(
    nearWindow.watchCues.isEmpty && nearWindow.currentText.isEmpty,
    'old and future rows outside the observation window must not leak',
  );
  final lowerBound = playback([
    cue(303, 0, 1, 'boundary history'),
  ], position: 120000);
  check(
    lowerBound.watchCues.single['text'] == 'boundary history',
    'completed row at the exact 120-second lower bound remains eligible',
  );

  final forward = playback([
    cue(400, 1000, 10000, 'seek forward'),
  ], position: 9000);
  final backward = playback([
    cue(400, 1000, 10000, 'seek backward'),
  ], position: 500);
  check(
    forward.currentText == 'seek forward' &&
        backward.currentText.isEmpty &&
        backward.watchCues.isEmpty,
    'a backward seek must recompute the window without future text',
  );

  stdout.writeln('companion_window_checks: all checks passed');
}
