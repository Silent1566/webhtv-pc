import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'client.dart';
import 'film_details.dart';
import 'film_router.dart';
import 'subtitle_sampler.dart';
import 'work_guard.dart';
import 'playback.dart';

/// The optional strip is a separate, local-only OCR input, never a vision frame.
final class CompanionFrame {
 const CompanionFrame({required this.jpeg,required this.luma,this.strip});
 final Uint8List jpeg;
 final List<int> luma;
 final ({int width, Uint8List gray})? strip;
}

final class CompanionSuggestion {
 CompanionSuggestion._(this.reason, this.rewindMs);
 final String reason;
 // Null is pause. The protocol only permits a negative relative seek here.
 final int? rewindMs;
}

/// A REST session belongs to one episode. A socket belongs to just one timeline:
/// v1 proactive messages have a room id but no turn id or seek generation.
final class CompanionSession {
 CompanionSession({required this.read, this.capture,this.diagnostic,this.workGuard,this.episodeOverview,this.cachedFilmDetail,this.onUpdate,this.pause,this.rewind,DateTime Function()? clock}):clock=clock??DateTime.now;
 final void Function(String message)? diagnostic;
 // Fixed labels, booleans and counts only. Never pass through server-supplied text.
 void _log(String message) {
   try { diagnostic?.call(message); } catch (_) { /* Logging is optional. */ }
 }
 final WorkGuard? workGuard;
 final String? Function(CompanionPlayback)? episodeOverview;
 final Map<String, Object?>? Function(CompanionPlayback)? cachedFilmDetail;
 bool _guard = false;
 bool get spoilerGuard => _guard;
 bool _typing = false;
 String _subject = '';
 String? _quote;
 final messages = <({String id, String text, bool mine, bool live})>[];

 String? get quoteText {
   for (final m in messages) {
     if (m.id == _quote && !m.mine) return m.text;
   }
   return null;
 }

 void selectQuote(String? id) {
   if (busy) return;
   _quote = messages.any((m) => !m.mine && m.id == id) ? id : null;
   onUpdate?.call();
 }

 void _remember(String id, String text, {bool mine = false, bool live = false}) {
   if (text.trim().isEmpty) return;
   messages.add((id: id, text: text, mine: mine, live: live));
   while (messages.length > 48) {
     if (messages.removeAt(0).id == _quote) _quote = null;
   }
 }

 void setTyping(bool typing) {
   if (_typing == typing) return;
   _typing = typing;
   if (connected) {
     try {
       _send('watch.typing', {'typing': typing});
     } catch (_) { _lost(_generation); }
   }
 }

 void setSpoilerGuard(bool enabled) {
   if (busy || enabled == _guard) return;
   final p = read();
   if (p == null || p.mediaKey != _key) return;
   _guard = enabled;
   _resetDialogue();
   error = workGuard?.save(p, enabled) == false
       ? '本次已切换，未能保存这部作品的偏好。' : null;
   onUpdate?.call();
   if (connected) unawaited(tick());
 }

 void _resetDialogue() {
   _quote = null;
   _subject = question = reply = reaction = burstText = '';
   history.clear();
   messages.clear();
 }

 final CompanionPlayback? Function() read;
 final Future<CompanionFrame?> Function()? capture;
 final Future<void> Function()? pause;
 final Future<void> Function(int milliseconds)? rewind;
 final DateTime Function() clock;
 void Function()? onUpdate;

 CompanionClient? _client;
 String? _room,_key,_persona,_turn;
 WebSocket? _socket;
 Timer? _ticker;
 int _generation=0,_serial=0;
 bool _ticking=false;
 DateTime? _lastSample;
 DateTime? _lastStripCheck;
 final _sampler = SubtitleSampler();
 List<int>? _previous;
 final _hashes=<String>{};
 bool get connected=>_socket!=null;
 bool get active=>_client!=null;
 bool get busy=>_turn!=null;
 bool _shareDanmaku = false;
 bool get shareDanmaku => _shareDanmaku;
 String emotion = 'neutral';
 int burstSerial = 0;
 String burstText = '';

 void _mood(Object? value) {
   const known = {'neutral','happy','amused','surprised','thinking','touched','annoyed','sleepy'};
   if (value is String && known.contains(value)) emotion = value;
 }

 void _burst(String text) {
   burstText = text.trim();
   burstSerial++;
 }

 bool frameUnavailable=false;
 ({String id, int position})? _pendingFrame;
 String visionNotice = '';
 static const _filmWaitNotice = '本地资料还不能确认，正在等模型核对…';
 int _turnSequence = 0;
 DateTime? _turnStarted;
 bool _hasFirstText = false;

