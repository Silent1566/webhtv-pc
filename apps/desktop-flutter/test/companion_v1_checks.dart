// Runs directly with the pinned Dart SDK as well as via companion_native_test.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';
import 'package:webhtv_pc/services/companion/session.dart';
import 'package:webhtv_pc/core/audio_ai/srt_cues.dart';
import 'package:webhtv_pc/services/companion/playback.dart';
import 'package:webhtv_pc/services/companion/client.dart';
import 'package:webhtv_pc/services/companion/film_details.dart';

Future<void> _buddy() async {
  final s = _LocalServer();
  await s.start();
  var captures = 0;
  final events = StreamController<void>.broadcast();
  final w = CompanionSession(read: () => _sample(), onUpdate: () => events.add(null),
      capture: () async => _frame(++captures));
  Future<String> ask(String text, String answer, {String? quote}) async {
    s.received.clear();
    check(await w.ask(text), 'cannot send $text');
    await s.untilType('chat.send');
    final sent = s.received.last;
    check(sent['payload']['reply_to'] == quote, 'wrong server-side reference');
    final done = events.stream.firstWhere((_) => !w.busy);
    s.emit('chat.done', {'turn_id': sent['id'], 'full_text': answer});
    await done;
    return sent['id'] as String;
  }
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    check(!w.spoilerGuard && s.received.first['payload']['spoiler_guard']==false, 'default policy');
    final first = await ask('谁送的诗？', '还没看清是谁送的。');
    await ask('现在知道了吗？', '青禾。');
    check(captures == 1 && s.received.last['payload']['intent']=='follow', 'plot blocked on frame');
    final ready = events.stream.firstWhere((_)=>w.reaction.isNotEmpty);
    s.emit('danmaku.push', {'message_id':'r1','playback_ms':6000,'text':'这落款藏得真好！'});
    await ready;
    await ask('为什么？', '藏在画里。', quote:'r1');
    check(w.messages[4].live && w.messages[4].id=='r1', 'lost aside');
    w.selectQuote(first);
    check(w.quoteText=='还没看清是谁送的。', 'wrong quote');
    await ask('他手里拿的什么？', '信', quote:first);
    check(w.quoteText==null && captures==2,'explicit capture or stale quote');
    w.setTyping(true);
    s.emit('danmaku.push',{'message_id':'late','text':'打字时不要插话','playback_ms':6000});
    await ask('这是谁送的？', '青禾');
    check(w.messages.every((e)=>e.id!='late'), 'typing interrupted');
    w.setSpoilerGuard(true);
    check(w.spoilerGuard && w.quoteText==null,'guard');
    w.seek();
    check(w.messages.isEmpty, 'seek retained replies');
  } finally {await w.stop(); await s.close(); await events.close();}
}

Future<void> _captionCadence() async {
  final server = _LocalServer();
  await server.start();
  var position = 6000;
  var calls = 0;
  var playing = true;
  final session = CompanionSession(
    read: () => CompanionPlayback(title: '岛', episodeIndex: 0, isTv: true,
        positionMs: position, durationMs: 90000, isPlaying: playing),
    clock: () => DateTime.utc(2026).add(Duration(milliseconds: position)),
    capture: () async {
      calls++;
      final gray = Uint8List(320 * 64);
      if (position > 6000) {
        for (var i = 0; i < 500; i++) { gray[i * 11] = 245; }
      }
      return CompanionFrame(jpeg: _frame(calls).jpeg, luma: List.filled(64, 90 * (calls - 1)),
          strip: (width: 320, gray: gray));
    },
  );
  try {
    await session.start(server.client, 'pi');
    await server.untilWindows(1);
    position += 1500;
    await session.tick();
    await server.untilWindows(2);
    check(calls == 2, 'missed a caption between scene checks');
    position += 1500;
    await session.tick();
    playing = false;
    position += 1500;
    await session.tick();
    await server.untilWindows(4);
    final strips = server.received.where((e) => e['type'] == 'watch.subtitle_sample');
    check(calls == 3 && strips.length == 1 && strips.single['payload']['position_ms'] == 7500,
        'pause or repeated subtitle sampled');
    check(!jsonEncode(server.received).contains('image_base64'), 'extra strip check sent JPEG');
  } finally {
    await session.stop();
    await server.close();
  }
}

Future<void> _stripCheck() async {
  final server = _LocalServer();
  await server.start();
  var time = DateTime.utc(2026);
  var n = 0;
  final session = CompanionSession(
    read: () => CompanionPlayback(title:'岛', episodeIndex:0, positionMs:5000 + n * 6000, durationMs:80000, isPlaying:true, isTv:true),
    clock: () => time,
    episodeOverview: (_) => '本集缓存资料',
    capture: () async {
      final gray = Uint8List(320 * 64);
      if (n > 0) { for (int i = 0; i < 500; i++) { gray[i * 11] = 245; } }
      return CompanionFrame(jpeg:_frame(30).jpeg, luma:List.filled(64,30), strip:(width:320, gray:gray));
    },
  );
  try {
    await session.start(server.client, 'pi');
    for (n = 1; n <= 2; n++) {
      time = time.add(const Duration(seconds:6));
      await session.tick();
    }
    await server.untilWindows(3);
    final item = server.received.singleWhere((e)=>e['type']=='watch.subtitle_sample')['payload'];
    check(item['position_ms']==11000 && item['height']==64 && !jsonEncode(server.received).contains('image_base64'),'baseline or duplicate strip');
    check(await session.ask('这集最后怎么样了？'),'missing plot turn');
    await server.untilType('chat.send');
    check(server.received.last['payload']['episode_overview']=='本集缓存资料','missing overview');
    check(!jsonEncode(server.received.where((e)=>e['type']!='chat.send').toList()).contains('本集缓存资料'),'overview in snapshots');
  } finally {await session.stop();await server.close();}
}

