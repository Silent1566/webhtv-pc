import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:webhtv_pc/core/webdav_sync.dart';
import 'package:webhtv_pc/services/storage.dart';

void main() {
  test(
    'v16 favorites keep their values but are not assigned a guessed source',
    () {
      final dir = Directory.systemTemp.createTempSync('mesh-favorite-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/app.db';
      final old = sqlite3.open(path);
      old.execute(
        '''CREATE TABLE favorites (id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT NOT NULL,site_key TEXT NOT NULL,target_id TEXT NOT NULL,
      title TEXT NOT NULL,subtitle TEXT,vod_pic TEXT NOT NULL DEFAULT '',
      updated_at INTEGER NOT NULL,UNIQUE(kind,site_key,target_id))''',
      );
      old.execute(
        "INSERT INTO favorites VALUES(1,'vod','s','m','标题',NULL,'p',9)",
      );
      old.close();
      final db = AppDatabase.open(path).database!;
      addTearDown(db.dispose);
      final legacy = db.listFavorites().single;
      expect(legacy.title, '标题');
      expect(legacy.vodPic, 'p');
      expect(legacy.sourceDigest, isEmpty);
      final digest = webDavSourceDigest('local|https://example.org/source');
      db.upsertFavorite(
        kind: 'vod',
        siteKey: 's',
        targetId: 'm',
        title: '标题',
        sourceDigest: digest,
      );
      expect(db.listFavorites().single.sourceDigest, digest);
      db.upsertFavorite(
        kind: 'vod',
        siteKey: 's',
        targetId: 'm',
        title: '其他来源',
      );
      expect(db.listFavorites().single.sourceDigest, isEmpty);
    },
  );
}
