import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';
import 'package:webhtv_pc/core/lan_mesh_records.dart';

import 'lan_mesh_records_fixtures.dart';

void main() {
  test('portable identity matches Android JSON digest, not PC row IDs', () {
    final history = androidMeshHistory(source: androidMeshSource(identity: ''));
    final record = MeshRecord.tryDecode(
      androidMeshBytes(history),
      MeshModule.history,
    );
    expect(
      record?.key,
      'db/history/f34a3d1f9bc9e039bad9d85a9b936b444d74549f8f34b6c3d7d9acd925eb87f2',
    );
    final stable = MeshRecord.tryDecode(
      androidMeshBytes(androidMeshHistory()),
      MeshModule.history,
    );
    expect(
      stable?.key,
      'db/history/e3d6008df41aed06499a4ca15a254b8eee4544d48bdb8924e7ffd35344cfe580',
    );
    final keep = MeshRecord.tryDecode(
      androidMeshBytes(
        androidMeshKeep(source: androidMeshSource(identity: '')),
      ),
      MeshModule.keep,
    );
    expect(
      keep?.key,
      'db/keep/eae5313b1f37b15aa92db48d7b6843617a42c13d112fee55ce29ab8dbad7c3e5',
    );
    final unicode = MeshRecord.tryDecode(
      androidMeshBytes(
        androidMeshHistory(
          site: '站点',
          vod: '电影',
          source: androidMeshSource(identity: ''),
        ),
      ),
      MeshModule.history,
    );
    expect(
      unicode?.key,
      'db/history/fcf47708347a577639f3b1d316e589a34ffee129346051c123a2d281bdb89eba',
    );
  });

  test('native projection emits full Android row without playable URLs', () {
    final record = MeshRecord.history(
      source: MeshSource.local(meshTestUrl),
      siteKey: 'site',
      vodId: 'show',
      vodName: 'Show',
      flag: 'line',
      episodeName: 'E1',
      episodeId: 'https://play.example/e1?token=private',
      positionMs: 12345,
      durationMs: 67890,
      updatedAt: 100,
    );
    expect(record, isNotNull);
    final text = utf8.decode(record!.bytes);
    expect(text, isNot(contains('play.example')));
    expect(text, isNot(contains('token')));
    final payload = jsonDecode(text) as Map;
    final row = payload['row'] as Map;
    expect(row.keys.toSet(), {
      'key',
      'vodPic',
      'wallPic',
      'vodName',
      'vodFlag',
      'vodRemarks',
      'episodeUrl',
      'revSort',
      'revPlay',
      'createTime',
      'opening',
      'ending',
      'position',
      'duration',
      'speed',
      'scale',
    });
    expect(row['position'], 12345);
    expect(row['revSort'], 0);
    expect(row['revPlay'], 0);
    // Android writes these columns as INTEGER then captures the stored bytes.
    final stored = jsonDecode(text) as Map;
    final storedRow = stored['row'] as Map;
    for (final field in ['revSort', 'revPlay']) {
      final value = storedRow[field];
      if (value is bool) storedRow[field] = value ? 1 : 0;
    }
    expect(jsonEncode(stored), text);
    expect(row['duration'], 67890);
    expect(row['vodPic'], isNull);
    expect(row['wallPic'], isNull);
    expect(row['episodeUrl'], matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(payload['cidSuffix'], true);
  });

  test(
    'source URL whitelist rejects credentials, parameters, files and gateways',
    () {
      expect(isSafeMeshSourceUrl(meshTestUrl), isTrue);
      for (final url in [
        'https://account:value@media.example/config.json',
        '$meshTestUrl?mode=vod',
        '$meshTestUrl?',
        '$meshTestUrl#private',
        'http://127.0.0.1:9978',
        'http://192.168.1.2/config.json',
        'http://[::1]/config.json',
        'https://box.local/config.json',
        'file:///home/user/config.json',
        'C:/private/config.json',
        'http://2130706433/config.json',
        '$meshTestUrl%0a',
      ]) {
        expect(
          isSafeMeshSourceUrl(url),
          isFalse,
          reason: 'unsafe source category',
        );
      }
    },
  );

  test(
    'source matches an exact public address, not substring or interface UUID',
    () {
      final source = MeshSource.tryFromJson(
        androidMeshSource(
          url: 'https://other.example/config.json',
          aliases: [meshTestUrl],
        ),
      );
      expect(source?.matchesAddress(meshTestUrl), isTrue);
      expect(
        source?.matchesAddress('https://media.example/config.json/'),
        isFalse,
      );
      expect(source?.matchesAddress(meshTestSourceId), isFalse);
      expect(MeshSource.tryFromJson(androidMeshSource(type: 1)), isNull);
      expect(
        MeshSource.tryFromJson(androidMeshSource(aliases: ['file:///private'])),
        isNull,
      );
    },
  );

  test(
    'unsupported types, hidden columns and nonportable keys are rejected',
    () {
      final bad = <Map<String, Object?>>[];
      final hidden = androidMeshHistory();
      (hidden['row'] as Map)['headers'] = {'Cookie': 'blocked-value'};
      bad.add(hidden);
      final cid = androidMeshHistory();
      (cid['row'] as Map)['cid'] = 7;
      bad.add(cid);
      final suffix = androidMeshHistory();
      (suffix['row'] as Map)['key'] = 'site@@@show@@@7';
      bad.add(suffix);
      final incomplete = androidMeshHistory();
      (incomplete['row'] as Map).remove('duration');
      bad.add(incomplete);
      bad.add(
        androidMeshHistory()..['config'] = {'credential': 'blocked-value'},
      );
      bad.add(androidMeshHistory(source: androidMeshSource(type: 1)));
      for (final payload in bad) {
        expect(
          MeshRecord.tryDecode(androidMeshBytes(payload), MeshModule.history),
          isNull,
        );
      }
      expect(
        MeshRecord.tryDecode(
          androidMeshBytes(androidMeshKeep(type: 1)),
          MeshModule.keep,
        ),
        isNull,
      );
      expect(
        MeshRecord.tryDecode(
          androidMeshBytes(androidMeshHistory()),
          MeshModule.keep,
        ),
        isNull,
      );
    },
  );

  test('incoming private optional data never appears in safe projection', () {
    final payload = androidMeshHistory(episode: 'file:///home/user/video.mp4');
    (payload['row'] as Map)['vodPic'] = 'http://private/photo?password=value';
    (payload['row'] as Map)['wallPic'] = 'C:/private/wall.jpg';
    final record = MeshRecord.tryDecode(
      androidMeshBytes(payload),
      MeshModule.history,
    );
    expect(record, isNotNull);
    expect(record!.forwardable, isFalse);
    final projection = utf8.decode(record.bytes);
    expect(projection, isNot(contains('private')));
    expect(projection, isNot(contains('file:')));
    expect(projection, isNot(contains('user')));
  });

  test('unsafe identifiers or required names cannot become public records', () {
    for (final payload in [
      androidMeshHistory(site: 'https://private/site'),
      androidMeshHistory(vod: 'C:/private/video'),
      androidMeshHistory(title: 'Authorization: Bearer private-value'),
      androidMeshHistory(title: 'https://private/video?token=value'),
    ]) {
      expect(
        MeshRecord.tryDecode(androidMeshBytes(payload), MeshModule.history),
        isNull,
      );
    }
  });

  test('negative or nonnumeric timing cannot fabricate progress versions', () {
    for (final field in ['createTime', 'position', 'duration']) {
      for (final value in [-1, '123', null]) {
        final payload = androidMeshHistory();
        (payload['row'] as Map)[field] = value;
        expect(
          MeshRecord.tryDecode(androidMeshBytes(payload), MeshModule.history),
          isNull,
        );
      }
    }
  });

  test(
    'Room integer flags decode and only canonical flags can be forwarded',
    () {
      for (final value in <Object?>[0, 1, false, true, null]) {
        final payload = androidMeshHistory(episode: 'a' * 64);
        final row = payload['row'] as Map;
        row['revSort'] = value;
        row['revPlay'] = value;
        final record = MeshRecord.tryDecode(
          androidMeshBytes(payload),
          MeshModule.history,
        );
        expect(
          record,
          isNotNull,
          reason: 'Room flags or compatible legacy flags',
        );
        expect(record!.forwardable, value is int);
      }
      for (final field in ['revSort', 'revPlay']) {
        for (final value in <Object>[-1, 2, '0', 0.0, 1.0]) {
          final payload = androidMeshHistory();
          (payload['row'] as Map)[field] = value;
          expect(
            MeshRecord.tryDecode(androidMeshBytes(payload), MeshModule.history),
            isNull,
          );
        }
      }
    },
  );

  test('deletion events bind to source, scope and update time', () {
    final record = MeshRecord.tryDecode(
      androidMeshBytes(androidMeshHistory()),
      MeshModule.history,
    )!;
    const event = MeshHistoryDeletion(
      id: '66666666-6666-4666-8666-666666666666',
      sourceId: meshTestSourceId,
      configType: 0,
      scope: 'item',
      historyKey: 'site@@@show',
      siteKey: '',
      vodId: '',
      deletedAt: 200,
    );
    expect(record.deletedBy(event), isTrue);
    final newer = MeshRecord.tryDecode(
      androidMeshBytes(androidMeshHistory(time: 201)),
      MeshModule.history,
    )!;
    expect(newer.deletedBy(event), isFalse);
    final foreign = MeshRecord.tryDecode(
      androidMeshBytes(
        androidMeshHistory(source: androidMeshSource(identity: meshTestPeer)),
      ),
      MeshModule.history,
    )!;
    expect(foreign.deletedBy(event), isFalse);
  });

  test(
    'encoded URL delimiters cannot smuggle query credentials or private paths',
    () {
      for (final url in [
        'https://media.example/config.json%3Ftoken=value',
        'https://media.example/%2fhome%2fuser%2fconfig.json',
        'https://media.example/config.json%23secret',
      ]) {
        expect(
          isSafeMeshSourceUrl(url),
          isFalse,
          reason: 'encoded URL delimiter',
        );
      }
    },
  );

  test('duplicate JSON fields never make discarded private original bytes forwardable', () {
    final payload = androidMeshHistory(episode: 'a' * 64);
    final json = jsonEncode(payload).replaceFirst(
      '"episodeUrl":"${'a' * 64}"',
      '"episodeUrl":"file:///home/user/private.mp4","episodeUrl":"${'a' * 64}"',
    );
    final record = MeshRecord.tryDecode(
      Uint8List.fromList(utf8.encode(json)),
      MeshModule.history,
    );
    expect(record, isNotNull);
    expect(record!.forwardable, isFalse);
    expect(utf8.decode(record.bytes), isNot(contains('private.mp4')));
  });
}