 int _turnElapsed(DateTime start) {
   final ms = clock().difference(start).inMilliseconds;
   return ms < 0 ? 0 : ms;
 }

 void _clearFilmWait() {
   if (visionNotice == _filmWaitNotice) visionNotice = '';
 }

 void _firstText(Object? text) {
   final start = _turnStarted;
   if (start == null || _hasFirstText || text is! String || text.trim().isEmpty) return;
   _hasFirstText = true;
   _clearFilmWait();
   _log('first seq=$_turnSequence first_ms=${_turnElapsed(start)}');
 }

 void _finishTurnLog(String outcome, [Object? timing]) {
   final start = _turnStarted;
   _turnStarted = null;
   _hasFirstText = false;
   _clearFilmWait();
   if (start == null) return;
   final log = StringBuffer('$outcome seq=$_turnSequence total_ms=${_turnElapsed(start)}');
   if (timing is Map) {
     for (final key in const ['lookup_ms', 'main_ms', 'main_first_ms', 'first_ms', 'total_ms']) {
       final value = timing[key];
       if (value is int && value >= -1) log.write(' film_$key=$value');
     }
     final source = timing['source'];
     const sources = {'player', 'cache', 'notes', 'catalog', 'main', 'local', 'none'};
     if (sources.contains(source)) log.write(' film_source=$source');
     final fallback = timing['fallback'];
     if (fallback is bool) log.write(' film_fallback=$fallback');
   }
   _log(log.toString());
 }

 String? error;
 String reply='',reaction='',question='';
 CompanionSuggestion? suggestion;
 final history=<({String question,String reply})>[];

 Future<void> start(CompanionClient client,String persona,{bool shareDanmaku=false}) async {
   if(active)return;
   final p=read();
   if(p==null){error='请等播放器定位完成后再开始陪看';onUpdate?.call();return;}
   final generation=++_generation;
   _shareDanmaku = shareDanmaku;
   _guard = workGuard?.read(p) ?? false;
   _client=client;_persona=persona;_key=p.mediaKey;error=null;frameUnavailable=capture==null;
   try {
     final room=await client.create(persona,p.mediaRef,'balanced');
     if(generation!=_generation){await _end(client,room,false);return;}
     _room=room;
     // Check the caption region between scene checks. Ordinary state heartbeats stay at 3 s.
     _ticker = Timer.periodic(const Duration(milliseconds: 1500), (timer) {
       if (timer.tick.isEven || _checkStrips) unawaited(tick());
     });
     await tick();
   }catch(_){if(generation==_generation)await stop(message:'无法开始陪看，请检查本机地址和令牌');}
 }

 bool _checkStrips = false;
 Future<void> tick() async {
   if(_room==null || _ticking)return;
   final generation=_generation;
   _ticking=true;
   try {
     var p=read();
     if(p==null)return;
     if(p.mediaKey!=_key){await stop();return;}
     if(!connected){
       final socket=await _client!.openRoom(_room!);
       if(generation!=_generation){unawaited(_close(socket));return;}
       _socket=socket;
       socket.listen((raw){if(generation==_generation)_receive(raw);},onDone:()=>_lost(generation),onError:(Object _)=>_lost(generation),cancelOnError:true);
       onUpdate?.call();
       p=read();
       if(p==null)return;
       if(p.mediaKey!=_key){await stop();return;}
     }
     // A PC state starts a fresh server snapshot. A heartbeat must not
     // invalidate the frame the current question is still waiting for.
     if (busy) return;
     final captureEpoch = _serial;
     final now=clock();
     final canSample = p.isPlaying && capture != null;
     _checkStrips = canSample && !p.hasTextTrack;
     if (p.hasTextTrack) _sampler.reset();
     // Local region checks must not speed up scene uploads or move the luma baseline.
     final sceneDue = canSample && (_lastSample == null ||
         now.difference(_lastSample!) >= const Duration(seconds: 5));
     final stripDue = _checkStrips && (_lastStripCheck == null ||
         now.difference(_lastStripCheck!) >= const Duration(milliseconds: 1200));
     final sample = sceneDue || stripDue;
     if (sceneDue) _lastSample = now;
     if (stripDue) _lastStripCheck = now;
     final frame=sample?await _capture():null;
     if (generation != _generation || busy || captureEpoch != _serial) return;
     final current=read();
     if(current==null)return;
     if(current.mediaKey!=_key){await stop();return;}
     // Keep the subtitle cutoff at the instant the capture started.
     final sendSample = sample && current.isPlaying;
     _sync(sendSample ? p : current);
     if (sendSample && !busy) {
       if (stripDue && frame != null && !current.hasTextTrack) _captionSample(frame, p);
       if (sceneDue) _keyframe(frame, p.positionMs, ask: false);
     }
   }catch(_){_lost(generation);}finally{if(generation==_generation)_ticking=false;}
 }

