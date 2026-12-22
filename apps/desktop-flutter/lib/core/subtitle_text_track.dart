import 'dart:convert';

import 'audio_ai/srt_cues.dart';

/// A bounded, decoded external text track shared by browsing and translation.
/// Cue ids are local to this snapshot; only text spans are replaced on export.
class SubtitleTextTrack {
  SubtitleTextTrack._(this._source, this._format, this._entries, this.document);

  static const maxBytes = 4 * 1024 * 1024;
  static const maxLines = 100000;
  static const maxCues = 20000;

  final String _source;
  final String _format;
  final List<_Entry> _entries;
  final SrtDocument document;

  factory SubtitleTextTrack.parse(String text, String format) {
    final kind = format.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (!const ['srt', 'ass', 'ssa', 'vtt'].contains(kind)) {
      throw const FormatException('Unsupported external subtitle format');
    }
    if (text.isEmpty ||
        text.length > maxBytes ||
        text.contains('\u0000') ||
        utf8.encode(text).length > maxBytes) {
      throw const FormatException('Empty, invalid or oversized subtitle');
    }
    final lines = _sourceLines(text);
    if (lines.length > maxLines) {
      throw const FormatException('Too many subtitle lines');
    }
    final entries = kind == 'ass' || kind == 'ssa'
        ? _parseAss(text, lines, kind)
        : _parseBlocks(text, lines, kind);
    entries.removeWhere((entry) => entry.body.display.trim().isEmpty);
    if (entries.isEmpty) {
      throw const FormatException('No readable subtitle cues');
    }
    entries.sort((a, b) {
      final time = a.startMs.compareTo(b.startMs);
      if (time != 0) return time;
      final end = a.endMs.compareTo(b.endMs);
      return end != 0 ? end : a.start.compareTo(b.start);
    });
    final cues = <SrtCue>[];
    for (var i = 0; i < entries.length; i++) {
      entries[i].index = i + 1;
      cues.add(
        SrtCue(
          index: i + 1,
          startMs: entries[i].startMs,
          endMs: entries[i].endMs,
          text: entries[i].body.display.trim(),
        ),
      );
    }
    return SubtitleTextTrack._(
      text,
      kind,
      List.unmodifiable(entries),
      SrtDocument(source: text, cues: List.unmodifiable(cues)),
    );
  }

  /// Missing or blank translations retain the original cue byte-for-byte.
  /// Timings, metadata, markup and drawing spans never come from a translator.
  String renderTranslated(Map<int, String> byIndex) {
    final replacements =
        _entries
            .where(
              (entry) => (byIndex[entry.index]?.trim().isNotEmpty ?? false),
            )
            .toList()
          ..sort((a, b) => a.start.compareTo(b.start));
    if (replacements.isEmpty) return _source;
    final output = StringBuffer();
    var cursor = 0;
    for (final entry in replacements) {
      output.write(_source.substring(cursor, entry.start));
      output.write(entry.body.render(byIndex[entry.index]!, _format));
      cursor = entry.end;
    }
    output.write(_source.substring(cursor));
    return output.toString();
  }
}

class _SourceLine {
  const _SourceLine(this.start, this.end, this.text);
  final int start;
  final int end;
  final String text;
}

List<_SourceLine> _sourceLines(String source) {
  final lines = <_SourceLine>[];
  var start = 0;
  for (final match in RegExp(r'\r\n|\r|\n').allMatches(source)) {
    if (lines.length >= SubtitleTextTrack.maxLines - 1) {
      throw const FormatException('Too many subtitle lines');
    }
    lines.add(
      _SourceLine(start, match.start, source.substring(start, match.start)),
    );
    start = match.end;
  }
  lines.add(_SourceLine(start, source.length, source.substring(start)));
  return lines;
}

class _Entry {
  _Entry(this.start, this.end, this.startMs, this.endMs, this.body);
  final int start;
  final int end;
  final int startMs;
  final int endMs;
  final _Body body;
  int index = 0;
}

