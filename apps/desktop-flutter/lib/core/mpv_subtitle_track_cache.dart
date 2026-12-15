/// Session-scoped MPV subtitle source-to-track index.
class MpvSubtitleTrackCache {
  final Map<String, String> _tracksBySource = {};

  String? trackFor(String sourceUrl) => _tracksBySource[_normalize(sourceUrl)];

  void remember(String sourceUrl, String mpvTrackId) {
    final source = _normalize(sourceUrl);
    final id = mpvTrackId.trim();
    final numericId = int.tryParse(id);
    if (source.isEmpty || numericId == null || numericId <= 0) return;
    _tracksBySource[source] = id;
  }

  void clear() => _tracksBySource.clear();

  String _normalize(String sourceUrl) {
    final source = sourceUrl.trim();
    if (source.isEmpty) return '';
    final uri = Uri.tryParse(source);
    if (uri == null || uri.scheme.isEmpty || uri.scheme.length == 1) {
      return source;
    }
    return uri
        .replace(scheme: uri.scheme.toLowerCase(), host: uri.host.toLowerCase())
        .toString();
  }
}
