import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/sync_coordinator.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/services/ui_preferences_store.dart';

void main() {
  test(
    'only explicit full clear produces durable source-wide history intent',
    () async {
      final dir = await Directory.systemTemp.createTemp('sync-clear-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/storage.db';
      final db = AppDatabase.open(path).database!;
      for (final source in ['a', 'b', 'webdav|c', '']) {
        db.upsertHistory(
          siteKey: 's',
          vodId: 'v',
          vodName: 'name',
          vodPic: '',
          flag: 'a',
          episodeName: 'e',
          episodeId: 'id',
          positionMs: 1,
          durationMs: 1000,
          sourceKey: source,
        );
      }
      db.deleteHistory(db.allHistory(sourceKey: 'a').single.id);
      expect(db.portableHistoryClearTimes(), isEmpty);
      db.clearHistory(preserveSourceKeys: {'webdav|c'});
      final clears = db.portableHistoryClearTimes();
      expect(clears.keys, ['b']);
      expect(clears['b'], greaterThan(0));
      db.dispose();
      final reopened = AppDatabase.open(path).database!;
      addTearDown(reopened.dispose);
      expect(reopened.portableHistoryClearTimes(), clears);
      expect(reopened.allHistory().single.sourceKey, 'webdav|c');
    },
  );

  test(
    'serialization stays FIFO when an earlier run fails; applying is nested',
    () async {
      final release = Completer<void>();
      final entered = Completer<void>();
      const channel = SyncCoordinator.channelLanMesh;
      final first = SyncCoordinator.serialize(
        () => SyncCoordinator.applying(channel, () async {
          await SyncCoordinator.applying(channel, () async {
            expect(SyncCoordinator.isApplying(channel), isTrue);
          });
          entered.complete();
          await release.future;
          throw StateError('test');
        }),
      );
      final caught = expectLater(first, throwsStateError);
      var ran = false;
      final second = SyncCoordinator.serialize(() async {
        expect(SyncCoordinator.isAnyApplying, isFalse);
        ran = true;
      });
      await entered.future;
      expect(SyncCoordinator.isAnyApplying, isTrue);
      expect(ran, isFalse);
      release.complete();
      await caught;
      await second;
      expect(ran, isTrue);
    },
  );

  test(
    'profile locks reject concurrent operations and release after failure',
    () async {
      final dir = await Directory.systemTemp.createTemp('sync-test-');
      addTearDown(() => dir.delete(recursive: true));
      await expectLater(
        SyncCoordinator.exclusive(dir, () async {
          await expectLater(
            SyncCoordinator.exclusive(dir, () async {}),
            throwsA(isA<SyncBusyException>()),
          );
          throw StateError('test');
        }),
        throwsStateError,
      );
      await SyncCoordinator.exclusive(dir, () async {});
    },
  );

  test(
    'database and preferences signal mutations within the applying scope',
    () async {
      final dir = await Directory.systemTemp.createTemp('sync-hooks-');
      addTearDown(() => dir.delete(recursive: true));
      final db = AppDatabase.open('${dir.path}/storage.db').database!;
      addTearDown(db.dispose);
      final events = <bool>[];
      void observe() => events.add(SyncCoordinator.isAnyApplying);
      final sub = db.portableUpdates.listen((_) => observe());
      addTearDown(sub.cancel);
      final prefs = UiPreferencesStore(
        path: '${dir.path}/settings.json',
        onPersisted: observe,
      );
      await prefs.load();
      Future<void> write(String key) async {
        db.upsertHistory(
          siteKey: 's',
          vodId: key,
          vodName: key,
          vodPic: '',
          flag: 'a',
          episodeName: 'e',
          episodeId: 'id',
          positionMs: 1,
          durationMs: 1000,
          sourceKey: 'cfg',
        );
        final n = events.length;
        expect(await prefs.rememberThemeMode(key), isTrue);
        expect(events.length, greaterThan(n));
      }

      await SyncCoordinator.applying(
        SyncCoordinator.channelWebDav,
        () => write('dark'),
      );
      expect(events.length, greaterThanOrEqualTo(2));
      expect(events, everyElement(isTrue));
      events.clear();
      await write('light');
      expect(events.length, greaterThanOrEqualTo(2));
      expect(events, everyElement(isFalse));
    },
  );
}
