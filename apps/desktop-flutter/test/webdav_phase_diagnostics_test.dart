import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

const String _digest =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

WebDavHistoryItem _history({int updatedAt = 100}) => WebDavHistoryItem(
  sourceDigest: _digest,
  siteKey: 'site',
  vodId: 'vod',
  vodName: 'Show',
  flag: 'line',
  episodeName: 'E1',
  episodeId: 'ep-1',
  positionMs: 10,
  durationMs: 1000,
  updatedAt: updatedAt,
);

class _FaultStore implements WebDavSyncStore {
  _FaultStore(this.value, {this.onSnapshot, this.onApply});

  final WebDavSyncSnapshot value;
  final void Function()? onSnapshot;
  final void Function()? onApply;
  int applyCalls = 0;

  @override
  Future<WebDavSyncSnapshot> snapshot() async {
    onSnapshot?.call();
    return value;
  }

  @override
  Future<WebDavApplyResult> apply(
    WebDavSyncDocument merged,
    WebDavSyncSnapshot before,
  ) async {
    applyCalls++;
    onApply?.call();
    return WebDavApplyResult(after: value, settledKeys: const <String>{});
  }
}

class _FaultJournal implements WebDavSyncJournalStore {
  _FaultJournal({this.onRead, this.onWrite});

  WebDavSyncJournal value = WebDavSyncJournal.empty();
  final void Function()? onRead;
  final void Function(int writeIndex)? onWrite;
  int writes = 0;
  int reads = 0;

  @override
  Future<WebDavSyncJournal> read() async {
    reads++;
    onRead?.call();
    return value;
  }

  @override
  Future<void> write(WebDavSyncJournal journal) async {
    writes++;
    onWrite?.call(writes);
    value = journal;
  }
}

class _FaultRemote implements WebDavRemote {
  _FaultRemote(this.document, {this.exists = true, this.onGet, this.onPut});

  WebDavSyncDocument document;
  bool exists;
  final void Function()? onGet;
  final void Function()? onPut;
  int gets = 0;
  int puts = 0;

  @override
  Future<WebDavFetchedDocument> get() async {
    gets++;
    onGet?.call();
    return WebDavFetchedDocument(
      document: document,
      etag: 'v1',
      exists: exists,
    );
  }

  @override
  Future<bool> put(
    WebDavSyncDocument value,
    WebDavFetchedDocument fetched,
  ) async {
    puts++;
    onPut?.call();
    document = value;
    exists = true;
    return true;
  }
}

class _MergeFaultDocument extends WebDavSyncDocument {
  @override
  Map<String, int> get historyTombstones =>
      throw const WebDavSyncException('MERGE_ERR');
}