 // Capture first, then enqueue the entire v1 batch synchronously. No timer or
 // seek can splice a different subtitle window between the state and the turn.
 Future<bool> ask(String text) async {
   final query=text.trim();
   if(!connected || busy || query.isEmpty)return false;
   final before=read();
   if(before==null){error='正在定位，请稍后再提问';onUpdate?.call();return false;}
   if(before.mediaKey!=_key){await stop();return false;}
   final generation=_generation;
   visionNotice = '';
   emotion='neutral';
   _turnSequence++;
   _turnStarted = clock();
   final id=_turn=_id();error=null;onUpdate?.call();
   final route = resolveFilm(query, previous: _subject,
       hasText: before.watchCues.isNotEmpty, currentText: before.currentText);
   final recent = messages.lastOrNull;
   final refer = route.followUp || RegExp(r'^(为什么|为啥|怎么说|什么意思|哪[个里]|真的吗|说说看|然后呢|是吗|怎么会|哪儿|没懂|你说呢|怎么了|再说说|对啊|嗯|哈哈)[？?！!。呢呀啊]*$').hasMatch(query);
   final anchor = _quote ?? (recent != null && recent.live && refer ? recent.id : null);
   final frame = route.needsFrame ? await _capture() : null;
   if(generation!=_generation || id!=_turn)return false;
   final current=read();
   if(current==null){_finishTurnLog('cancel');_turn=null;error='播放位置已变化，请重新提问';onUpdate?.call();return false;}
   if(current.mediaKey!=_key){await stop();return false;}
   try {
     // The second read only validates the timeline. Playback may have advanced.
     _sync(before);
     if (route.needsFrame) {
       _keyframe(frame, before.positionMs, ask: true,
           readScreenText: route.readScreenText);
     }
     final source = !before.hasTextTrack ? 'none' : before.realtime ? 'realtime' : 'track';
     final reason = !route.needsFrame ? 'none' : frameUnavailable ? 'unavailable' : 'user_ask';
     _log('ask source=$source cues=${before.watchCues.length} current=${before.currentText.isNotEmpty} frame=$reason seq=$_turnSequence');
     final details = route.intent == 'metadata' ? _filmDetails(before) : null;
     _send('chat.send', {
       'text': query, 'target_persona_id': _persona, 'request_tts': false,
       'intent': route.intent, if (anchor != null) 'reply_to': anchor,
       if (route.parallelFallback) 'parallel_fallback': true,
       'film_details': ?details,
       if (_overview(before, route.intent) case final overview?) 'episode_overview': overview,
     }, id:id);
     if (!route.followUp) _subject = query;
     _quote = null;
     _remember('q:$id', query, mine: true);
     if(question.isNotEmpty && reply.isNotEmpty){history.add((question:question,reply:reply));if(history.length>20)history.removeAt(0);}
     question=query;reply='';onUpdate?.call();return true;
   }catch(_){_lost(generation);return false;}
 }

 void _sync(CompanionPlayback p){
   _send('watch.state', {
     'media_ref':p.mediaRef, ...p.state,
     'spoiler_guard': _guard, 'typing': _typing, 'user_turn': busy,
     if (_shareDanmaku && p.viewerItems.isNotEmpty)
       'matched_danmaku': {'media_key':p.mediaKey, 'items':p.viewerItems},
   });
   _send('watch.subtitle_window',{'position_ms':p.positionMs,'cues':p.watchCues});
 }

 Future<CompanionFrame?> _capture() async {
   try {return await capture?.call().timeout(const Duration(milliseconds:1200));}catch(_){return null;}
 }

 void _captionSample(CompanionFrame frame, CompanionPlayback p) {
   final strip = frame.strip;
   if (strip == null || !_sampler.accept(strip.width, strip.gray, p.positionMs)) return;
   _send('watch.subtitle_sample', {
     'position_ms': p.positionMs, 'width': strip.width,
     'height': strip.gray.length ~/ strip.width, 'gray8': base64Encode(strip.gray),
   });
 }