Future<void> _visiblePoem() async {
  for (final guard in [false, true]) {
    final server = _LocalServer();
    await server.start();
    var captures = 0;
    final session = CompanionSession(
      read: () => CompanionPlayback(title: '合成', episodeIndex: 0, isTv: true,
          positionMs: 6100, durationMs: 60000, isPlaying: false, cues: const [
        SrtCue(index: 1, startMs: 3000, endMs: 4000, text: '前一句'),
        SrtCue(index: 2, startMs: 6000, endMs: 8100, text: '床前明月光'),
        SrtCue(index: 3, startMs: 6101, endMs: 9200, text: '未来台词'),
      ]),
      capture: () async => _frame(++captures),
    );
    try {
      await session.start(server.client, 'pi');
      await server.untilWindows(1);
      if (guard) {
        session.setSpoilerGuard(true);
        await server.untilWindows(2);
      }
      server.received.clear();
      check(await session.ask(guard ? '这是什么诗词' : '这首诗是什么'), 'could not ask');
      await server.untilType('chat.send');
      final events = server.received;
      final cues = events[1]['payload']['cues'] as List;
      check(cues.length == 2 && cues.last['text'] == '床前明月光' &&
          cues.last['end_ms'] == 6100 && !jsonEncode(events).contains('未来台词'),
          'visible cue not clipped to the actual pause position');
      check(events.first['payload']['spoiler_guard'] == guard && captures == 0 &&
          events.map((e) => e['type']).join(',') == 'watch.state,watch.subtitle_window,chat.send',
          'a readable poem should not send a picture');
    } finally {
      await session.stop();
      await server.close();
    }
  }
}

Future<void> _unrelatedVisibleLine() async {
  await _readScreenOverDialogue('这首诗是什么', noCue: true);
  await _readScreenOverDialogue('这首诗是什么');
  await _readScreenOverDialogue('这是那首诗词的句子', noCue: true);
  for (final question in ['这是那首诗词的句子', '帮我认一下这段原文', '这是什么诗词', '这是那首诗', '路牌上写什么？']) {
    await _readScreenOverDialogue(question);
  }
}

Future<void> _readScreenOverDialogue(String question, {bool noCue = false}) async {
  final server = _LocalServer();
  await server.start();
  final logs = <String>[];
  final done = Completer<void>();
  late final CompanionSession session;
  session = CompanionSession(
    read: () => CompanionPlayback(title: '合成标题', episodeIndex: 0, isTv: true,
        positionMs: 6100, durationMs: 60000, isPlaying: false, realtime: true,
        cues: noCue ? const [] : const [
      SrtCue(index: 1, startMs: 6000, endMs: 8200, text: '你怎么来了'),
    ]),
    capture: () async => _frame(10),
    diagnostic: logs.add,
    onUpdate: () { if (!session.busy && session.reply.isNotEmpty && !done.isCompleted) done.complete(); },
  );
  try {
    await session.start(server.client, 'pi');
    await server.untilWindows(1);
    server.received.clear();
    check(await session.ask(question), 'fallback ask');
    await server.untilType('chat.send');
    final events = server.received;
    final frame = events.singleWhere((e) => e['type'] == 'watch.keyframe');
    check(events.last['payload']['text'] == question, 'routing changed the user question');
    if (question == '这首诗是什么') {
      check(events.last['payload']['parallel_fallback'] == true, 'disagreement did not start fallback');
    }
    final cues = events[1]['payload']['cues'] as List;
    check(frame['payload']['read_screen_text'] == true &&
        (noCue ? cues.isEmpty : cues.single['text'] == '你怎么来了'), 'missing or unrelated cue blocked OCR');
    server.emit('watch.vision', {'frame_id': frame['id'], 'position_ms': 6100,
      'status': 'unavailable', 'local_ocr': true, 'subtitle_source': 'hard', 'error': 'unsafe raw error'});
    server.emit('chat.done', {'turn_id': events.last['id'], 'full_text': '私人回复'});
    await done.future;
    final output = logs.join(' ');
    check([if (!noCue) 'realtime', noCue ? 'cues=0' : 'cues=1',
        noCue ? 'current=false' : 'current=true', 'user_ask','硬字幕'].every(output.contains),
        'missing caption or recognition diagnostics');
    check(!['合成标题','你怎么来了',question,'私人回复','unsafe','fixture-token','image_base64'].any(output.contains),
        'logged private material');
  } finally {
    await session.stop();
    await server.close();
  }
}

Future<void> _poemOnScreen() async {
  final server = _LocalServer();
  await server.start();
  var captures = 0;
  final session = CompanionSession(
    read: () => _sample(position: 6100, playing: false),
    capture: () async => _frame(++captures),
  );
  try {
    await session.start(server.client, 'pi');
    await server.untilWindows(1);
    server.received.clear();
    check(await session.ask('这是什么诗词'), 'cannot ask about visible poem');
    await server.untilType('chat.send');
    final events = server.received;
    check(captures == 1, 'poem identification skipped capture with stale dialogue');
    check(events.map((e) => e['type']).join(',') ==
        'watch.state,watch.subtitle_window,watch.keyframe,chat.send', 'poem event order');
    check(events[2]['payload']['reason'] == 'user_ask' &&
        events[2]['payload']['position_ms'] == 6100 &&
        events.last['payload']['intent'] == 'visual', 'wrong frame or intent');
    check(!jsonEncode(events).contains('future'), 'future cue included');
  } finally {
    await session.stop();
    await server.close();
  }
}

