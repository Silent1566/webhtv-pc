import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/danmaku_style.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';
import 'package:webhtv_pc/services/webdav_preferences_store.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/webdav_sync_service.dart';
import 'package:webhtv_pc/services/webdav_transport.dart';

class _Remote implements WebDavRemote {
  WebDavSyncDocument document = WebDavSyncDocument.empty();
  @override
  Future<WebDavFetchedDocument> get() async =>
      WebDavFetchedDocument(document: document, etag: 'fixture', exists: true);
  @override
  Future<bool> put(
    WebDavSyncDocument next,
    WebDavFetchedDocument previous,
  ) async {
    document = next;
    return true;
  }
}

void main() {
  late Directory directory;
  late String path;
  late UiPreferencesStore ui;
  late UiWebDavPreferencesStore store;
  const remote = WebDavPreferences(
    enabled: false,
    textScale: 1.6,
    opacity: 0.4,
    updatedAt: 200,
  );

  Future<void> reload() async {
    ui = UiPreferencesStore(path: path);
    await ui.load();
    store = UiWebDavPreferencesStore(ui);
  }

  Map<String, Object?> root() =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('webdav-preferences-');
    path = '${directory.path}/settings.json';
    await reload();
  });
  tearDown(() => directory.deleteSync(recursive: true));

  test(
    'two real preference stores roundtrip through coordinator and journals',
    () async {
      const selection = WebDavSyncSelection(
        history: false,
        favorites: false,
        preferences: true,
      );
      final dbA = AppDatabase.inMemory();
      final dbB = AppDatabase.inMemory();
      addTearDown(dbA.dispose);
      addTearDown(dbB.dispose);
      final otherUi = UiPreferencesStore(path: '${directory.path}/other.json');
      await otherUi.load();
      final other = UiWebDavPreferencesStore(otherUi);
      final remoteServer = _Remote();
      final journalA = FileWebDavSyncJournalStore(
        File('${directory.path}/a.journal'),
      );
      final journalB = FileWebDavSyncJournalStore(
        File('${directory.path}/b.journal'),
      );
      Future<void> sync(
        AppDatabase db,
        UiWebDavPreferencesStore prefs,
        WebDavSyncJournalStore journal,
      ) async {
        await WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(
            db,
            selection: selection,
            preferencesStore: prefs,
          ),
          journalStore: journal,
          remote: remoteServer,
          selection: selection,
        );
      }

      await ui.rememberDanmakuStyle(
        DanmakuStyle.defaults.copyWith(
          enabled: false,
          textScale: 1.7,
          opacity: 0.3,
        ),
      );
      await sync(dbA, store, journalA);
      await sync(dbB, other, journalB);
      expect(otherUi.danmakuStyle, ui.danmakuStyle);
      await otherUi.rememberDanmakuStyle(
        otherUi.danmakuStyle.copyWith(textScale: 2),
      );
      await sync(dbB, other, journalB);
      await sync(dbA, store, journalA);
      expect(ui.danmakuStyle.textScale, 2);
      await reload();
      expect(ui.danmakuStyle, otherUi.danmakuStyle);
    },
  );

  test(
    'non-whitelisted edits alone remain non-explicit across restart',
    () async {
      await ui.rememberDanmakuStyle(
        DanmakuStyle.defaults.copyWith(strokeWidth: 2),
      );
      expect(await store.snapshot(), isNull);
      await reload();
      expect(await store.snapshot(), isNull);
      expect(await store.apply(remote, null), isTrue);
      expect(ui.danmakuStyle.strokeWidth, 2);
    },
  );

  test('unrelated style edit queued with apply is retained without blocking safe values', () async {
    final pending = store.apply(remote, null);
    final edit = ui.rememberDanmakuStyle(
      ui.danmakuStyle.copyWith(timeOffsetMs: 1500),
    );
    expect(await pending, isTrue);
    expect(await edit, isTrue);
    await reload();
    expect(ui.danmakuStyle.timeOffsetMs, 1500);
    expect((await store.snapshot())!.toJson(), remote.toJson());
  });

  test(
    'failed persistence cannot settle coordinator preference baseline',
    () async {
      const selection = WebDavSyncSelection(
        history: false,
        favorites: false,
        preferences: true,
      );
      final db = AppDatabase.inMemory();
      addTearDown(db.dispose);
      final remoteServer = _Remote()
        ..document = WebDavSyncDocument(preferences: remote);
      final journal = FileWebDavSyncJournalStore(
        File('${directory.path}/failure.journal'),
      );
      Directory(path).createSync();
      await expectLater(
        WebDavSyncCoordinator.sync(
          store: StorageWebDavSyncStore(
            db,
            selection: selection,
            preferencesStore: store,
          ),
          journalStore: journal,
          remote: remoteServer,
          selection: selection,
        ),
        throwsA(
          isA<WebDavSyncException>().having(
            (e) => e.code,
            'code',
            'SETTINGS_WRITE_FAILED',
          ),
        ),
      );
      expect(await store.snapshot(), isNull);
      final failedJournal = await journal.read();
      final retry = WebDavSyncEngine.captureLocalChanges(
        journal: failedJournal,
        snapshot: const WebDavSyncSnapshot(),
        nowMs: 400,
        selection: selection,
      );
      expect(retry.document.preferences!.toJson(), remote.toJson());
      Directory(path).deleteSync();
      await WebDavSyncCoordinator.sync(
        store: StorageWebDavSyncStore(
          db,
          selection: selection,
          preferencesStore: store,
        ),
        journalStore: journal,
        remote: remoteServer,
        selection: selection,
      );
      expect((await store.snapshot())!.toJson(), remote.toJson());
    },
  );

  test('never set defaults stay null and accept remote preferences', () async {
    expect(await store.snapshot(), isNull);
    await ui.rememberThemeMode('light');
    await reload();
    expect(await store.snapshot(), isNull);
    expect(await store.apply(remote, null), isTrue);
    expect((await store.snapshot())!.toJson(), remote.toJson());
    await reload();
    expect((await store.snapshot())!.toJson(), remote.toJson());
    expect(ui.danmakuStyle.enabled, isFalse);
  });

  test(
    'roundtrip merges only three fields and preserves other style and secrets',
    () async {
      final local = DanmakuStyle.defaults.copyWith(
        strokeWidth: 2,
        areaRatio: 0.7,
        maxTracks: 5,
        timeOffsetMs: 2000,
        scrollDurationMs: 12000,
        fixedDurationMs: 6000,
        showTop: false,
      );
      File(path).writeAsStringSync(
        jsonEncode({
          'danmakuDisplay': local.toJson(),
          'danmaku': {
            'apiUrl': 'https://private.example/TOKEN',
            'autoSearch': true,
          },
          'player': {'preloadNext': true},
          'tmdb': {'apiKey': 'private-key'},
          'webdav': {'username': 'private-user'},
          'ui': {'themeMode': 'light'},
        }),
      );
      await reload();
      final beforeRoot = root();
      final before = await store.snapshot();
      expect(before, isNotNull);
      expect(await store.apply(remote, before), isTrue);
      final expected = local.copyWith(
        enabled: false,
        textScale: 1.6,
        opacity: 0.4,
      );
      expect(ui.danmakuStyle, expected);
      final wire = (await store.snapshot())!.toJson();
      expect(wire.keys.toSet(), {
        'enabled',
        'textScale',
        'opacity',
        'updatedAt',
      });
      expect(jsonEncode(wire), isNot(contains('private')));
      expect(root()['danmaku'], beforeRoot['danmaku']);
      expect(root()['tmdb'], beforeRoot['tmdb']);
      expect(root()['player'], beforeRoot['player']);
      expect(root()['webdav'], beforeRoot['webdav']);
      await ui.rememberThemeMode('dark');
      await reload();
      expect(ui.danmakuStyle, expected);
      expect((await store.snapshot())!.toJson(), remote.toJson());
    },
  );

  test('old display migration uses stable baseline across reloads and ordinary writes', () async {
    File(path).writeAsStringSync(
      jsonEncode({
        'danmakuDisplay': {'enabled': false, 'textScale': 1.3, 'opacity': 0.5},
      }),
    );
    await reload();
    final before = (await store.snapshot())!;
    expect(before.updatedAt, 1);
    await reload();
    expect((await store.snapshot())!.toJson(), before.toJson());
    await ui.rememberSite('any');
    await reload();
    expect((await store.snapshot())!.toJson(), before.toJson());
  });

  test('only safe local changes advance timestamp; explicit default reset survives restart', () async {
    await ui.rememberDanmakuStyle(
      DanmakuStyle.defaults.copyWith(textScale: 1.5),
    );
    final before = (await store.snapshot())!;
    await ui.rememberDanmakuStyle(ui.danmakuStyle.copyWith(strokeWidth: 2));
    expect((await store.snapshot())!.updatedAt, before.updatedAt);
    await ui.rememberDanmakuStyle(ui.danmakuStyle);
    expect((await store.snapshot())!.updatedAt, before.updatedAt);
    await ui.rememberDanmakuStyle(DanmakuStyle.defaults);
    final reset = (await store.snapshot())!;
    expect(reset.updatedAt, greaterThan(before.updatedAt));
    expect(root().containsKey('danmakuDisplay'), isFalse);
    await reload();
    expect((await store.snapshot())!.toJson(), reset.toJson());
  });

  test(
    'local edit while apply is queued wins and is available next snapshot',
    () async {
      await ui.rememberDanmakuStyle(
        DanmakuStyle.defaults.copyWith(opacity: 0.6),
      );
      final before = await store.snapshot();
      final applying = store.apply(remote, before);
      final editing = ui.rememberDanmakuStyle(
        ui.danmakuStyle.copyWith(textScale: 2),
      );
      expect(await applying, isFalse);
      expect(await editing, isTrue);
      final after = (await store.snapshot())!;
      expect(after.textScale, 2);
      expect(after.opacity, 0.6);
      expect(after.updatedAt, greaterThan(before!.updatedAt));
      await reload();
      expect((await store.snapshot())!.toJson(), after.toJson());
    },
  );

  test(
    'CAS includes timestamp even if local values match old snapshot again',
    () async {
      await ui.rememberDanmakuStyle(DanmakuStyle.defaults);
      final before = await store.snapshot();
      await ui.rememberDanmakuStyle(ui.danmakuStyle.copyWith(enabled: false));
      await ui.rememberDanmakuStyle(DanmakuStyle.defaults);
      expect(await store.apply(remote, before), isFalse);
      expect(ui.danmakuStyle.enabled, isTrue);
    },
  );

  test(
    'disk failure throws and does not apply or later persist remote values',
    () async {
      final before = await store.snapshot();
      Directory(path).createSync();
      await expectLater(
        store.apply(remote, before),
        throwsA(
          isA<WebDavSyncException>().having(
            (e) => e.code,
            'code',
            'SETTINGS_WRITE_FAILED',
          ),
        ),
      );
      expect(await store.snapshot(), isNull);
      expect(ui.danmakuStyle, DanmakuStyle.defaults);
      Directory(path).deleteSync();
      await ui.rememberSite('still-local');
      await reload();
      expect(await store.snapshot(), isNull);
      expect(ui.danmakuStyle, DanmakuStyle.defaults);
    },
  );

  test(
    'cancellation inside queued apply writes neither memory nor disk',
    () async {
      var cancelled = false;
      final pending = store.apply(remote, null, isCancelled: () => cancelled);
      cancelled = true;
      await expectLater(
        pending,
        throwsA(
          isA<WebDavSyncException>().having(
            (e) => e.code,
            'code',
            'SYNC_CANCELLED',
          ),
        ),
      );
      expect(await store.snapshot(), isNull);
      expect(File(path).existsSync(), isFalse);
    },
  );
}
