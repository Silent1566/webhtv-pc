import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/core/source_key.dart';
import 'package:webhtv_pc/core/spider_account.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/detail_entry_trace.dart';
import 'package:webhtv_pc/services/site_service.dart';
import 'package:webhtv_pc/services/spider_account_store.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';
import 'package:webhtv_pc/state/playback_source_context.dart';
import 'package:webhtv_pc/ui/browse_pages.dart';
import 'package:webhtv_pc/ui/folder_browser_page.dart';
import 'package:webhtv_pc/ui/history_cross_source.dart';
import 'package:webhtv_pc/ui/history_entry_detail.dart';
import 'package:webhtv_pc/ui/spider_account_page.dart';

import 'support/detail_test_seams.dart';

class _MemoryAccounts extends Fake implements SpiderAccountStore {
  @override
  Future<String?> read(SpiderAccountProvider provider) async => null;
}

class _EntryState extends AppState with ExternalMetaOff {
  _EntryState({
    required super.paths,
    required super.log,
    required http.Client client,
  }) : super(httpClient: client, warmAutoRoutes: false);

  final _accounts = _MemoryAccounts();
  @override
  SpiderAccountStore get spiderAccounts => _accounts;

  final lookups = <String>[];
  final detailLoads = <Future<void>>[];
  int completedDetailLoads = 0;
  bool entryStartedBeforeLookup = false;
  Duration lookupDelay = Duration.zero;
  Completer<void>? selection;
  int selections = 0;
  VoidCallback? lookupHook;

  @override
  PlaybackSourceContext? playbackContextFor(String sourceKey) {
    lookups.add(sourceKey);
    entryStartedBeforeLookup = log.entries.any(
      (entry) =>
          entry.scope == 'detail-entry-perf' &&
          entry.message.contains('stage=lookup_start '),
    );
    if (lookupDelay != Duration.zero) sleep(lookupDelay);
    lookupHook?.call();
    return super.playbackContextFor(sourceKey);
  }

  @override
  Future<void> selectSite(Site site) async {
    selections++;
    await super.selectSite(site);
    await selection?.future;
  }

  @override
  Future<void> loadDetail(
    Vod vod, {
    SiteService? serviceOverride,
    Site? siteOverride,
  }) {
    final pending = super
        .loadDetail(
          vod,
          serviceOverride: serviceOverride,
          siteOverride: siteOverride,
        )
        .whenComplete(() => completedDetailLoads++);
    detailLoads.add(pending);
    return pending;
  }

  @override
  Future<void> loadHome(Site site) async {}
}

class _Fixture {
  _Fixture(
    this.dir,
    this.state,
    this.log,
    this.otherSource,
    this.response,
    this.detailPaths,
  );

  final Directory dir;
  final _EntryState state;
  final MemoryOnlyLogService log;
  final String otherSource;
  final Completer<http.Response> response;
  final List<String> detailPaths;

  static Future<_Fixture> create(
    Completer<http.Response> response, {
    bool configured = true,
  }) async {
    final dir = await Directory.systemTemp.createTemp('webhtv-entry-fixture-');
    final log = MemoryOnlyLogService();
    final paths = <String>[];
    final state = _EntryState(
      paths: AppPaths.resolve(
        overrides: {
          'config': '${dir.path}/config',
          'data': '${dir.path}/data',
          'cache': '${dir.path}/cache',
          'state': '${dir.path}/state',
        },
      ),
      log: log,
      client: MockClient((request) async {
        if (!configured) {
          throw StateError('special-route fixture must not request HTTP');
        }
        if (request.url.queryParameters.containsKey('ids')) {
          paths.add(request.url.path);
          return response.future;
        }
        return http.Response('{"class":[],"list":[]}', 200);
      }),
    );
    await state.bootstrap();
    Map<String, Object?> config(String path) => {
      'sites': [
        {
          'key': 'shared',
          'name': 'Fixture',
          'type': 1,
          'api': 'http://fixture.invalid/$path',
        },
      ],
    };
    const origin = 'http://fixture.invalid/other.json';
    final otherSource = LocalSourceKey.of(origin);
    if (configured) {
      if (!await state.importConfig(jsonEncode(config('active')))) {
        throw StateError('fixture configuration was rejected');
      }
      state.database!.saveConfig(
        name: 'Other fixture',
        origin: origin,
        sourceKey: otherSource,
        json: config('other'),
        makeActive: false,
      );
    }
    state.lookups.clear();
    return _Fixture(dir, state, log, otherSource, response, paths);
  }