final scenarios=<String, Future<void> Function()>{
  'visible verse goes straight to text without a frame in both modes': _visiblePoem,
  'read over unrelated real-time dialogue with only redacted diagnostics': _unrelatedVisibleLine,
  'read poem on demand despite unrelated recently ended dialogue': _poemOnScreen,
  'inspect local strips between keyframes, never while paused': _captionCadence,
  'sample only changed strips and request-scoped cache': _stripCheck,
  'answer without a frame, quote private asides, suppress interruptions': _buddy,
  'share matched comments only for this room and playback instant': _watchHints,
  'one snapshot even if playback advances during capture': _advancingCapture,
  'time first text and completion even during transient playback loss': _terminalWithoutPlayback,
  'separate model and partial timings without logging untrusted values': _mainFirstTiming,
  'only a matching chat error can end the active turn': _turnErrors,
  'discard a heartbeat capture completing after chat.done': _overlappingHeartbeat,
  'heartbeat cannot erase a pending question frame': _pendingVision,
  'match vision to the exact question frame, even when paused': _visionReceipt,
  'sample only playing changes with rate limit, dedup and no baseline upload': _changes,
  'invalidate late frame on seek; drop old socket turns; do not retry on loss': _seek,
  'degrade capture failure and stop without duplicate end': _degraded,
  'order v1 updates, stream, gate suggestions and stop on episode change': _conversation,
  'project only recent ended cues and safe episode identity': _projection,
  'project only matched TMDB credits and bounded rating': _filmDetailsProjection,
  'restrict both transports to numeric loopback without redirects': _security,
  'pass bearer only in headers and use the actual v1 session schema': _wire,
};

Future<void> main() async {
 for(final check in scenarios.entries){
   await check.value().timeout(const Duration(seconds: 10));
   stdout.writeln('PASS: ${check.key}');
 }
}

void check(bool ok,String reason){if(!ok) throw StateError(reason);}

Future<void> rejected(FutureOr<void> Function() run) async {
 try {await run();} catch(error){check(!error.toString().contains('fixture-token'), 'secret in error');return;}
 throw StateError('request must fail');
}

Future<void> _security() async {
 for(final host in ['localhost','127.0.0.1@127.0.0.1','127.0.0.1?token=x','127.0.0.1/x','192.0.2.1','[::]','127.1','127.0.0.1:65536']){
   await rejected((){CompanionClient('http://$host','fixture-token');});
 }
 final server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
 final endpoint='http://127.0.0.1:${server.port}';
 final seen=<String>[];
 server.listen((r) async {
   seen.add(r.uri.path);
   if (r.uri.path=='/leak'){r.response.statusCode=400;await r.response.close();return;}
   r.response.statusCode=302;r.response.headers.set('Location','$endpoint/leak');await r.response.close();
 });
 try {
   final client=CompanionClient(endpoint,'fixture-token');
   await rejected(client.personas);
   await rejected(()=> client.openRoom('sid'));
   check(seen.join(',')=='/api/v1/personas,/ws/v1/watch/room/sid','followed redirect');
 } finally { await server.close(force:true); }
}

class _LocalServer {
 final events=StreamController<String>.broadcast();
 Future<void> untilType(String type) async { if(!received.any((e)=>e['type']==type)) await events.stream.firstWhere((v)=>v==type); }
 Future<void> untilWindows(int n) async {bool done()=>received.where((e)=>e['type']=='watch.subtitle_window').length>=n;if(!done())await events.stream.firstWhere((_)=>done());}
 void emit(String type, Map<String,Object> fields)=>peers.last.add(jsonEncode({'type':type,'ts':1,'id':'server','payload':{'watch_session_id':'sid',...fields}}));
 final requests=<String>[];
 final bodies=<Map<String,dynamic>>[];
 final received=<Map<String,dynamic>>[];
 final peers=<WebSocket>[];
 late HttpServer server;
 bool safe=true;
 late CompanionClient client;
 Future<void> start() async {
   server=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
   client=CompanionClient('http://127.0.0.1:${server.port}','fixture-token');
   server.listen((r) async {
     safe &= r.headers.value('Authorization')=='Bearer fixture-token' && !r.uri.hasQuery;
     requests.add('${r.method} ${r.uri}');
     if (WebSocketTransformer.isUpgradeRequest(r)){
       final peer=await WebSocketTransformer.upgrade(r);peers.add(peer);
       peer.listen((raw){received.add(jsonDecode(raw as String));events.add(received.last['type']);},onError: (Object _){});return;
     }
     if(r.method=='POST'){bodies.add(jsonDecode(await utf8.decoder.bind(r).join()));}
     if(r.uri.path.endsWith('/sessions')) r.response.statusCode=201;
     r.response.headers.contentType=ContentType.json;
     r.response.write(jsonEncode(r.method=='GET'?[{'id':'pi','name':'Pi'}]:{'id':'sid'}));
     await r.response.close();
   });
 }
 Future<void> close() async {
   for(final p in peers){await p.close();}
   await server.close(force:true);
 }
}

Future<void> _wire() async {
 final service=_LocalServer();await service.start();
 try {
   final client=service.client;final persona=(await client.personas()).single;
   check(persona.id=='pi' && persona.name=='Pi','personas is a list');
   final room=await client.create('pi',{'title':'Demo','media_key':'safe','media_type':'movie'},'quiet');
   final socket=await client.openRoom(room);socket.listen((_){});await socket.close();
   await client.end(room,completed:false);
   check(service.safe,'bad auth');
   check(service.requests.join(',')=='GET /api/v1/personas,POST /api/v1/watch/sessions,GET /ws/v1/watch/room/sid,POST /api/v1/watch/sessions/sid/end','wrong path');
   final start=service.bodies.first;
   check(start.length==4 && start['client_type']=='webhtv_pc' && start['persona_id']=='pi' && start['media_ref']['title']=='Demo' && start['proactive_mode']=='quiet','create body');
   check(service.bodies.last['status']=='abandoned' && !jsonEncode(service.bodies).contains('fixture-token'),'end body');
 } finally {await service.close();}
}