void _checkCueCount(int count) {
  if (count > SubtitleTextTrack.maxCues) {
    throw const FormatException('Too many subtitle cues');
  }
}

List<_Entry> _parseBlocks(
  String source,
  List<_SourceLine> lines,
  String format,
) {
  var cursor = 0;
  if (format == 'vtt') {
    if (!RegExp(r'^WEBVTT(?:[ \t].*)?$')
        .hasMatch(lines.first.text.replaceFirst('\ufeff', ''))) {
      throw const FormatException('Missing WEBVTT header');
    }
    while (cursor < lines.length && lines[cursor].text.trim().isNotEmpty) {
      cursor++;
    }
  }
  final entries = <_Entry>[];
  var count = 0;
  while (cursor < lines.length) {
    if (lines[cursor].text.trim().isEmpty) {
      cursor++;
      continue;
    }
    final start = cursor;
    while (cursor < lines.length && lines[cursor].text.trim().isNotEmpty) {
      cursor++;
    }
    final first = lines[start].text.replaceFirst('\ufeff', '').trim();
    if (format == 'vtt' &&
        (RegExp(r'^NOTE(?:[ \t]|$)').hasMatch(first) ||
            first == 'STYLE' ||
            first == 'REGION')) {
      continue;
    }
    var timing = start;
    if (!lines[timing].text.contains('-->')) timing++;
    if (timing >= cursor || timing + 1 >= cursor) {
      throw const FormatException('Missing subtitle timing or text');
    }
    if (format == 'srt' &&
        timing > start &&
        !RegExp(r'^\d+$').hasMatch(first)) {
      throw const FormatException('Invalid SRT cue number');
    }
    final range = _range(lines[timing].text, format);
    _checkCueCount(++count);
    final bodyStart = lines[timing + 1].start;
    final bodyEnd = lines[cursor - 1].end;
    entries.add(
      _Entry(
        bodyStart,
        bodyEnd,
        range.$1,
        range.$2,
        _Body.html(source.substring(bodyStart, bodyEnd)),
      ),
    );
  }
  return entries;
}

(int, int) _range(String text, String format) {
  final arrow = text.indexOf('-->');
  if (arrow < 0) throw const FormatException('Invalid subtitle timing');
  final start = _timestamp(text.substring(0, arrow).trim(), format);
  final remainder = text.substring(arrow + 3).trim().split(RegExp(r'\s+'));
  final end = _timestamp(remainder.first, format);
  if (end <= start) throw const FormatException('Invalid subtitle interval');
  return (start, end);
}

int _timestamp(String value, String format) {
  final pattern = format == 'srt'
      ? r'^(\d{1,6}):(\d{2}):(\d{2})[,.](\d{3})$'
      : format == 'vtt'
      ? r'^(?:(\d{2,6}):)?(\d{2}):(\d{2})\.(\d{3})$'
      : r'^(\d{1,6}):(\d{2}):(\d{2})\.(\d{2})$';
  final match = RegExp(pattern).firstMatch(value);
  if (match == null) throw const FormatException('Invalid subtitle timestamp');
  final hours = int.parse(match[1] ?? '0');
  final minutes = int.parse(match[2]!);
  final seconds = int.parse(match[3]!);
  final fraction =
      int.parse(match[4]!) * (format == 'ass' || format == 'ssa' ? 10 : 1);
  if (minutes >= 60 || seconds >= 60) {
    throw const FormatException('Invalid subtitle timestamp');
  }
  return ((hours * 60 + minutes) * 60 + seconds) * 1000 + fraction;
}