  PlaybackHistory history({String? source, String site = 'shared'}) =>
      PlaybackHistory(
        id: 71,
        siteKey: site,
        sourceKey: source ?? otherSource,
        vodId: 'fixture-vod',
        vodName: 'Saved fixture',
        flag: 'saved-line',
        episodeName: 'Saved episode',
        episodeId: 'http://fixture.invalid/saved-episode',
        positionMs: 42000,
        durationMs: 90000,
        updatedAt: 1,
      );

  Iterable<String> get entries => log.entries
      .where((entry) => entry.scope == 'detail-entry-perf')
      .map((entry) => entry.message);

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    if (!response.isCompleted) {
      response.complete(http.Response('{"list":[]}', 200));
    }
    await tester.pump();
    expect(
      state.completedDetailLoads,
      state.detailLoads.length,
      reason: 'the controlled response must drain every real loadDetail future before teardown',
    );
    await tester.pump();
  }

  Future<void> dispose() async {
    if (!response.isCompleted) {
      response.complete(http.Response('{"list":[]}', 200));
    }
    state.dispose();
    await dir.delete(recursive: true);
  }
}

Future<_Fixture> _fixture(WidgetTester tester, {bool configured = true}) async {
  final response = Completer<http.Response>();
  final fixture = (await tester.runAsync(
    () => _Fixture.create(response, configured: configured),
  ))!;
  addTearDown(fixture.dispose);
  return fixture;
}

Future<void> _mount(
  WidgetTester tester,
  _Fixture fixture,
  PlaybackHistory item, {
  bool direct = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(
              direct
                  ? openHistoryFromOtherSource(
                      context,
                      fixture.state,
                      item,
                      wantsPlayOverride: false,
                    )
                  : openHistoryDetail(context, fixture.state, item),
            ),
            child: const Text('Open saved detail'),
          ),
        ),
      ),
    ),
  );
}

int _field(String message, String field) =>
    int.parse(RegExp('$field=([0-9]+)').firstMatch(message)!.group(1)!);