Future<void> _watchHints() async {
  final s = _LocalServer();
  await s.start();
  var playback = CompanionPlayback(
    title: 'Pilot', episodeLabel: '第三集 雨夜', episodeIndex: 2, isTv: true, episode: 3,
    positionMs: 16100, durationMs: 80000, isPlaying: false,
    viewerComments: const [
      (atMs: 1099, text: 'past'), (atMs: 1100, text: '边界'),
      (atMs: 16000, text: '  回头  '), (atMs: 16100, text: '回头'),
      (atMs: 16101, text: 'future'), (atMs: 16100, text: 'token=unsafe'),
    ],
  );
  final w = CompanionSession(read: () => playback);
  try {
    check(playback.mediaRef['episode_label'] == '第三集 雨夜', 'missing title');
    check(!jsonEncode(playback.snapshot).contains('回头'), 'comments in MCP');
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    check(!jsonEncode(s.received).contains('matched_danmaku'), 'default not off');
    await w.stop();
    s.received.clear();
    await w.start(s.client, 'pi', shareDanmaku: true);
    await s.untilWindows(1);
    final data = s.received.first['payload'];
    final window = data['matched_danmaku'];
    check(window['media_key'] == playback.mediaKey && jsonEncode(window['items']) ==
        '[{"at_ms":1100,"text":"边界"},{"at_ms":16100,"text":"回头"}]', 'viewer window');
    check(!jsonEncode(data['media_ref']).contains('回头'), 'viewer in persistent metadata');
    playback = _sample(episode: 3);
    await w.tick();
    check(!w.active && !w.shareDanmaku, 'new key should reset sharing');
    s.received.clear();
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    check(!jsonEncode(s.received).contains('matched_danmaku'), 'consent inherited');
  } finally {
    await w.stop();
    await s.close();
  }
}

Future<void> _projection() async {
  final playback=CompanionPlayback(title:'Pilot',episodeLabel:'E3',positionMs:150000,durationMs:200000,isPlaying:true,episodeIndex:2,isTv:true,tmdbId:18,season:2,episode:3, cues:[
   const SrtCue(index:1,startMs:1000,endMs:29999,text:'old'),
   for(var n=0;n<31;n++) SrtCue(index:n,startMs:140000+n,endMs:149970+n,text:'cue$n'),
   const SrtCue(index:32,startMs:148000,endMs:150001,text:'future'),
   const SrtCue(index:33,startMs:148000,endMs:149999,text:'https://private.invalid'),
  ]);
  final media=playback.mediaRef;
  check(media['season']==2 && media['episode']==3 && media['tmdb_id']==18 && media['media_type']=='tv' && !media.containsKey('source_ref'),'wrong episode identity');
  final snapshot=playback.snapshot;
  final cues=snapshot['cues'] as List;
  check(snapshot.length==6 && snapshot['episode_label']=='E3' && cues.length==30 && cues.first['text']=='cue1' && cues.last['text']=='cue30', 'end guard, max 30 and safe projection');
  final hidden=CompanionPlayback(title:'file:///private.invalid',episodeLabel:'C:/private.invalid',positionMs:150000,durationMs:0,isPlaying:false,episodeIndex:3,isTv:true,cues:[
   const SrtCue(index:1,startMs:2000,endMs:3000,text:'too old'),
   const SrtCue(index:2,startMs:149000,endMs:149990,text:'delayed'),
  ],delayMs:20);
  check(hidden.cues.isEmpty && !jsonEncode([hidden.snapshot,hidden.mediaRef]).contains('private.invalid') && hidden.mediaRef['media_key']!=media['media_key'],'leaked location or timeline');
}

CompanionPlayback _sample({int position=6000,int episode=1,bool playing=true,int? tmdbId,int? year})=>CompanionPlayback(
 title:'Test',episodeLabel:'E$episode',episodeIndex:episode-1,isTv:true,tmdbId:tmdbId,year:year,positionMs:position,durationMs:90000,isPlaying:playing,cues:const [SrtCue(index:1,startMs:3000,endMs:6000,text:'safe'),SrtCue(index:2,startMs:6150,endMs:6200,text:'future')]);

CompanionFrame _frame(int grey)=>CompanionFrame(jpeg:Uint8List.fromList([255,216,grey,255,217]),luma:List.filled(64,grey));

Future<void> _advancingCapture() async {
  final s = _LocalServer();
  await s.start();
  var sample = _sample();
  var now = DateTime.utc(2026);
  var grey = 10;
  final w = CompanionSession(read: () => sample, clock: () => now, capture: () async {
    sample = _sample(position: 6250);
    return _frame(grey);
  });
  void checkBatch() {
    check(s.received.take(3).map((e) => e['type']).join(',') ==
        'watch.state,watch.subtitle_window,watch.keyframe', 'wrong capture order');
    final batch = s.received.take(3).map((e) => e['payload']).toList();
    check(batch.length == 3 && batch.every((p) => p['position_ms'] == 6000),
        'mixed playback times: ${batch.map((p) => p["position_ms"])}');
    final cues = batch[1]['cues'];
    check(cues is List && cues.length == 1 && cues.single['text'] == 'safe',
        'expected exactly the cue finished at capture start');
  }
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    s.received.clear();
    now = now.add(const Duration(seconds: 6));
    grey = 180;
    sample = _sample();
    await w.tick();
    await s.untilType('watch.keyframe');
    checkBatch();
    s.received.clear();
    sample = _sample();
    check(await w.ask('at 6000?'), 'cannot ask');
    await s.untilType('chat.send');
    checkBatch();
  } finally {
    await w.stop();
    await s.close();
  }
}