 Map<String, Object>? _filmDetails(CompanionPlayback p) {
   if ((p.tmdbId ?? 0) <= 0) return null;
   try {
     return companionFilmDetails(p, cachedFilmDetail?.call(p));
   } catch (_) { return null; }
 }

 String? _overview(CompanionPlayback p, String intent) {
   if (_guard || intent == 'visual' || intent == 'chat' || intent == 'metadata') return null;
   try {
     final text = episodeOverview?.call(p)?.trim();
     if (text == null || text.isEmpty) return null;
     return String.fromCharCodes(text.runes.take(512));
   } catch (_) { return null; }
 }

 void _keyframe(CompanionFrame? frame,int position,{required bool ask, bool readScreenText = false}){
   final missing=frame==null || frame.luma.length!=64 || frame.jpeg.isEmpty || frame.jpeg.length>2*1024*1024;
   if(frameUnavailable!=missing){frameUnavailable=missing;onUpdate?.call();}
   if (missing) {
     if (ask) visionNotice = '本次未取到视频画面，仅使用进度和已播字幕。';
     return;
   }
   final last=_previous;
   _previous=frame.luma;
   // A first observation is a local baseline, not a scene change.
   if(last==null && !ask)return;
   var distance=0;
   if(last!=null){for(var i=0;i<64;i++){distance+=(last[i]-frame.luma[i]).abs();}}
   final score=distance/(64*255);
   if(!ask && score<0.08)return;
   final hash=sha256.convert(frame.jpeg).toString();
   if(!ask && _hashes.contains(hash))return;
   _hashes.add(hash);if(_hashes.length>128)_hashes.remove(_hashes.first);
   _lastSample=clock();
   final frameId = _id();
   if (ask) {
     _pendingFrame = (id: frameId, position: position);
     visionNotice = '正在识别提问时的画面…';
   }
   _send('watch.keyframe', {
     'position_ms': position, 'image_base64': base64Encode(frame.jpeg),
     'frame_hash': hash, 'diff_score': score, 'reason': ask ? 'user_ask' : 'change',
     if (ask && readScreenText) 'read_screen_text': true,
   }, id: frameId);
   if (!ask) _log('frame=change');
 }

 String _id()=>'pc-${clock().microsecondsSinceEpoch}-${++_serial}';
 void _send(String type, Map<String,Object?> payload,{String? id}){
   _socket!.add(jsonEncode({'type':type,'id':id??_id(),'ts':clock().millisecondsSinceEpoch/1000,'payload':{'watch_session_id':_room,...payload}}));
 }

 void _finishVision() {
   if (_pendingFrame != null) {
     visionNotice = '未收到本次识图结果，请确认影伴已更新。';
     _log('vision=no_receipt');
     _pendingFrame = null;
   }
 }

 // Only the matching frame may report a result. The same paused position can
 // belong to many questions; never display text supplied by a provider here.
 bool _receiveVision(Map body) {
   final pending = _pendingFrame;
    if (pending == null || body['frame_id'] != pending.id ||
        body['position_ms'] != pending.position) {
      return false;
    }
   final scene = switch (body['status']) {
     'ready' => body['has_description'] == true ? '已识别画面' : '无画面描述',
     'unavailable' => '未配置视觉模型',
     'timeout' => '画面识别超时',
     'failed' => '画面识别失败',
     'empty' => '未识别到画面内容',
     'duplicate' => '本次未重新识别',
     _ => null,
   };
   if (scene == null) return false;
   final subtitle = switch (body['subtitle_source']) {
     'hard' => body['local_ocr'] == true ? '本机已读到硬字幕' : '已读到硬字幕',
     'imported' => '使用导入字幕',
     'none' => '未读到字幕',
     _ => '字幕状态未知',
   };
   visionNotice = body['status'] == 'ready' && body['has_description'] != true &&
           body['subtitle_source'] == 'hard'
       ? subtitle
       : '$scene · $subtitle';
   _log('vision=$scene subtitle=$subtitle');
   _pendingFrame = null;
   return true;
 }