List<_Entry> _parseAss(String source, List<_SourceLine> lines, String format) {
  final entries = <_Entry>[];
  var inEvents = false;
  var fields = <String>[
    'layer',
    'start',
    'end',
    'style',
    'name',
    'marginl',
    'marginr',
    'marginv',
    'effect',
    'text',
  ];
  var count = 0;
  for (final line in lines) {
    final trimmed = line.text.replaceFirst('\ufeff', '').trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      inEvents = trimmed.toLowerCase() == '[events]';
      continue;
    }
    if (!inEvents) continue;
    final colon = line.text.indexOf(':');
    if (colon < 0) continue;
    final type = line.text.substring(0, colon).trim().toLowerCase();
    if (type == 'format') {
      fields = line.text
          .substring(colon + 1)
          .split(',')
          .map((v) => v.trim().toLowerCase())
          .toList();
      if (![
        'start',
        'end',
        'text',
      ].every((name) => fields.where((v) => v == name).length == 1)) {
        throw const FormatException('Invalid ASS event format');
      }
      continue;
    }
    if (type != 'dialogue') continue;
    _checkCueCount(++count);
    final textColumn = fields.indexOf('text');
    final ranges = List<(int, int)>.filled(fields.length, (0, 0));
    var left = colon + 1;
    var right = line.text.length;
    for (var i = 0; i < textColumn; i++) {
      final separator = line.text.indexOf(',', left);
      if (separator < 0) throw const FormatException('Incomplete ASS event');
      ranges[i] = (left, separator);
      left = separator + 1;
    }
    for (var i = fields.length - 1; i > textColumn; i--) {
      final separator = line.text.lastIndexOf(',', right - 1);
      if (separator < left) throw const FormatException('Incomplete ASS event');
      ranges[i] = (separator + 1, right);
      right = separator;
    }
    ranges[textColumn] = (left, right);
    String field(String name) {
      final range = ranges[fields.indexOf(name)];
      return line.text.substring(range.$1, range.$2).trim();
    }

    final start = _timestamp(field('start'), format);
    final end = _timestamp(field('end'), format);
    if (end <= start) throw const FormatException('Invalid ASS interval');
    entries.add(
      _Entry(
        line.start + left,
        line.start + right,
        start,
        end,
        _Body.ass(source.substring(line.start + left, line.start + right)),
      ),
    );
  }
  return entries;
}

class _Piece {
  const _Piece(this.raw, {this.visible, this.lineBreak = false});
  final String raw;
  final String? visible;
  final bool lineBreak;
  bool get translatable => !lineBreak && (visible?.trim().isNotEmpty ?? false);
}

class _Body {
  _Body(this.pieces);
  final List<_Piece> pieces;
  String get display => pieces.map((p) => p.visible ?? '').join();

  factory _Body.html(String raw) {
    final pieces = <_Piece>[];
    var cursor = 0;
    for (final match in RegExp(
      r'<[^>\r\n]*>|\{\\[^}\r\n]*\}|\r\n|\r|\n',
    ).allMatches(raw)) {
      if (match.start > cursor) {
        final text = raw.substring(cursor, match.start);
        pieces.add(_Piece(text, visible: _unescape(text)));
      }
      final token = match[0]!;
      final newline = token.startsWith('\r') || token == '\n';
      pieces.add(
        _Piece(token, visible: newline ? '\n' : null, lineBreak: newline),
      );
      cursor = match.end;
    }
    if (cursor < raw.length) {
      final text = raw.substring(cursor);
      pieces.add(_Piece(text, visible: _unescape(text)));
    }
    return _Body(pieces);
  }

  factory _Body.ass(String raw) {
    final pieces = <_Piece>[];
    var drawing = false;
    var cursor = 0;
    for (final match in RegExp(r'\{[^}]*\}|\\[Nnh]').allMatches(raw)) {
      if (match.start > cursor) {
        final text = raw.substring(cursor, match.start);
        pieces.add(_Piece(text, visible: drawing ? null : text));
      }
      final token = match[0]!;
      if (token.startsWith('{')) {
        pieces.add(_Piece(token));
        for (final tag in RegExp(
          r'\\(?:p(\d+)(?![a-zA-Z])|r[^\\}]*)',
        ).allMatches(token)) {
          drawing = (int.tryParse(tag[1] ?? '0') ?? 0) > 0;
        }
      } else if (drawing) {
        pieces.add(_Piece(token));
      } else if (token == r'\h') {
        pieces.add(_Piece(token, visible: ' '));
      } else {
        pieces.add(_Piece(token, visible: '\n', lineBreak: true));
      }
      cursor = match.end;
    }
    if (cursor < raw.length) {
      final text = raw.substring(cursor);
      pieces.add(_Piece(text, visible: drawing ? null : text));
    }
    return _Body(pieces);
  }

