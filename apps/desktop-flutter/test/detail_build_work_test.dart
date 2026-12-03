import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';

import 'support/detail_test_seams.dart';

class _BuildParseState extends AppState with ExternalMetaOff {
  _BuildParseState({required super.paths, required super.log})
    : super(httpClient: MockClient((_) async => http.Response('', 404)));

  int buildPhaseLineParses = 0;

  @override
  List<VodPlayLine> playLinesOf(Vod vod) {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      buildPhaseLineParses++;
    }
    return super.playLinesOf(vod);
  }
}

void main() {
  testWidgets(
    'first detail build parses its playable lines once for no-line mode',
    (tester) async {
      final temp = await tester.runAsync(
        () => Directory.systemTemp.createTemp('detail-build-work-'),
      );
      final log = MemoryOnlyLogService();
      final state = _BuildParseState(
        paths: AppPaths.resolve(
          overrides: {
            'config': '${temp!.path}/config',
            'data': '${temp.path}/data',
            'cache': '${temp.path}/cache',
            'state': '${temp.path}/state',
          },
        ),
        log: log,
      );
      addTearDown(() async {
        state.dispose();
        await temp.delete(recursive: true);
      });
      await tester.runAsync(() => bootstrapWithoutExternalMeta(state));
      expect(
        await state.importConfig('''
      {"sites":[{"key":"fixture","name":"Fixture","type":1,"api":"http://fixture.invalid/vod"}]}
    '''),
        isTrue,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(
            state: state,
            vod: Vod(
              vodId: 'fixture-vod',
              vodName: 'Fixture movie',
              vodPlayFrom: 'fixture-line',
              vodPlayUrl: r'Episode 1$http://fixture.invalid/episode',
            ),
          ),
        ),
      );
      expect(
        state.buildPhaseLineParses,
        1,
        reason: 'the current _buildDetail already computed lines; no-line eligibility must reuse them',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