 void _receive(Object? raw){
   if(raw is! String || raw.length>1024*1024)return;
   final Object? event;try{event=jsonDecode(raw);}on FormatException{return;}
   if(event is! Map)return;
   final body=event['payload'];if(body is! Map)return;
   if(body['watch_session_id']!=null && body['watch_session_id']!=_room)return;
   if(body['persona_id']!=null && body['persona_id']!=_persona)return;
   if(event['type']=='error'){
     // Watch updates can fail asynchronously, even after a new question.
     if (!busy || body['turn_id'] != _turn) return;
     _finishTurnLog('error');
     _finishVision();
     error='影伴未能处理请求，请稍后手动重试';_turn=null;onUpdate?.call();return;
   }
   if(body['watch_session_id']!=_room || body['watch_session_id']==null)return;
   // The socket generation and turn/frame IDs still identify replies while
   // the player is temporarily unavailable. Only live reactions need a position.
   final current = read();
   if (current != null && current.mediaKey != _key) return;
   switch(event['type']){
     case 'avatar.command' when busy && body['turn_id']==_turn:
       _mood(body['emotion']);
     case 'watch.vision' when busy:
       if (!_receiveVision(body)) return;
     case 'chat.status' when busy && body['turn_id']==_turn:
       if (body['stage'] != 'film_wait' || _hasFirstText || visionNotice.isNotEmpty) return;
       visionNotice = _filmWaitNotice;
     case 'chat.delta' when busy && body['turn_id']==_turn && body['delta'] is String:
       _firstText(body['delta']);
       reply+=body['delta'] as String;
     case 'chat.done' when busy && body['turn_id']==_turn:
       _firstText(body['full_text']);
       _finishTurnLog('done', body['film_timing']);
       _finishVision();
       if(body['full_text'] is String)reply=body['full_text'] as String;_turn=null;
       if (emotion == 'thinking') emotion = 'neutral';
       _remember(body['turn_id'] as String, reply);
       _burst(reply);
     case 'danmaku.push' when body['text'] is String:
       if (current == null || busy || _typing || !current.isPlaying) return;
       final ms = body['playback_ms'];
       if (ms is int && (ms > current.positionMs || current.positionMs - ms > 12000)) return;
       final messageId = body['message_id'] ?? event['id'];
       if (messageId is! String || messageId.isEmpty || messageId.length > 128 ||
           messages.any((m) => m.id == messageId)) return;
       reaction = body['text'] as String;
       _remember(messageId, reaction, live:true);
       _mood(body['emotion']);
       _burst(reaction);
     case 'watch.control_suggestion':
       if (current == null) return;
       final action=body['action'],delta=body['delta_ms'];
       if(action!='pause' && !(action=='seek_relative' && delta is int && delta<0 && delta>=-current.durationMs))return;
       suggestion=CompanionSuggestion._(body['reason'] is String?body['reason'] as String:'',action=='pause'?null:-(delta as int));
     default:return;
   }
   onUpdate?.call();
 }

 Future<void> confirm(CompanionSuggestion selected) async {
   if(!connected || !identical(suggestion,selected) || read()?.mediaKey!=_key)return;
   suggestion=null;onUpdate?.call();
   try {
     final ms=selected.rewindMs;
     if(ms==null){await pause?.call();}else{await rewind?.call(ms);}
   }catch(_){error='播放器暂时无法执行此操作';onUpdate?.call();}
 }

 void dismiss(){suggestion=null;onUpdate?.call();}

 void seek(){
   if(_room==null)return;
   _invalidate();
   onUpdate?.call();
   // The existing timer opens a fresh stream only after the actual landing.
 }

 void _lost(int generation){
   if(generation==_generation)unawaited(stop(message:'影伴连接已断开，请手动重新连接。提问不会自动重发。'));
 }

 void _invalidate(){
   _generation++;_ticking=false;
   final socket=_socket;_socket=null;
   if(socket!=null)unawaited(_close(socket));
   _finishTurnLog('cancel');
   _turn=null;_lastSample=null;_previous=null;_hashes.clear();
   _checkStrips = false; _lastStripCheck = null; _sampler.reset();
   _pendingFrame = null;
   visionNotice = '';
   emotion='neutral';burstText='';
   suggestion=null;_resetDialogue();error=null;
 }

 Future<void> stop({bool completed=false,String? message}) async {
   final room=_room, client=_client;
   if(client==null)return;
   _ticker?.cancel();_ticker=null;
   _typing = false;
   _shareDanmaku = false;
   _client=null;_room=_key=_persona=null;_invalidate();error=message;onUpdate?.call();
   if(room!=null)await _end(client,room,completed);
 }

 static Future<void> _end(CompanionClient client,String room,bool completed) async {
   try{await client.end(room,completed:completed);}catch(_){/* Best effort only. */}
 }
 static Future<void> _close(WebSocket socket) async {
   try{await socket.close().timeout(const Duration(seconds:1));}catch(_){/* Already disconnected. */}
 }
}