Future<void> _filmDetailsProjection() async {
  final movie = CompanionPlayback(title: 'Fixture', isTv: false, tmdbId: 18,
      episodeIndex: -1, year: 2004, positionMs: 0, durationMs: 90000, isPlaying: false);
  final longLabel = List.filled(46, '甲').join();
  final cached = <String, Object?>{
    'id': 18, 'title': 'Fixture', 'release_date': '2004-01-01',
    'vote_average': 8.25, 'overview': 'private plot', 'homepage': 'https://private.invalid',
    'credits': {
      'cast': [
        {'name': 'https://private.invalid', 'character': 'ignored'},
        {'name': 'x-private.invalid/save', 'character': 'ignored'},
        {'name': '0123456789abcdef0123456789abcdef'},
        {'name': longLabel, 'character': longLabel, 'profile_path': '/private.jpg'},
        {'name': '演员甲', 'character': 'Bearer private-secret'},
        for (var i = 0; i < 15; i++) {'name': '演员 $i', 'character': '配角 $i'},
      ],
      'crew': [
        for (var i = 0; i < 6; i++) {'name': '导演 $i', 'job': 'Director'},
        for (var i = 0; i < 6; i++) {'name': '编剧 $i', 'job': 'Screenplay'},
        {'name': '摄影师', 'job': 'Director of Photography'},
      ],
    },
  };
  final result = companionFilmDetails(movie, cached)!;
  final cast = result['cast'] as List<Map<String, String>>;
  check(result.keys.join(',') == 'media_type,tmdb_id,year,cast,directors,writers,rating' &&
      result['media_type'] == 'movie' && result['tmdb_id'] == 18 && result['year'] == 2004 &&
      result['rating'] == 8.25 && cast.length == 12 &&
      (result['directors'] as List).length == 4 && (result['writers'] as List).length == 4,
      'wrong film field whitelist or count caps');
  check(cast.first['name']!.runes.length == 45 && cast.first['role']!.runes.length == 45 &&
      cast[1]['name'] == '演员甲' && !cast[1].containsKey('role') &&
      !RegExp(r'private|https|0123456789|摄影师').hasMatch(jsonEncode(result)), 'unsafe credit label');
  check(companionFilmDetails(movie, {...cached, 'id': 19}) == null &&
      companionFilmDetails(movie, {...cached, 'media_type': 'tv'}) == null &&
      companionFilmDetails(movie, {...cached, 'release_date': '2005-01-01'}) == null &&
      companionFilmDetails(movie, {'id': 18, 'title': 'Fixture', 'vote_average': 10.1}) == null &&
      companionFilmDetails(movie, null) == null, 'incompatible cache was attached');
  final tv = _sample(tmdbId: 18, year: 2004);
  final show = companionFilmDetails(tv, {
    'id': 18, 'name': 'Fixture', 'vote_average': double.nan,
    'aggregate_credits': {
      'cast': [{'name': '演员乙', 'roles': [{'character': '主角'}]}],
      'crew': [{'name': '编剧乙', 'jobs': [{'job': 'Teleplay'}]}],
    },
  });
  check(jsonEncode(show) == '{"media_type":"tv","tmdb_id":18,'
      '"cast":[{"name":"演员乙","role":"主角"}],"writers":["编剧乙"]}',
      'TV aggregate roles, optional year, or rating handling');
}

Future<void> _mainFirstTiming() async {
  final server = _LocalServer();
  await server.start();
  final changes = StreamController<void>.broadcast();
  final logs = <String>[];
  final w = CompanionSession(read: () => _sample(playing: false),
      capture: () async => _frame(40), diagnostic: logs.add,
      onUpdate: () => changes.add(null));
  try {
    await w.start(server.client, 'pi');
    await server.untilWindows(1);
    // A verified partial may precede the first text from the main model.
    for (final value in const <Object?>[5250, null, '5250', -2]) {
      server.received.clear();
      logs.clear();
      check(await w.ask('这部电影的导演是谁？'), 'cannot ask timing question');
      await server.untilType('chat.send');
      final done = changes.stream.firstWhere((_) => !w.busy);
      server.emit('chat.done', {
        'turn_id': server.received.last['id'], 'full_text': 'private reply',
        'film_timing': {
          'main_ms': 48, if (value != null) 'main_first_ms': value,
          'first_ms': 5002, 'total_ms': 5262, 'extra': 'private data',
        },
      });
      await done.timeout(const Duration(seconds: 2));
      final line = logs.singleWhere((l) => l.startsWith('done '));
      final field = value == 5250 ? ' film_main_first_ms=5250' : '';
      check(line.endsWith(' film_main_ms=48$field film_first_ms=5002 film_total_ms=5262'),
          'missing main first text timing or logged an invalid field');
      check(!logs.join().contains('private'), 'unsafe timing log');
    }
  } finally {
    await w.stop();
    await changes.close();
    await server.close();
  }
}