void main() {
  late Directory profile;
  setUp(() async {
    profile = await Directory.systemTemp.createTemp('webdav-phase-');
    final paths = AppPaths.resolve(
      overrides: {
        'config': '${profile.path}/config',
        'data': '${profile.path}/data',
        'cache': '${profile.path}/cache',
        'state': '${profile.path}/state',
      },
    );
    expect(await paths.ensureDirectories(), isEmpty);
  });
  tearDown(() async {
    await profile.delete(recursive: true);
  });
  group('WebDavSyncCoordinator phase diagnostics', () {
    test('emits controlled phase constants in order on full sync', () async {
      final item = _history();
      final store = _FaultStore(WebDavSyncSnapshot(history: [item]));
      final journal = _FaultJournal();
      final remote = _FaultRemote(WebDavSyncDocument.empty(), exists: false);
      final phases = <String>[];

      await WebDavSyncCoordinator.sync(
        store: store,
        journalStore: journal,
        remote: remote,
        nowMs: 200,
        onPhase: phases.add,
      );

      expect(phases, [
        'snapshot',
        'journal_read',
        'journal_write',
        'fetch',
        'merge',
        'journal_write',
        'upload',
        'apply',
        'settle',
      ]);
    });

    test(
      'all-off selection emits snapshot only and skips network/journal/apply',
      () async {
        final store = _FaultStore(const WebDavSyncSnapshot());
        final journal = _FaultJournal();
        final remote = _FaultRemote(WebDavSyncDocument.empty(), exists: false);
        final phases = <String>[];

        final result = await WebDavSyncCoordinator.sync(
          store: store,
          journalStore: journal,
          remote: remote,
          selection: const WebDavSyncSelection(
            history: false,
            favorites: false,
          ),
          onPhase: phases.add,
        );

        expect(phases, ['snapshot']);
        expect(result.settledKeys, isEmpty);
        expect(journal.reads, 0);
        expect(journal.writes, 0);
        expect(remote.gets, 0);
        expect(remote.puts, 0);
        expect(store.applyCalls, 0);
      },
    );

    test('throwing onPhase callback is isolated and does not alter sync result or writes', () async {
      final item = _history();
      final store = _FaultStore(WebDavSyncSnapshot(history: [item]));
      final journal = _FaultJournal();
      final remote = _FaultRemote(WebDavSyncDocument.empty(), exists: false);
      final seen = <String>[];

      final result = await WebDavSyncCoordinator.sync(
        store: store,
        journalStore: journal,
        remote: remote,
        nowMs: 200,
        onPhase: (phase) {
          seen.add(phase);
          throw StateError('diagnostic sink failed at $phase');
        },
      );

      expect(seen, [
        'snapshot',
        'journal_read',
        'journal_write',
        'fetch',
        'merge',
        'journal_write',
        'upload',
        'apply',
        'settle',
      ]);
      expect(result.after.history, hasLength(1));
      expect(journal.writes, 3);
      expect(remote.puts, 1);
      expect(store.applyCalls, 1);
    });

    test(
      'callback errors preserve the original upload error without retries',
      () async {
        final store = _FaultStore(const WebDavSyncSnapshot());
        final journal = _FaultJournal();
        const failure = WebDavSyncException('UPLOAD_ERR');
        final remote = _FaultRemote(
          WebDavSyncDocument.empty(),
          exists: false,
          onPut: () => throw failure,
        );
        final phases = <String>[];
        await expectLater(
          WebDavSyncCoordinator.sync(
            store: store,
            journalStore: journal,
            remote: remote,
            onPhase: (phase) {
              phases.add(phase);
              throw StateError('sink failed');
            },
          ),
          throwsA(same(failure)),
        );
        expect(phases.last, 'upload');
        expect(journal.writes, 2);
        expect(remote.gets, 1);
        expect(remote.puts, 1);
        expect(store.applyCalls, 0);
      },
    );

    test('entry cancellation prevents snapshot and phase callbacks', () async {
      final phases = <String>[];
      await expectLater(
        WebDavSyncCoordinator.sync(
          store: _FaultStore(
            const WebDavSyncSnapshot(),
            onSnapshot: () => fail('cancelled sync must not snapshot'),
          ),
          journalStore: _FaultJournal(),
          remote: _FaultRemote(WebDavSyncDocument.empty()),
          isCancelled: () => true,
          onPhase: phases.add,
        ),
        throwsA(
          predicate<WebDavSyncException>((e) => e.code == 'SYNC_CANCELLED'),
        ),
      );
      expect(phases, isEmpty);
    });

    for (final phase in [
      'snapshot',
      'journal_read',
      'journal_write',
      'fetch',
      'merge',
      'upload',
      'apply',
      'settle',
      'journal_write_after_merge',
    ]) {
      test('records accurate last phase for $phase failure', () async {
        final phases = <String>[];
        const failure = WebDavSyncException('STAGE_FAILED');
        void fault(String stage) {
          if (stage == phase) throw failure;
        }

        final item = _history();
        final store = _FaultStore(
          WebDavSyncSnapshot(history: [item]),
          onSnapshot: () => fault('snapshot'),
          onApply: () => fault('apply'),
        );
        final journal = _FaultJournal(
          onRead: () => fault('journal_read'),
          onWrite: (index) => fault(switch (index) {
            1 => 'journal_write',
            2 => 'journal_write_after_merge',
            _ => 'settle',
          }),
        );
        final remote = _FaultRemote(
          phase == 'merge' ? _MergeFaultDocument() : WebDavSyncDocument.empty(),
          exists: false,
          onGet: () => fault('fetch'),
          onPut: () => fault('upload'),
        );
        await expectLater(
          WebDavSyncCoordinator.sync(
            store: store,
            journalStore: journal,
            remote: remote,
            onPhase: phases.add,
          ),
          phase == 'merge'
              ? throwsA(
                  predicate<WebDavSyncException>((e) => e.code == 'MERGE_ERR'),
                )
              : throwsA(same(failure)),
        );
        expect(
          phases.last,
          phase == 'journal_write_after_merge' ? 'journal_write' : phase,
        );
      });
    }
  });
}
