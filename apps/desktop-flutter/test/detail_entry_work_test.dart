import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/detail_entry_trace.dart';
import 'package:webhtv_pc/services/external_meta_service.dart';
import 'package:webhtv_pc/ui/detail_entry_layout_probe.dart';
import 'package:webhtv_pc/ui/detail_metadata_projection.dart';

import 'support/detail_test_seams.dart';

void main() {
  test('first-frame work records scoped spans once without changing action results', () {
    var elapsed = Duration.zero;
    final log = MemoryOnlyLogService();
    final trace = DetailEntryTrace(log: log, elapsed: () => elapsed, workDiagnostics: true);
    trace.beginFrames(10);
    trace.firstBuild(frameNumber: 10);
    final value = trace.measureFirstBuild(DetailEntryWork.pagePrepare, () {
      elapsed += const Duration(microseconds: 200);
      trace.measureFirstBuild(DetailEntryWork.externalPrepare, () {
        elapsed += const Duration(microseconds: 300);
      }, frameNumber: 10, phase: SchedulerPhase.persistentCallbacks);
      return 7;
    }, frameNumber: 10, phase: SchedulerPhase.persistentCallbacks);
    expect(value, 7);
    trace.measureFirstBuild(DetailEntryWork.detailLayout, () {
      elapsed += const Duration(microseconds: 700);
    }, frameNumber: 10, phase: SchedulerPhase.persistentCallbacks);
    trace.measureFirstBuild(DetailEntryWork.pagePrepare, () {
      elapsed += const Duration(seconds: 1);
    }, frameNumber: 11, phase: SchedulerPhase.persistentCallbacks);
    trace.finish('test');
    final summary = log.entries.last.message;
    expect(summary, contains('pagePrepareUs=500'));
    expect(summary, contains('externalPrepareUs=300'));
    expect(summary, contains('detailLayoutUs=700'));
    expect(summary, contains('historyReadUs=none'));
    expect(summary, contains('workAccounting=inclusive_scopes'));
    expect(trace.finished, isTrue);
  });

  test('disabled, unobserved and finished traces execute actions without collecting work', () {
    var elapsed = Duration.zero;
    final log = MemoryOnlyLogService();
    final trace = DetailEntryTrace(log: log, elapsed: () => elapsed, workDiagnostics: false);
    trace.firstBuild(frameNumber: 20);
    expect(trace.measureFirstBuild(DetailEntryWork.pagePrepare, () {
      elapsed += const Duration(milliseconds: 2);
      return true;
    }, frameNumber: 20, phase: SchedulerPhase.persistentCallbacks), isTrue);
    trace.finish('test');
    expect(log.entries.last.message, isNot(contains('pagePrepareUs=')));
    expect(trace.measureFirstBuild(DetailEntryWork.pagePrepare, () => 9, frameNumber: 20, phase: SchedulerPhase.persistentCallbacks), 9);
  });

  test('idle calls with the last first-frame ID are excluded from rendered work', () {
    var elapsed = Duration.zero;
    final log = MemoryOnlyLogService();
    final trace = DetailEntryTrace(log: log, elapsed: () => elapsed, workDiagnostics: true);
    trace.firstBuild(frameNumber: 12);
    var calls = 0;
    trace.measureFirstBuild(DetailEntryWork.historyRead, () {
      calls++;
      elapsed += const Duration(milliseconds: 200);
    }, frameNumber: 12, phase: SchedulerPhase.idle);
    trace.measureFirstBuild(DetailEntryWork.favoriteRead, () {
      calls++;
      elapsed += const Duration(milliseconds: 300);
    }, frameNumber: 12, phase: SchedulerPhase.postFrameCallbacks);
    trace.finish('test');
    expect(calls, 2);
    expect(log.entries.last.message, contains('historyReadUs=none'));
    expect(log.entries.last.message, contains('favoriteReadUs=none'));
  });

  test('nullable scoped results execute the measured action only once', () {
    final trace = DetailEntryTrace(log: MemoryOnlyLogService(), workDiagnostics: true);
    trace.firstBuild(frameNumber: 12);
    var calls = 0;
    expect(trace.measureFirstBuild<Object?>(DetailEntryWork.historyRead, () {
      calls++;
      return null;
    }, frameNumber: 12, phase: SchedulerPhase.persistentCallbacks), isNull);
    expect(calls, 1);
    trace.finish('test');
  });

  test('scoped action errors still record time and propagate unchanged', () {
    var elapsed = Duration.zero;
    final log = MemoryOnlyLogService();
    final trace = DetailEntryTrace(log: log, elapsed: () => elapsed, workDiagnostics: true);
    trace.firstBuild(frameNumber: 30);
    expect(() => trace.measureFirstBuild(DetailEntryWork.favoriteRead, () {
      elapsed += const Duration(microseconds: 17);
      throw StateError('fixture error');
    }, frameNumber: 30, phase: SchedulerPhase.persistentCallbacks), throwsStateError);
    trace.finish('test');
    expect(log.entries.last.message, contains('favoriteReadUs=17'));
  });

  test('policy difference indices compare captured values without exposing raw strings', () {
    final snapshot = DetailValueSnapshot(['private source', [1, 2], 45]);
    expect(snapshot.changedListIndices(['private source', [1, 2], 45]), isEmpty);
    expect(snapshot.changedListIndices(['changed source', [1, 2], 45]), [0]);
    expect(snapshot.changedListIndices(['private source', [1.0, 2], 55]), [1, 2]);
    expect(snapshot.changedListIndices(['short']), isNull);
  });

  test('shared service generation diagnostics are bounded and absent when disabled', () {
    final messages = <String>[];
    final service = ExternalMetaService(log: messages.add);
    for (var i = 0; i < 100; i++) {
      service.clearCache(preserveComments: i.isEven);
    }
    service.close();
    expect(messages, hasLength(detailWorkDiagnostics ? 24 : 0));
    if (detailWorkDiagnostics) {
      expect(messages, everyElement(contains('[detail-meta-service-audit] event=clear')));
      expect(messages, everyElement(isNot(contains('http'))));
      expect(messages.first, contains('generation=0 nextGeneration=1'));
      expect(messages.last, contains('generation=23 nextGeneration=24'));
    }
  });

  testWidgets('entry layout probe preserves child size and hit testing', (tester) async {
    final log = MemoryOnlyLogService();
    final trace = DetailEntryTrace(log: log, workDiagnostics: true);
    addTearDown(() => trace.finish('test_cleanup'));
    var clicks = 0;
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(home: Center(child: DetailEntryLayoutProbe(
      trace: trace, child: SizedBox(width: 160, height: 90, child: GestureDetector(
        key: key, behavior: HitTestBehavior.opaque, onTap: () => clicks++, child: const Text('fixture'),
      )),
    ))));
    expect(tester.getSize(find.byKey(key)), const Size(160, 90));
    await tester.tap(find.byKey(key));
    expect(clicks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    trace.finish('test');
    expect(tester.takeException(), isNull);
  });
}