Future<void> _terminalWithoutPlayback() async {
  final s = _LocalServer();
  await s.start();
  CompanionPlayback playback() => _sample(playing: false, tmdbId: 18, year: 2004);
  CompanionPlayback? sample = playback();
  var lookups = 0;
  final logs = <String>[];
  var now = DateTime.utc(2026);
  void advance(int ms) => now = now.add(Duration(milliseconds: ms));
  final changes = StreamController<void>.broadcast();
  final w = CompanionSession(read: () => sample, capture: () async => _frame(40),
      diagnostic: logs.add, clock: () => now,
      episodeOverview: (_) => 'private episode plot',
      cachedFilmDetail: (_) {
        if (++lookups > 1) return null;
        return {'id': 18, 'name': 'Fixture', 'first_air_date': '2004-01-01',
          'overview': 'private plot', 'vote_average': 8.0};
      },
      onUpdate: () => changes.add(null));
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    check(await w.ask('这部电影的导演是谁？'), 'cannot ask');
    await s.untilType('chat.send');
    final first = s.received.last['id'] as String;
    final sentDetails = s.received.last['payload'];
    check(lookups == 1 && jsonEncode(sentDetails['film_details']) ==
        '{"media_type":"tv","tmdb_id":18,"year":2004,"rating":8.0}' &&
        !sentDetails.containsKey('episode_overview') &&
        s.received.where((e) => e['type'] != 'chat.send').every((e) =>
            !e['payload'].containsKey('film_details')), 'metadata-only wire payload');
    const waiting = '本地资料还不能确认，正在等模型核对…';
    void status(String id) => s.emit('chat.status', {
      'turn_id': id, 'stage': 'film_wait', 'text': 'private hint',
    });
    final blank = changes.stream.firstWhere((_) => w.reply == ' ');
    status('other');
    s.emit('chat.delta', {'turn_id': first, 'delta': ' '});
    await blank;
    check(w.visionNotice.isEmpty && !logs.any((l) => l.startsWith('first ')),
        'wrong turn or blank counted as text');
    final hint = changes.stream.firstWhere((_) => w.visionNotice.isNotEmpty);
    status(first);
    await hint;
    check(w.visionNotice == waiting && w.reply == ' ' && w.messages.length == 1,
        'wait notice used remote text or entered chat');
    advance(37);
    final text = changes.stream.firstWhere((_) => w.reply == ' 正');
    s.emit('chat.delta', {'turn_id': first, 'delta': '正'});
    await text;
    check(w.visionNotice.isEmpty && logs.contains('first seq=1 first_ms=37'),
        'first text missing or did not clear status');
    advance(13);
    status(first);
    final more = changes.stream.firstWhere((_) => w.reply == ' 正文');
    s.emit('chat.delta', {'turn_id': first, 'delta': '文'});
    await more;
    check(w.visionNotice.isEmpty, 'status replaced first text');
    sample = null;
    final done = changes.stream.firstWhere((_) => !w.busy);
    s.emit('chat.done', {'turn_id': first, 'full_text': 'ok', 'film_timing': {
      'lookup_ms': 4, 'main_ms': -1, 'main_first_ms': -1, 'first_ms': 21, 'total_ms': 30,
      'source': 'player', 'fallback': false, 'message': 'private output',
    }});
    await done.timeout(const Duration(seconds: 2));
    check(logs.where((l) => l.startsWith('first ')).length == 1 &&
        logs.contains('done seq=1 total_ms=50 film_lookup_ms=4 film_main_ms=-1 '
            'film_main_first_ms=-1 film_first_ms=21 film_total_ms=30 '
            'film_source=player film_fallback=false'),
        'duplicate first text or missing safe backend timings');
    sample = playback();
    s.received.clear();
    await w.tick();
    await s.untilWindows(1);
    check(w.reply == 'ok' && await w.ask('next'), 'recovery blocked after chat.done');
    await s.untilType('chat.send');
    final second = s.received.last['id'] as String;
    check(lookups == 1 && !s.received.last['payload'].containsKey('film_details'),
        'non-metadata question read or received cached film details');
    final vision = w.visionNotice;
    final nonEmpty = changes.stream.firstWhere((_) => w.reply == ' ');
    status(second);
    s.emit('chat.delta', {'turn_id': second, 'delta': ' '});
    await nonEmpty;
    check(vision.isNotEmpty && w.visionNotice == vision, 'film wait overwrote vision notice');
    advance(8);
    final finalOnly = changes.stream.firstWhere((_) => !w.busy);
    s.emit('chat.done', {'turn_id': second, 'full_text': 'private reply', 'film_timing': {
      'lookup_ms': '11', 'main_ms': -2, 'first_ms': 1.5, 'total_ms': true,
      'source': 'private source', 'fallback': 'true',
    }});
    await finalOnly;
    check(vision.isNotEmpty && logs.contains('first seq=2 first_ms=8') &&
        logs.contains('done seq=2 total_ms=8'), 'invalid timing fields or missing final-only first');
    check(![first, second, 'private', '正文', '导演'].any(logs.join().contains), 'unsafe log');

    s.received.clear();
    check(await w.ask('这部电影的导演是谁？'), 'cache miss blocked the question');
    await s.untilType('chat.send');
    final third = s.received.last['id'] as String;
    check(lookups == 2 && !s.received.last['payload'].containsKey('film_details'),
        'missing film details on the wire should be omitted');
    final waitingAgain = changes.stream.firstWhere((_) => w.visionNotice == waiting);
    status(third);
    await waitingAgain;
    final legacyDone = changes.stream.firstWhere((_) => !w.busy);
    s.emit('chat.done', {'turn_id': third});
    await legacyDone;
    check(w.visionNotice.isEmpty && logs.contains('done seq=3 total_ms=0') &&
        !logs.any((l) => l.startsWith('first seq=3 ')), 'legacy completion retained wait or counted empty text');

    s.received.clear();
    check(await w.ask('这部电影的导演是谁？'), 'next metadata turn after legacy completion');
    await s.untilType('chat.send');
    final waitBeforeSwitch = changes.stream.firstWhere((_) => w.visionNotice == waiting);
    status(s.received.last['id'] as String);
    await waitBeforeSwitch;
    advance(12);
    sample = _sample(episode: 2, playing: false, tmdbId: 18, year: 2004);
    await w.tick();
    check(!w.busy && w.visionNotice.isEmpty && logs.contains('cancel seq=4 total_ms=12'),
        'new episode retained wait status or turn timing');
  } finally {
    await w.stop();
    await changes.close();
    await s.close();
  }
}

Future<void> _turnErrors() async {
  final s = _LocalServer();
  await s.start();
  final changes = StreamController<void>.broadcast();
  final w = CompanionSession(read: () => _sample(playing: false),
      capture: () async => _frame(40), onUpdate: () => changes.add(null));
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    check(await w.ask('now?'), 'cannot ask');
    await s.untilType('chat.send');
    final id = s.received.last['id'] as String;
    final fid = s.received.singleWhere((e) => e['type'] == 'watch.keyframe')['id'];
    final observed = changes.stream.firstWhere((_) => !w.busy || w.reply == 'first');
    s.emit('error', {'code': 'watch_failed'});
    s.emit('error', {'code': 'tts_error'});
    s.emit('error', {'code': 'chat_failed', 'turn_id': id, 'watch_session_id': 'other'});
    s.emit('error', {'code': 'chat_failed', 'turn_id': 'old'});
    s.emit('watch.vision', {'frame_id': fid, 'position_ms': 6000, 'status': 'ready', 'has_description': true});
    s.emit('chat.delta', {'turn_id': id, 'delta': 'first'});
    await observed;
    check(w.busy && w.error == null && w.visionNotice.contains('已识别画面'),
        'late error cancelled the active question');
    final failed = changes.stream.firstWhere((_) => !w.busy);
    s.emit('error', {'code': 'chat_failed', 'turn_id': id, 'message': 'private'});
    await failed;
    check(w.error != null && !w.error!.contains('private') && await w.ask('again'),
        'matching failure did not release this turn');
  } finally {
    await w.stop();
    await changes.close();
    await s.close();
  }
}

