import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../core/audio_ai/srt_cues.dart';

/// The projection never accepts a URL, request headers, a source ID or a file path.
final class CompanionPlayback {
  CompanionPlayback({
    required String title,
    String episodeLabel = '',
    required this.positionMs,
    required this.durationMs,
    required this.isPlaying,
    required this.episodeIndex,
    required this.isTv,
    this.tmdbId,
    this.year,
    this.season,
    this.episode,
    List<SrtCue> cues = const [],
    int delayMs = 0,
    Iterable<({int atMs, String text})> viewerComments = const [],
    this.realtime = false,
  }) : title = _label(title) ?? '当前影片',
       episodeLabel = _label(episodeLabel),
       hasTextTrack = cues.isNotEmpty,
       _projection = _project(cues, positionMs, delayMs),
       viewerItems = _viewerWindow(viewerComments, positionMs);

  final String title;
  final String? episodeLabel;
  final int positionMs, durationMs, episodeIndex;
  final bool isPlaying, isTv;
  final bool realtime;
  final bool hasTextTrack;
  final ({
    List<Map<String, Object>> cues,
    List<Map<String, Object>> watchCues,
    String currentText,
  })
  _projection;
  List<Map<String, Object>> get cues => _projection.cues;
  List<Map<String, Object>> get watchCues => _projection.watchCues;
  String get currentText => _projection.currentText;
  final int? tmdbId, year, season, episode;
  final List<Map<String, Object>> viewerItems;

  static final _unsafe=RegExp(r'[/]|(?:cookie|authorization|token|password|api[_-]?key) *[:=]|bearer |%2f|%5c',caseSensitive:false);
  static final _file = RegExp(r'\.(?:mkv|mp4|avi|mov|wmv|flv|rmvb?|ts|m2ts|m3u8|webm|m4v|srt|ass|vtt)(?:$|[?#\s])', caseSensitive: false);
  static String? _label(String value) => _file.hasMatch(value) ? null : _display(value);

  static String? _display(String value){
    final text=value.trim();
    if(text.isEmpty || text.length>512 || text.contains(String.fromCharCode(92)) || _unsafe.hasMatch(text)) return null;
    return text;
  }

  static ({
    List<Map<String, Object>> cues,
    List<Map<String, Object>> watchCues,
    String currentText,
  })
  _project(List<SrtCue> input, int position, int delay) {
    final ended = <({int start, int end, String text})>[];
    final current = <({int start, int end, String text})>[];
    final lower = max(0, position - 120000);
    for (final cue in input) {
      final start = cue.startMs + delay;
      final end = cue.endMs + delay;
      if (cue.endMs <= cue.startMs ||
          end <= 0 ||
          start > position ||
          end < lower) {
        continue;
      }
      final text = _display(cue.text);
      if (text == null) continue;
      final row = (start: start, end: end, text: text);
      if (end <= position) {
        ended.add(row);
      } else {
        current.add(row);
      }
    }
    ended.sort((a, b) => a.end.compareTo(b.end));
    final recent = ended.length > 30 ? ended.sublist(ended.length - 30) : ended;
    current.sort((a, b) => a.start.compareTo(b.start));
    final active = current.length > 30
        ? current.sublist(current.length - 30)
        : current;
    final historySlots = 30 - active.length;
    final history = recent.length > historySlots
        ? recent.sublist(recent.length - historySlots)
        : recent;
    final watch = [...history, ...active];
    Map<String, Object> mapCue(
      ({int start, int end, String text}) row,
      int end,
    ) => {'start_ms': max(0, row.start), 'end_ms': end, 'text': row.text};
    return (
      cues: [for (final row in recent) mapCue(row, row.end)],
      watchCues: [for (final row in watch) mapCue(row, min(row.end, position))],
      currentText: active.map((row) => row.text).join('\n'),
    );
  }

  // Anonymous hints are separate from the REST media identity and MCP view.
  static List<Map<String, Object>> _viewerWindow(
    Iterable<({int atMs, String text})> comments, int position,
  ) {
    final start = max(0, position - 15000);
    final newest = comments.where((c) => c.atMs >= start && c.atMs <= position)
        .toList()..sort((a, b) => b.atMs.compareTo(a.atMs));
    final seen = <String>{};
    final result = <Map<String, Object>>[];
    for (final item in newest) {
      final clean = _display(item.text);
      if (clean == null || _privateText.hasMatch(clean)) continue;
      final line = clean.replaceAll(RegExp(r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069\s]+'), ' ').trim();
      final text = String.fromCharCodes(line.runes.take(80));
      if (text.isEmpty || !seen.add(text.replaceAll(' ', '').toLowerCase())) continue;
      result.add({'at_ms': item.atMs, 'text': text});
      if (result.length == 12) break;
    }
    return result.reversed.toList(growable: false);
  }

  static final _privateText = RegExp(
    r'[@＠]|(?:\d{1,3}\.){3}\d{1,3}|\d{7,}|(?:www\.|[a-z0-9-]+\.[a-z]{2,})|(?:uid|qq|微信|昵称|用户名)\s*[:：=]|(?:密钥|令牌)\s*[:：=]',
    caseSensitive: false,
  );

  Map<String,Object?> get state=>{'position_ms':positionMs,'duration_ms':durationMs,'is_playing':isPlaying};
  Map<String,Object?> get snapshot=>{
    'title':title,if(episodeLabel!=null)'episode_label':episodeLabel,...state,'cues':cues,
  };

  late final String mediaKey='webhtv:${sha256.convert(utf8.encode(jsonEncode([isTv,tmdbId??title,year,season,episode??episodeIndex,if(episode==null)episodeLabel])))}';
  Map<String,Object?> get mediaRef=>{
    'media_key':mediaKey,'media_type':isTv?'tv':'movie','title':title,
    if(episodeLabel!=null)'episode_label':episodeLabel,
    if(isTv && episodeIndex >= 0)'episode_index':episodeIndex,
    if((tmdbId??0)>0)'tmdb_id':tmdbId,
    if((year??0)>0)'year':year,
    if(isTv && (season??-1)>=0)'season':season,
    if(isTv && (episode??-1)>=0)'episode':episode,
  };
}