void main() {
  testWidgets(
    'actual shared history detail action resolves the clicked cross-source context once',
    (tester) async {
      final fixture = await _fixture(tester);
      final activeSource = fixture.state.activeSourceKey;
      final activeSite = fixture.state.selectedSite;
      final item = fixture.history();
      await _mount(tester, fixture, item);
      await tester.tap(find.text('Open saved detail'));
      await tester.pump();
      await tester.pump();

      expect(
        fixture.state.lookups,
        [fixture.otherSource],
        reason: 'one lookup per actual detail action, not preparation plus route lookup',
      );
      final page = tester.widget<DetailPage>(find.byType(DetailPage));
      expect(page.sourceContext!.sourceKey, fixture.otherSource);
      expect(page.sourceSiteKey, 'shared');
      expect(page.historyFlag, 'saved-line');
      expect(page.historyEpisodeId, 'http://fixture.invalid/saved-episode');
      expect(page.resumeSeed!.positionMs, 42000);
      expect(fixture.state.activeSourceKey, activeSource);
      expect(fixture.state.selectedSite, same(activeSite));
      expect(fixture.state.selections, 0);
      await tester.pump();
      expect(fixture.detailPaths, ['/other']);
      await fixture.unmount(tester);
    },
  );

  testWidgets(
    'entry starts before a blocking lookup and links the first shell to the later detail run',
    (tester) async {
      final fixture = await _fixture(tester);
      fixture.state.lookupDelay = const Duration(milliseconds: 40);
      await _mount(tester, fixture, fixture.history());
      await tester.tap(find.text('Open saved detail'));
      await tester.pump();
      await tester.pump();

      expect(fixture.state.entryStartedBeforeLookup, isTrue);
      final lookup = fixture.entries.singleWhere(
        (message) => message.contains('stage=lookup_end '),
      );
      expect(_field(lookup, 'lookupMs'), greaterThanOrEqualTo(40));
      expect(
        fixture.entries.where(
          (message) => message.contains('stage=first_build '),
        ),
        hasLength(1),
      );
      expect(
        fixture.entries.where(
          (message) => message.contains('stage=first_shell '),
        ),
        hasLength(1),
      );
      final run = fixture.state.detailLoadTrace!.runId;
      expect(fixture.entries, contains(contains('stage=detail_run run=$run')));
      expect(fixture.state.detailPhase, LoadPhase.loading);
      await tester.pump(
        DetailEntryTrace.frameDrainDeadline + const Duration(milliseconds: 100),
      );
      final summary = fixture.entries.singleWhere(
        (message) => message.contains('stage=summary '),
      );
      expect(summary, contains('run=$run '));
      expect(summary, contains('routeToFirstShellMs='));
      expect(summary, contains('clickToFirstBuildMs='));
      expect(summary, contains('loopStatus='));
      expect(summary, contains('timingStatus=unavailable'));
      expect(
        fixture.log.entries.where((entry) => entry.scope == 'detail-perf'),
        isNotEmpty,
      );
      await fixture.unmount(tester);
      expect(
        fixture.entries.where((message) => message.contains('stage=summary ')),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'direct history cross-source detail entry also resolves only once per fresh action',
    (tester) async {
      final fixture = await _fixture(tester);
      await _mount(tester, fixture, fixture.history(), direct: true);
      final entryIds = <int>{};
      final runIds = <int>{};
      for (var action = 1; action <= 2; action++) {
        await tester.tap(find.text('Open saved detail'));
        await tester.pump();
        await tester.pump();
        expect(fixture.state.lookups, List.filled(action, fixture.otherSource));
        final page = tester.widget<DetailPage>(find.byType(DetailPage));
        final entryId = page.entryTrace!.entryId;
        final runId = fixture.state.detailLoadTrace!.runId;
        expect(entryIds.add(entryId), isTrue);
        expect(runIds.add(runId), isTrue);
        final links = fixture.entries.where(
          (message) =>
              message.startsWith('entry=$entryId ') &&
              message.contains('stage=detail_run '),
        );
        expect(links, hasLength(1));
        expect(links.single, contains('run=$runId '));
        Navigator.of(tester.element(find.byType(DetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final summaries = fixture.entries.where(
          (message) =>
              message.startsWith('entry=$entryId ') &&
              message.contains('stage=summary '),
        );
        expect(summaries, hasLength(1));
        expect(summaries.single, contains('run=$runId '));
      }
      expect(
        fixture.entries.where((message) => message.contains('stage=click ')),
        hasLength(2),
      );
      await fixture.unmount(tester);
    },
  );

  testWidgets(
    'current-source selection remains awaited and cancellation never invents a shell or run',
    (tester) async {
      final fixture = await _fixture(tester);
      fixture.state.selection = Completer<void>();
      await _mount(
        tester,
        fixture,
        fixture.history(source: fixture.state.activeSourceKey),
      );
      await tester.tap(find.text('Open saved detail'));
      await tester.pump();
      expect(fixture.state.selections, 1);
      expect(find.byType(DetailPage), findsNothing);
      await fixture.unmount(tester);
      fixture.state.selection!.complete();
      await tester.pump();
      expect(find.byType(DetailPage), findsNothing);
      expect(fixture.state.lookups, isEmpty);
      final summary = fixture.entries.singleWhere(
        (message) => message.contains('stage=summary '),
      );
      expect(summary, contains('run=none '));
      expect(summary, contains('routeToFirstShellMs=none'));
      expect(summary, contains('timingStatus=unavailable'));
    },
  );

  testWidgets(
    'missing original and active source opens an honest synthetic shell',
    (tester) async {
      final fixture = await _fixture(tester);
      await tester.runAsync(
        () => fixture.state.deleteConfigRecord(fixture.state.activeRecord!.id),
      );
      await _mount(
        tester,
        fixture,
        fixture.history(source: 'deleted-fixture', site: 'missing'),
      );
      await tester.tap(find.text('Open saved detail'));
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<DetailPage>(find.byType(DetailPage)).vod.vodId,
        isEmpty,
      );
      expect(fixture.state.lookups, ['deleted-fixture']);
      await tester.pump(
        DetailEntryTrace.frameDrainDeadline + const Duration(milliseconds: 100),
      );
      final summary = fixture.entries.singleWhere(
        (message) => message.contains('stage=summary '),
      );
      expect(summary, contains('kind=synthetic'));
      expect(summary, contains('timingStatus=unavailable'));
      expect(summary, contains('run=${fixture.state.detailLoadTrace!.runId} '));
      await fixture.unmount(tester);
    },
  );
  testWidgets(
    'cross-source lookup rechecks the origin route before pushing detail',
    (tester) async {
      final fixture = await _fixture(tester);
      await _mount(tester, fixture, fixture.history());
      final origin = tester.element(find.text('Open saved detail'));
      fixture.state.lookupHook = () => Navigator.of(origin).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other route')),
        ),
      );
      await tester.tap(find.text('Open saved detail'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Other route'), findsOneWidget);
      expect(find.byType(DetailPage), findsNothing);
      expect(fixture.state.lookups, [fixture.otherSource]);
      final summary = fixture.entries.singleWhere(
        (message) => message.contains('stage=summary '),
      );
      expect(summary, contains('run=none '));
      expect(summary, contains('routeToFirstShellMs=none'));
      await fixture.unmount(tester);
    },
  );
  for (final kind in ['account', 'folder']) {
    testWidgets('actual $kind shell does not borrow the previous detail run', (
      tester,
    ) async {
      final fixture = await _fixture(tester, configured: false);
      final oldLoad = fixture.state.loadDetail(
        Vod(vodId: '', vodName: 'Previous synthetic fixture'),
      );
      await tester.pump();
      expect(fixture.state.completedDetailLoads, 1);
      await oldLoad;
      final oldTrace = fixture.state.detailLoadTrace;
      expect(oldTrace, isNotNull);
      final vod = kind == 'account'
          ? Vod(
              vodId: 'quarkmanual',
              vodName: 'Account fixture',
              extra: {
                VodAccountActionKey: {
                  'version': 1,
                  'provider': 'quark',
                  'operation': 'edit',
                },
              },
            )
          : Vod(
              vodId: 'ordinary-folder',
              vodName: 'Folder fixture',
              vodTag: 'folder',
            );
      late DetailEntryTrace entry;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  entry = DetailEntryTrace.start(fixture.log)..routePushed();
                  unawaited(
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => DetailPage(
                          state: fixture.state,
                          vod: vod,
                          entryTrace: entry,
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('Open special detail'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open special detail'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(DetailPage), findsOneWidget);
      expect(
        kind == 'account'
            ? find.byType(SpiderAccountPage)
            : find.byType(FolderBrowserPage),
        findsOneWidget,
      );
      expect(fixture.state.detailLoadTrace, same(oldTrace));
      expect(fixture.state.detailLoads, hasLength(1));
      await tester.pump(
        DetailEntryTrace.frameDrainDeadline + const Duration(milliseconds: 100),
      );
      final messages = fixture.entries.where(
        (message) => message.startsWith('entry=${entry.entryId} '),
      );
      final summary = messages.singleWhere(
        (message) => message.contains('stage=summary '),
      );
      expect(summary, contains('run=none '));
      expect(summary, contains('kind=$kind '));
      expect(summary, contains('timingStatus=unavailable'));
      expect(
        messages.where((message) => message.contains('stage=first_build ')),
        hasLength(1),
      );
      expect(
        messages.where((message) => message.contains('stage=first_shell ')),
        hasLength(1),
      );
      expect(
        messages.where((message) => message.contains('stage=detail_run ')),
        isEmpty,
      );
      expect(fixture.detailPaths, isEmpty);
      await fixture.unmount(tester);
      expect(
        fixture.entries.where((message) => message.contains('stage=summary ')),
        hasLength(1),
      );
    });
  }
}