Future<void> _overlappingHeartbeat() async {
  final s = _LocalServer();
  await s.start();
  var calls = 0;
  var time = DateTime.utc(2026);
  final delayed = Completer<CompanionFrame?>();
  final changes = StreamController<void>.broadcast();
  final w = CompanionSession(read: () => _sample(), clock: () => time,
      capture: () async => ++calls == 2 ? await delayed.future : _frame(10),
      onUpdate: () => changes.add(null));
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    s.received.clear();
    time = time.add(const Duration(seconds: 6));
    final heartbeat = w.tick();
    check(calls == 2 && await w.ask('now?'), 'no capture overlap');
    await s.untilType('chat.send');
    final done = changes.stream.firstWhere((_) => !w.busy);
    s.emit('chat.done', {'turn_id': s.received.last['id'], 'full_text': 'ok'});
    await done;
    delayed.complete(_frame(220));
    await heartbeat;
    await w.stop();
    check(s.received.map((m) => m['type']).join(',') ==
        'watch.state,watch.subtitle_window,watch.keyframe,chat.send', 'late sample overwritten turn');
  } finally {
    await w.stop();
    await changes.close();
    await s.close();
  }
}

Future<void> _visionReceipt() async {
  final s = _LocalServer();
  await s.start();
  final changes = StreamController<void>.broadcast();
  final w = CompanionSession(
    read: () => _sample(playing: false),
    capture: () async => _frame(50),
    onUpdate: () => changes.add(null),
  );
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    var previous = 'unrelated';
    Future<String> turn(Map<String, Object>? report) async {
      s.received.clear();
      check(await w.ask('Which line?'), 'cannot ask');
      await s.untilType('chat.send');
      final frame = s.received.singleWhere((e) => e['type'] == 'watch.keyframe');
      final frameId = frame['id'] as String;
      check(w.visionNotice.contains('正在识别'), 'claimed success before receipt');
      s.emit('watch.vision', {'frame_id': frameId, 'position_ms': 5999, 'status': 'ready',
        'has_description': true, 'subtitle_source': 'hard'});
      s.emit('watch.vision', {'frame_id': previous, 'position_ms': 6000, 'status': 'ready',
        'has_description': true, 'subtitle_source': 'hard'});
      s.emit('watch.vision', {'frame_id': frameId, 'position_ms': 6000, 'status': 'ready',
        'has_description': true, 'watch_session_id': 'other'});
      if (report != null) {
        s.emit('watch.vision', {'frame_id': frameId, 'position_ms': 6000, ...report});
      }
      final done = changes.stream.firstWhere((_) => !w.busy);
      s.emit('chat.done', {'turn_id': s.received.last['id'], 'full_text': 'ok'});
      await done;
      previous = frameId;
      return w.visionNotice;
    }
    final local = await turn({'status': 'unavailable', 'subtitle_source': 'hard', 'local_ocr': true});
    check(local.contains('本机') && local.contains('硬字幕') && local.contains('未配置视觉模型'), 'local OCR is not scene recognition');
    final fast = await turn({'status': 'ready', 'has_description': false,
        'subtitle_source': 'hard', 'local_ocr': true});
    check(fast == '本机已读到硬字幕', 'local win was misreported as an empty scene');
    final scene = await turn({'status': 'ready', 'has_description': true, 'subtitle_source': 'none'});
    check(scene.contains('已识别画面') && scene.contains('未读到字幕'), 'confusing scene with subtitle');
    final both = await turn({'status': 'ready', 'has_description': true, 'subtitle_source': 'hard'});
    check(both.contains('已识别画面') && both.contains('已读到硬字幕'), 'missing vision success');
    final imported = await turn({'status': 'timeout', 'subtitle_source': 'imported'});
    check(imported.contains('超时') && imported.contains('导入字幕'), 'imported cue not distinguished');
    for (final item in {'unavailable': '未配置视觉模型', 'empty': '未识别到', 'failed': '失败'}.entries) {
      final notice = await turn({'status': item.key, 'error': 'private'});
      check(notice.contains(item.value) && !notice.contains('private'), 'untrusted failure text');
    }
    check((await turn(null)).contains('未收到'), 'old server or late receipt claimed as ready');
    w.seek();
    check(w.visionNotice.isEmpty, 'seek retained old receipt');
  } finally {
    await w.stop();
    await changes.close();
    await s.close();
  }
}

Future<void> _pendingVision() async {
  final s = _LocalServer();
  await s.start();
  final w = CompanionSession(read: () => _sample(), capture: () async => _frame(64));
  try {
    await w.start(s.client, 'pi');
    await s.untilWindows(1);
    s.received.clear();
    check(await w.ask('What is written?'), 'question refused');
    await s.untilType('chat.send');
    final turn = s.received.last['id'];
    await w.tick();
    await w.stop(); // close flushes the socket so even a late extra state is visible
    check(s.received.last['id'] == turn && s.received.where((m) => m['type'] == 'watch.state').length == 1,
      'heartbeat replaced an in-flight question frame');
  } finally {
    await w.stop();
    await s.close();
  }
}

