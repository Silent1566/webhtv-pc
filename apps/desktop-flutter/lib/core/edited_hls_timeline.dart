import 'dart:typed_data';

typedef EditedHlsSegment = ({Uri uri, int startMs, int durationMs});
typedef EditedHlsTimelineLookup = EditedHlsTimeline? Function();

/// Joins a served VOD playlist's edit clock to observed MPEG-TS packet PTS.
class EditedHlsTimeline {
  EditedHlsTimeline(
    List<EditedHlsSegment> segments, {
    this.wasEdited = true,
    List<int> editCutBoundariesMs = const [],
  }) : _source = List.of(segments, growable: false),
       _segments = _uniqueSegments(segments),
       durationMs = segments.last.startMs + segments.last.durationMs,
       _editCutBoundariesMs = List.unmodifiable(
         editCutBoundariesMs
             .where(
               (boundary) =>
                   boundary > 0 &&
                   boundary < segments.last.startMs + segments.last.durationMs,
             )
             .toSet()
             .toList()
           ..sort(),
       );

  static const _clockRate = 90;
  static const _wrap = 1 << 33;
  static const _edgeMs = 120;

  final int durationMs;
  final bool wasEdited;
  final List<EditedHlsSegment> _source;
  final Map<Uri, EditedHlsSegment> _segments;
  final List<int> _editCutBoundariesMs;
  final Map<Uri, int> _clockStarts = {};

  /// Source-order segment ranges on the served (edited) media clock.
  List<EditedHlsSegment> get segments => _source;

  /// Interior segment edges of an ad-edited timeline. These are only candidate
  /// cut positions; media callbacks still confirm that playback is at the edge.
  List<int> get editCutBoundariesMs {
    return wasEdited ? _editCutBoundariesMs : const [];
  }

  bool hasSameEditCutBoundaries(Iterable<int> boundaries) {
    final next = boundaries.toSet().toList()..sort();
    if (next.length != _editCutBoundariesMs.length) return false;
    for (var i = 0; i < next.length; i++) {
      if (next[i] != _editCutBoundariesMs[i]) return false;
    }
    return true;
  }

  bool hasSameSegments(List<EditedHlsSegment> segments) {
    if (_source.length != segments.length) return false;
    for (var i = 0; i < _source.length; i++) {
      if (_source[i] != segments[i]) return false;
    }
    return true;
  }

  static Map<Uri, EditedHlsSegment> _uniqueSegments(
    List<EditedHlsSegment> segments,
  ) {
    final unique = <Uri, EditedHlsSegment>{};
    final repeated = <Uri>{};
    for (final segment in segments) {
      final uri = segment.uri;
      if (repeated.contains(uri)) continue;
      if (unique.remove(uri) != null) {
        repeated.add(uri);
      } else {
        unique[uri] = segment;
      }
    }
    return unique;
  }

  /// Returns a byte observer only for a previously unmeasured segment's prefix.
  void Function(List<int>)? capture(Uri uri) {
    if (!_segments.containsKey(uri) || _clockStarts.containsKey(uri)) {
      return null;
    }
    return _TsPrefix((pts) {
      _clockStarts.putIfAbsent(uri, () => pts);
    }).add;
  }

  /// Only invert a measured, unambiguous segment assignment.
  int? timestampForPosition(int positionMs) {
    for (final entry in _clockStarts.entries) {
      final segment = _segments[entry.key]!;
      final offset = positionMs - segment.startMs;
      if (offset < 0 || offset >= segment.durationMs) continue;
      final stamp = (entry.value / _clockRate).round() + offset;
      return positionForTimestamp(stamp) == positionMs ? stamp : null;
    }
    return null;
  }

  int? positionForTimestamp(int timestampMs) {
    final ticks = timestampMs * _clockRate;
    int? exact;
    int? edge;
    var exactCount = 0;
    var edgeCount = 0;
    for (final entry in _clockStarts.entries) {
      final segment = _segments[entry.key]!;
      var delta = (ticks - entry.value) % _wrap;
      if (delta > _wrap ~/ 2) delta -= _wrap;
      final offset = (delta / _clockRate).round();
      if (offset >= 0 && offset < segment.durationMs) {
        exact = segment.startMs + offset;
        exactCount++;
      } else if (offset >= -_edgeMs && offset <= segment.durationMs + _edgeMs) {
        edge = segment.startMs + offset.clamp(0, segment.durationMs);
        edgeCount++;
      }
    }
    if (exactCount != 0) return exactCount == 1 ? exact : null;
    return edgeCount == 1 ? edge : null;
  }
}

class _TsPrefix {
  _TsPrefix(this.onTimestamp);

  static const _packetBytes = 188;
  static const _scanBytes = _packetBytes * 192;
  final void Function(int) onTimestamp;
  final _data = BytesBuilder(copy: true);
  var _done = false;

  void add(List<int> chunk) {
    if (_done || chunk.isEmpty) return;
    final count = (_scanBytes - _data.length).clamp(0, chunk.length);
    _data.add(count == chunk.length ? chunk : chunk.sublist(0, count));
    if (_data.length < _packetBytes * 3) return;
    final bytes = _data.toBytes();
    final pts = _videoTimestamp(bytes);
    if (pts != null || bytes[0] != 0x47 || bytes.length >= _scanBytes) {
      _done = true;
      _data.clear();
      if (pts != null) onTimestamp(pts);
    }
  }

  static int? _videoTimestamp(Uint8List bytes) {
    if (bytes[0] != 0x47 || bytes[188] != 0x47 || bytes[376] != 0x47) {
      return null;
    }
    for (
      var packet = 0;
      packet + _packetBytes <= bytes.length;
      packet += _packetBytes
    ) {
      final end = packet + _packetBytes;
      if (bytes[packet] != 0x47) return null;
      // Start of a payload unit with no transport error or scrambling.
      if ((bytes[packet + 1] & 0xc0) != 0x40 ||
          (bytes[packet + 3] & 0xd0) != 0x10) {
        continue;
      }
      var pes = packet + 4;
      if ((bytes[packet + 3] & 0x20) != 0) pes += 1 + bytes[pes];
      if (pes + 14 > end ||
          bytes[pes] != 0 ||
          bytes[pes + 1] != 0 ||
          bytes[pes + 2] != 1 ||
          (bytes[pes + 3] & 0xf0) != 0xe0 ||
          (bytes[pes + 6] & 0xc0) != 0x80 ||
          (bytes[pes + 7] & 0x80) == 0 ||
          bytes[pes + 8] < 5) {
        continue;
      }
      final i = pes + 9;
      final prefix = (bytes[pes + 7] & 0x40) == 0 ? 0x21 : 0x31;
      if ((bytes[i] & 0xf1) != prefix ||
          (bytes[i + 2] & 1) == 0 ||
          (bytes[i + 4] & 1) == 0) {
        continue;
      }
      return ((bytes[i] & 0x0e) << 29) |
          (bytes[i + 1] << 22) |
          ((bytes[i + 2] & 0xfe) << 14) |
          (bytes[i + 3] << 7) |
          (bytes[i + 4] >> 1);
    }
    return null;
  }
}
