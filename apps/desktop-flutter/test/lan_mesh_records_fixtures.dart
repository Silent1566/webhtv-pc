import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:webhtv_pc/core/lan_mesh.dart';

const meshTestUrl = 'https://media.example/config.json';
const meshTestActor = '11111111-1111-4111-8111-111111111111';
const meshTestSourceId = '22222222-2222-4222-8222-222222222222';
const meshTestPeer = '33333333-3333-4333-8333-333333333333';

Map<String, Object?> androidMeshSource({
  String url = meshTestUrl,
  String identity = meshTestSourceId,
  int type = 0,
  List<String> aliases = const [],
}) => {
  'url': url,
  'type': type,
  'syncIdentity': identity,
  'syncAddressAliasesJson': jsonEncode(aliases),
};

// Full portable Android WebDavDataCodec.COLUMNS, not PC serializers.
Map<String, Object?> androidMeshHistory({
  String site = 'site',
  String vod = 'show',
  String title = 'Show',
  String flag = 'line',
  String remarks = 'E1',
  String episode = 'episode-1',
  int time = 200,
  int position = 120,
  int duration = 1000,
  Map<String, Object?>? source,
}) => {
  'kind': 'History',
  'row': <String, Object?>{
    'key': '$site@@@$vod',
    'vodPic': null,
    'wallPic': null,
    'vodName': title,
    'vodFlag': flag,
    'vodRemarks': remarks,
    'episodeUrl': episode,
    // Room INTEGER columns are captured with Cursor.getLong(), not booleans.
    'revSort': 0,
    'revPlay': 0,
    'createTime': time,
    'opening': -1,
    'ending': -1,
    'position': position,
    'duration': duration,
    'speed': 1.0,
    'scale': 0,
  },
  'source': source ?? androidMeshSource(),
  'cidSuffix': true,
};

Map<String, Object?> androidMeshKeep({
  String site = 'site',
  String vod = 'show',
  String title = 'Show',
  int time = 200,
  int type = 0,
  Map<String, Object?>? source,
}) => {
  'kind': 'Keep',
  'row': <String, Object?>{
    'key': '$site@@@$vod',
    'siteName': 'Site',
    'vodName': title,
    'vodPic': null,
    'createTime': time,
    'type': type,
  },
  'source': source ?? androidMeshSource(),
  'cidSuffix': true,
};

Uint8List androidMeshBytes(Map<String, Object?> envelope) =>
    Uint8List.fromList(utf8.encode(jsonEncode(envelope)));

// Independent encoding of the documented Android identity fixture.
String androidMeshKey(Map<String, Object?> envelope) {
  final source = envelope['source']! as Map<String, Object?>;
  final row = envelope['row']! as Map<String, Object?>;
  final kind = envelope['kind']! as String;
  final identity = source['syncIdentity'];
  final parts = <Object?>[
    kind,
    {
      'type': source['type'],
      'identity': identity == null || identity == '' ? source['url'] : identity,
    },
    row['key'],
    if (kind == 'Keep') row['type'],
  ];
  return 'db/${kind.toLowerCase()}/${sha256.convert(utf8.encode(jsonEncode(parts)))}';
}

MeshSnapshot androidMeshSnapshot(
  List<Map<String, Object?>> envelopes, {
  Set<MeshModule> modules = const {MeshModule.history, MeshModule.keep},
  Map<String, MeshHistoryDeletion> deletes = const {},
  Map<String, int> clock = const {meshTestPeer: 1},
  List<String>? versionIds,
}) {
  final entries = <String, MeshEntry>{};
  final objects = <String, Uint8List>{};
  for (var i = 0; i < envelopes.length; i++) {
    final envelope = envelopes[i];
    final bytes = androidMeshBytes(envelope);
    final id =
        versionIds?[i] ??
        '44444444-4444-4444-8444-${(i + 1).toString().padLeft(12, '0')}';
    final row = envelope['row']! as Map<String, Object?>;
    entries[androidMeshKey(envelope)] = MeshEntry(
      envelope['kind'] == 'History' ? MeshModule.history : MeshModule.keep,
      MeshVersion(
        id: id,
        clock: clock,
        modifiedAt: row['createTime']! as int,
        size: bytes.length,
        hash: Uint8List.fromList(sha256.convert(bytes).bytes),
      ),
    );
    objects[id] = bytes;
  }
  return MeshSnapshot(
    MeshIndex(
      actorId: meshTestPeer,
      sequence: 1,
      modules: modules,
      entries: entries,
      historyDeletes: deletes,
    ),
    objects,
  );
}

MeshSnapshot androidMeshTombstone(
  String key, {
  MeshModule module = MeshModule.history,
  int time = 200,
  Map<String, int> clock = const {meshTestPeer: 1},
}) => MeshSnapshot(
  MeshIndex(
    actorId: meshTestPeer,
    sequence: 1,
    modules: {module},
    entries: {
      key: MeshEntry(
        module,
        MeshVersion(
          id: '55555555-5555-4555-8555-555555555555',
          clock: clock,
          modifiedAt: time,
          size: 0,
          hash: null,
        ),
      ),
    },
  ),
  const {},
);