Future<void> _conversation() async {
 final s=_LocalServer();await s.start();
 var playback=_sample();
 final controls=<int>[];
 final updated=StreamController<void>.broadcast();
 final watch=CompanionSession(read:()=>playback,capture:()async=>_frame(25),onUpdate:()=>updated.add(null),pause:()async{controls.add(0);},rewind:(ms)async{controls.add(ms);});
 try {
   await watch.start(s.client,'pi');
   await s.untilType('watch.subtitle_window');
   s.received.clear();
   check(await watch.ask('Who?'),'question refused');
   await s.untilType('chat.send');
   final items=s.received;
   check(items.map((e)=>e['type']).join(',')=='watch.state,watch.subtitle_window,watch.keyframe,chat.send','no baseline upload or interleaved updates');
   check(items.every((e)=>e['id'] is String && e['ts'] is num && e['payload']['watch_session_id']=='sid'),'wire envelope');
   final stateIndex=items.lastIndexWhere((e)=>e['type']=='watch.state');
   check(items[stateIndex]['payload']['position_ms']==6000 && items[stateIndex]['payload']['is_playing']==true && items[stateIndex]['payload']['duration_ms']==90000 && items[stateIndex+1]['payload']['cues'].single['text']=='safe','bad playback');
   final frame=items[items.length-2]['payload'];
   check(frame['reason']=='user_ask' && frame['position_ms']==6000 && frame['image_base64']==base64Encode(_frame(25).jpeg) && frame['frame_hash'].isNotEmpty && frame['diff_score'] is num,'frame encoding');
   final turn=items.last['id'];
   check(items.last['payload']['text']=='Who?' && items.last['payload']['request_tts']==false,'chat payload');
   Future<void> emit(String type,Map<String,Object> fields) async {
     final change=updated.stream.first;
     s.emit(type,fields);await change;
   }
   s.emit('avatar.command',{'turn_id':'old','emotion':'sleepy'});
   await emit('avatar.command',{'turn_id':turn,'emotion':'happy'});
   check(watch.emotion == 'happy' && watch.burstSerial == 0, 'avatar or stream before final');
   s.emit('chat.delta',{'turn_id':'other','delta':'old'});
   await emit('chat.delta',{'turn_id':turn,'delta':'Fir'});
   check(watch.reply=='Fir' && watch.busy,'invalid delta');
   await emit('chat.done',{'turn_id':turn,'full_text':'First'});
   check(watch.reply=='First' && !watch.busy,'missing final');
   check(watch.burstText == 'First' && watch.burstSerial == 1, 'missing final burst');
   await emit('danmaku.push',{'text':'Look!','playback_ms':6000});
   check(watch.burstText == 'Look!' && watch.burstSerial == 2, 'missing reaction burst');
   check(watch.reaction=='Look!','proactive reply');
   await emit('watch.control_suggestion',{'action':'pause','reason':'read'});
   check(controls.isEmpty,'auto pause');
   final pause=watch.suggestion!;await watch.confirm(pause);await watch.confirm(pause);
   check(controls.join(',')=='0','exactly one pause');
   await emit('watch.control_suggestion',{'action':'seek_relative','delta_ms':-2000,'reason':'look'});
   await watch.confirm(watch.suggestion!);
   check(controls.join(',')=='0,2000','confirm rewind');
   await emit('watch.control_suggestion',{'action':'pause','reason':'another'});
   final stale=watch.suggestion!;playback=_sample(episode:2);await watch.tick();await watch.confirm(stale);
   check(!watch.connected && watch.reply.isEmpty && watch.reaction.isEmpty && controls.length==2,'stale episode');
   check(s.bodies.last['status']=='abandoned','episode not ended');
 } finally {await watch.stop();await updated.close();await s.close();}
}

Future<void> _changes() async {
 final s=_LocalServer();await s.start();
 var seconds=0, calls=0, grey=10;var playing=true;
 final w=CompanionSession(read:()=>_sample(position:6000+1000*seconds,playing:playing),clock:()=>DateTime.utc(2026).add(Duration(seconds:seconds)),capture:()async{calls++;return _frame(grey);});
 try {
   await w.start(s.client,'pi');
   grey=130;seconds=1;await w.tick();
   check(calls==1,'capture not throttled');
   seconds=6;await w.tick();await s.untilType('watch.keyframe');
   seconds=12;grey=132;await w.tick();
   seconds=18;grey=230;await w.tick();
   seconds=24;grey=130;await w.tick();
   seconds=30;playing=false;await w.tick();await s.untilWindows(7);
   final frames=s.received.where((e)=>e['type']=='watch.keyframe').map((e)=>e['payload']).toList();
   check(calls==5 && frames.length==2 && frames.first['position_ms']==12000 && frames.last['position_ms']==24000 && frames.every((f)=>f['reason']=='change' && f['frame_hash'].length==64),'unexpected frame sample');
   check(s.received.last['payload']['position_ms']==36000,'pause not synchronized');
 } finally {await w.stop();await s.close();}
}

Future<void> _seek() async {
 final s=_LocalServer();await s.start();
 final delayed=Completer<CompanionFrame?>();var sample=_sample();var count=0;
 final lost=Completer<void>();late CompanionSession w;
 w=CompanionSession(read:()=>sample,capture:()async=>++count==2?await delayed.future:_frame(28),onUpdate:(){if(w.error!=null&&!w.connected&&!lost.isCompleted)lost.complete();});
 try {
   await w.start(s.client,'pi');await s.untilWindows(1);
   final question=w.ask('obsolete');check(!await w.ask('duplicate'),'simultaneous turns');
   w.seek();sample=_sample(position:2000);delayed.complete(_frame(222));
   check(!await question,'stale question accepted');
   await w.tick();await s.untilWindows(2);
   check(s.peers.length==2 && s.received.every((e)=>!['watch.keyframe','chat.send'].contains(e['type'])) && s.received.last['payload']['cues'].isEmpty,'old timeline leaked');
   await w.ask('current');await s.untilType('chat.send');
   final turn=s.received.last['id'];w.seek();await w.tick();await s.untilWindows(4);
   s.emit('chat.done',{'turn_id':turn,'full_text':'stale'});
   await s.peers.last.close();await lost.future;await w.tick();
   check(!w.connected && !w.busy && w.reply.isEmpty && s.peers.length==3 && s.received.where((e)=>e['type']=='chat.send').length==1,'automatically reconnected or replayed');
 } finally {await w.stop();await s.close();}
}

Future<void> _degraded() async {
 final s=_LocalServer();await s.start();
 final w=CompanionSession(read:()=>_sample(playing:false),capture:()async=>throw UnsupportedError('video'));
 try {
   await w.start(s.client,'pi');await s.untilWindows(1);s.received.clear();
   check(await w.ask('这首诗是什么'),'degraded question blocked');await s.untilType('chat.send');
   check(s.received.last['payload']['parallel_fallback']==true, 'no fallback after failed capture');
   check(w.frameUnavailable && s.received.map((e)=>e['type']).join(',')=='watch.state,watch.subtitle_window,chat.send','missing fallback');
   await w.stop(completed:true);await w.stop();
   check(!w.busy && !w.connected && s.bodies.length==2 && s.bodies.last['status']=='completed','incorrect completion');
 } finally {await w.stop();await s.close();}
}
