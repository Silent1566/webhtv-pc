import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/app_error.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/toast.dart';

import 'support/detail_test_seams.dart';

class _ExplicitTargetState extends AppState with ExternalMetaOff {
  _ExplicitTargetState({required super.paths, required super.log});

  Vod? responseVod;
  final playedTargets = <String>[];

  @override
  Site get selectedSite => Site(
    key: 'explicit-target-site',
    name: 'Explicit target',
    type: 1,
    api: 'https://example.invalid/api',
  );

  @override
  SiteResult get detailResult => SiteResult(list: [?responseVod]);

  @override
  String get detailRequestVodId => 'explicit-target-vod';

  @override
  LoadPhase get detailPhase => LoadPhase.ready;

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) async {}

  @override
  Future<PlaybackDecision?> resolvePlayback({
    required String episodeTarget,
    String? flag,
    String? vodId,
    int? qualityIndex,
    bool Function()? isCurrent,
    Site? siteOverride,
    String? preferredParseName,
    SiteService? serviceOverride,
  }) async {
    playedTargets.add(episodeTarget);
    throw AppError(AppErrorKind.siteCancelled, 'fixture resolver failed');
  }
}

void main() {
  late Directory directory;
  late _ExplicitTargetState state;
  late Vod clickedVod;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'detail-explicit-target-',
    );
    state = _ExplicitTargetState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${directory.path}/config',
          'data': '${directory.path}/data',
          'cache': '${directory.path}/cache',
          'state': '${directory.path}/state',
        },
      ),
      log: MemoryOnlyLogService(),
    );
    await state.bootstrap();
    clickedVod = Vod(
      vodId: 'explicit-target-vod',
      vodName: 'Explicit target series',
      vodPlayFrom: 'one',
      vodPlayUrl: r'第1集$u1#第2集$u2',
      vodPlayId: 'u2',
    );
    state.responseVod = Vod(
      vodId: clickedVod.vodId,
      vodName: clickedVod.vodName,
      vodPlayFrom: clickedVod.vodPlayFrom,
      vodPlayUrl: clickedVod.vodPlayUrl,
      vodPlayId: 'u1',
    );
  });

  tearDown(() async {
    dismissAllToasts();
    state.dispose();
    await directory.delete(recursive: true);
  });

  Future<void> pumpDetail(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(state: state, vod: clickedVod),
      ),
    );
    for (var index = 0; index < 6; index++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpResolverCompletion(WidgetTester tester) async {
    for (var index = 0; index < 5; index++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('clicked explicit target wins stale detail response target', (
    tester,
  ) async {
    await pumpDetail(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('detail-hero-play')),
        matching: find.textContaining('第2集'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('detail-hero-play')));
    await pumpResolverCompletion(tester);
    expect(state.playedTargets, ['u2']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'failed explicit playback keeps target for retry instead of history',
    (tester) async {
      state.recordProgress(
        vod: clickedVod,
        flag: 'one',
        episodeName: '第1集',
        episodeId: 'u1',
        position: const Duration(seconds: 35),
        duration: const Duration(minutes: 5),
        siteKey: 'explicit-target-site',
        sourceKey: state.activeSourceKey,
      );
      await pumpDetail(tester);
      final button = find.byKey(const ValueKey('detail-hero-play'));
      await tester.tap(button);
      await pumpResolverCompletion(tester);
      await tester.tap(button);
      await pumpResolverCompletion(tester);
      expect(state.playedTargets, ['u2', 'u2']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
