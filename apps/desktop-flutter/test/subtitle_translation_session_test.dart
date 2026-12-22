import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/audio_ai/srt_cues.dart';
import 'package:webhtv_pc/core/subtitle.dart' show maxSubtitleBytes;
import 'package:webhtv_pc/core/subtitle_translation.dart';
import 'package:webhtv_pc/services/subtitle_translation_service.dart';
import 'package:webhtv_pc/ui/subtitle_translation.dart';

const config = SubtitleTranslationServiceConfig(
  id: 'local',
  name: 'Local',
  protocol: SubtitleTranslationProtocol.custom,
  endpoint: 'http://127.0.0.1:9',
);
const doc = SrtDocument(
  source: 'fixture',
  cues: [
    SrtCue(index: 1, startMs: 0, endMs: 1000, text: 'first'),
    SrtCue(index: 2, startMs: 2000, endMs: 3000, text: 'second'),
    SrtCue(index: 3, startMs: 4000, endMs: 5000, text: 'first'),
  ],
);

void main() {
  test(
    'export rejects unrelated filenames and refuses implicit overwrite',
    () async {
      final session = SubtitleTranslationSession(
        service: SubtitleTranslationService(
          translateBatch: ({
            required service,
            required cues,
            required targetLanguage,
            required cancellation,
          }) async => {for (final cue in cues) cue.index: 'translated'},
          minRequestInterval: Duration.zero,
        ),
      );
      addTearDown(session.dispose);
      await session.translateTrack(
        document: doc,
        service: config,
        targetLanguage: 'en',
        isCurrent: () => true,
      );
      final root = Directory.systemTemp.createTempSync(
        'webhtv-subtranslate-name-test',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final unrelated = File('${root.path}/unrelated.srt')
        ..writeAsStringSync('keep');
      final target = File('${root.path}/subtitle-translated.srt')
        ..writeAsStringSync('keep target');
      for (final output in [unrelated, target]) {
        await expectLater(
          session.export(
            document: doc,
            path: output.path,
            format: 'srt',
            renderTranslated: doc.withTranslations,
            isCurrent: () => true,
          ),
          throwsA(isA<SubtitleTranslationException>()),
        );
      }
      expect(unrelated.readAsStringSync(), 'keep');
      expect(target.readAsStringSync(), 'keep target');
      expect(root.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
    },
  );

  test('position updates alone never start translation', () async {
    var calls = 0;
    final service = SubtitleTranslationService(
      translateBatch:
          ({
            required service,
            required cues,
            required targetLanguage,
            required cancellation,
          }) async {
            calls++;
            return {1: '译文'};
          },
      minRequestInterval: Duration.zero,
    );
    final session = SubtitleTranslationSession(service: service);
    addTearDown(session.dispose);
    session.updatePosition(0);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 0);
    expect(session.caption.value, '');
  });

  test('realtime caption clears gaps and reuses matching text cache', () async {
    var calls = 0;
    final session = SubtitleTranslationSession(
      service: SubtitleTranslationService(
        translateBatch:
            ({
              required service,
              required cues,
              required targetLanguage,
              required cancellation,
            }) async {
              calls++;
              return {cues.single.index: 'translated ${cues.single.text}'};
            },
        minRequestInterval: Duration.zero,
      ),
    );
    addTearDown(session.dispose);
    session.startRealtime(
      document: doc,
      service: config,
      targetLanguage: 'en',
      isCurrent: () => true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.caption.value, 'translated first');
    session.updatePosition(1000);
    expect(session.caption.value, '');
    session.updatePosition(2100);
    await Future<void>.delayed(Duration.zero);
    expect(session.caption.value, 'translated second');
    session.updatePosition(4100);
    await Future<void>.delayed(Duration.zero);
    expect(session.caption.value, 'translated first');
    expect(calls, 2);
  });

  test(
    'seek cancellation rejects the old sentence even when it finishes late',
    () async {
      final old = Completer<Map<int, String>>();
      final tokens = <SubtitleTranslationCancellation>[];
      final session = SubtitleTranslationSession(
        service: SubtitleTranslationService(
          translateBatch:
              ({
                required service,
                required cues,
                required targetLanguage,
                required cancellation,
              }) {
                tokens.add(cancellation);
                return cues.single.index == 1
                    ? old.future
                    : Future.value({2: 'new sentence'});
              },
          minRequestInterval: Duration.zero,
        ),
      );
      addTearDown(session.dispose);
      session.startRealtime(
        document: doc,
        service: config,
        targetLanguage: 'en',
        isCurrent: () => true,
      );
      await Future<void>.delayed(Duration.zero);
      session.updatePosition(2100);
      await Future<void>.delayed(Duration.zero);
      expect(tokens.first.isCancelled, isTrue);
      old.complete({1: 'stale sentence'});
      await Future<void>.delayed(Duration.zero);
      expect(session.caption.value, 'new sentence');
    },
  );

  test(
    'track expiry and dispose cancel outstanding work and clear caption',
    () async {
      var current = true;
      final pending = Completer<Map<int, String>>();
      SubtitleTranslationCancellation? token;
      final session = SubtitleTranslationSession(
        service: SubtitleTranslationService(
          translateBatch:
              ({
                required service,
                required cues,
                required targetLanguage,
                required cancellation,
              }) {
                token = cancellation;
                return pending.future;
              },
          minRequestInterval: Duration.zero,
        ),
      );
      session.startRealtime(
        document: doc,
        service: config,
        targetLanguage: 'en',
        isCurrent: () => current,
      );
      await Future<void>.delayed(Duration.zero);
      current = false;
      session.updatePosition(10);
      expect(token!.isCancelled, isTrue);
      expect(session.running, isFalse);
      session.dispose();
      pending.complete({1: 'late'});
      await Future<void>.delayed(Duration.zero);
    },
  );

  test(
    'whole-track result is discarded after stop and never applied late',
    () async {
      final pending = Completer<Map<int, String>>();
      final session = SubtitleTranslationSession(
        service: SubtitleTranslationService(
          translateBatch: ({
            required service,
            required cues,
            required targetLanguage,
            required cancellation,
          }) => pending.future,
          minRequestInterval: Duration.zero,
        ),
      );
      addTearDown(session.dispose);
      final run = session.translateTrack(
        document: doc,
        service: config,
        targetLanguage: 'en',
        isCurrent: () => true,
      );
      await Future<void>.delayed(Duration.zero);
      session.stop();
      pending.complete({1: 'one', 2: 'two', 3: 'three'});
      await run;
      expect(session.translations, isNull);
      expect(session.phase, SubtitleTranslationPhase.idle);
    },
  );

  test('apply and export reject a result after its document expires', () async {
    var current = true;
    final session = SubtitleTranslationSession(
      service: SubtitleTranslationService(
        translateBatch: ({
          required service,
          required cues,
          required targetLanguage,
          required cancellation,
        }) async => {for (final cue in cues) cue.index: 'translated'},
        minRequestInterval: Duration.zero,
      ),
    );
    addTearDown(session.dispose);
    await session.translateTrack(
      document: doc,
      service: config,
      targetLanguage: 'en',
      isCurrent: () => current,
    );
    current = false;
    var applied = false;
    await expectLater(
      session.apply(
        document: doc,
        format: 'srt',
        renderTranslated: doc.withTranslations,
        isCurrent: () => current,
        onApply: (_, _) async {
          applied = true;
        },
      ),
      throwsA(isA<SubtitleTranslationException>()),
    );
    expect(applied, isFalse);
    final root = Directory.systemTemp.createTempSync(
      'webhtv-subtranslate-export-test',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final output = File('${root.path}/translated.srt');
    await expectLater(
      session.export(
        document: doc,
        path: output.path,
        format: 'srt',
        renderTranslated: doc.withTranslations,
        isCurrent: () => current,
      ),
      throwsA(isA<SubtitleTranslationException>()),
    );
    expect(output.existsSync(), isFalse);
  });

  test('apply rejects output larger than desktop subtitle limit', () async {
    final session = SubtitleTranslationSession(
      service: SubtitleTranslationService(
        translateBatch: ({
          required service,
          required cues,
          required targetLanguage,
          required cancellation,
        }) async => {for (final cue in cues) cue.index: 'translated'},
        minRequestInterval: Duration.zero,
      ),
    );
    addTearDown(session.dispose);
    await session.translateTrack(
      document: doc,
      service: config,
      targetLanguage: 'en',
      isCurrent: () => true,
    );
    var applied = false;
    String tooLarge(Map<int, String> _) => 'x' * (maxSubtitleBytes + 1);
    await expectLater(
      session.apply(
        document: doc,
        format: 'srt',
        renderTranslated: tooLarge,
        isCurrent: () => true,
        onApply: (_, _) async {
          applied = true;
        },
      ),
      throwsA(isA<SubtitleTranslationException>()),
    );
    expect(applied, isFalse);
  });

  test('successful apply may switch tracks and stop the old session', () async {
    var current = true;
    final session = SubtitleTranslationSession(
      service: SubtitleTranslationService(
        translateBatch: ({
          required service,
          required cues,
          required targetLanguage,
          required cancellation,
        }) async => {for (final cue in cues) cue.index: 'translated'},
        minRequestInterval: Duration.zero,
      ),
    );
    addTearDown(session.dispose);
    await session.translateTrack(
      document: doc,
      service: config,
      targetLanguage: 'en',
      isCurrent: () => current,
    );
    var applied = false;
    await session.apply(
      document: doc,
      format: 'srt',
      renderTranslated: doc.withTranslations,
      isCurrent: () => current,
      onApply: (text, format) async {
        expect(text, contains('translated'));
        expect(format, 'srt');
        applied = true;
        current = false;
        session.stop();
      },
    );
    expect(applied, isTrue);
    expect(session.phase, SubtitleTranslationPhase.idle);
  });

  test(
    'export preserves requested format and never overwrites on stale rendering',
    () async {
      var current = true;
      final session = SubtitleTranslationSession(
        service: SubtitleTranslationService(
          translateBatch: ({
            required service,
            required cues,
            required targetLanguage,
            required cancellation,
          }) async => {for (final cue in cues) cue.index: 'translated'},
          minRequestInterval: Duration.zero,
        ),
      );
      addTearDown(session.dispose);
      await session.translateTrack(
        document: doc,
        service: config,
        targetLanguage: 'en',
        isCurrent: () => current,
      );
      final root = Directory.systemTemp.createTempSync(
        'webhtv-subtranslate-format-test',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final output = File('${root.path}/subtitle-translated.ass')
        ..writeAsStringSync('original target');
      await session.export(
        document: doc,
        path: output.path,
        format: 'ass',
        renderTranslated: (_) => '[Script Info]\n; translated fixture',
        isCurrent: () => current,
        overwrite: true,
      );
      expect(output.readAsStringSync(), '[Script Info]\n; translated fixture');
      await expectLater(
        session.export(
          document: doc,
          path: output.path,
          format: 'ass',
          renderTranslated: (_) {
            current = false;
            return 'stale';
          },
          isCurrent: () => current,
        ),
        throwsA(isA<SubtitleTranslationException>()),
      );
      expect(output.readAsStringSync(), '[Script Info]\n; translated fixture');
    },
  );
}