  String render(String translated, String format) {
    final clean = translated
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]'), '')
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .join('\n')
        .trim();
    if (clean.isEmpty) return pieces.map((p) => p.raw).join();
    final groups = <List<int>>[[]];
    for (var i = 0; i < pieces.length; i++) {
      if (pieces[i].lineBreak) groups.add([]);
      if (pieces[i].translatable) groups.last.add(i);
    }
    final replacements = <int, String>{};
    final translatedLines = clean.split('\n');
    void distribute(List<int> slots, String text) {
      if (slots.isEmpty) return;
      final characters = text.runes.toList();
      final total = slots.fold<int>(
        0,
        (sum, i) => sum + pieces[i].visible!.trim().runes.length,
      );
      var weight = 0;
      var cursor = 0;
      for (final i in slots) {
        weight += pieces[i].visible!.trim().runes.length;
        final end = (characters.length * weight / total).round();
        replacements[i] = String.fromCharCodes(characters.sublist(cursor, end));
        cursor = end;
      }
    }

    if (groups.length <= translatedLines.length &&
        groups.every((g) => g.isNotEmpty)) {
      var firstLine = 0;
      for (var i = 0; i < groups.length; i++) {
        final lastLine = (translatedLines.length * (i + 1) / groups.length)
            .round();
        distribute(
          groups[i],
          translatedLines.sublist(firstLine, lastLine).join('\n'),
        );
        firstLine = lastLine;
      }
    } else {
      distribute(groups.expand((g) => g).toList(), clean.replaceAll('\n', ' '));
    }
    final output = StringBuffer();
    for (var i = 0; i < pieces.length; i++) {
      final replacement = replacements[i];
      final piece = pieces[i];
      if (replacement == null) {
        output.write(piece.raw);
        continue;
      }
      final leading = RegExp(r'^\s*').stringMatch(piece.raw)!;
      final trailing = RegExp(r'\s*$').firstMatch(piece.raw)![0]!;
      final isAss = format == 'ass' || format == 'ssa';
      final escaped = isAss
          ? replacement
                .replaceAll(r'\', '＼')
                .replaceAll('{', '（')
                .replaceAll('}', '）')
                .replaceAll('\n', r'\N')
          : replacement
                .replaceAll('&', '&amp;')
                .replaceAll('{', '&#123;')
                .replaceAll('}', '&#125;')
                .replaceAll('<', '&lt;')
                .replaceAll('>', '&gt;');
      output.write(leading);
      output.write(escaped);
      output.write(trailing);
    }
    return output.toString();
  }
}

String _unescape(String text) => text.replaceAllMapped(
  RegExp(r'&(?:#(\d+)|#x([0-9a-fA-F]+)|(amp|lt|gt|nbsp|quot|apos|lrm|rlm));'),
  (match) {
    final decimal = match[1];
    final hex = match[2];
    if (decimal != null || hex != null) {
      final code = int.tryParse(
        decimal ?? hex!,
        radix: decimal == null ? 16 : 10,
      );
      if (code != null &&
          code > 0 &&
          code <= 0x10ffff &&
          !(code >= 0xd800 && code <= 0xdfff)) {
        return String.fromCharCode(code);
      }
      return '\ufffd';
    }
    return const {
      'amp': '&',
      'lt': '<',
      'gt': '>',
      'nbsp': ' ',
      'quot': '"',
      'apos': "'",
      'lrm': '\u200e',
      'rlm': '\u200f',
    }[match[3]]!;
  },
);
