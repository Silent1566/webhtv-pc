import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'home_hero_prewarm_store.dart';

class HomeHeroPosterPrewarmer {
  HomeHeroPosterPrewarmer({http.Client Function()? createClient})
    : _createClient = createClient ?? http.Client.new;

  static const _maxImageBytes = 1024 * 1024;
  static const _maxEntries = 12;
  static const _maxRetainedBytes = 12 * _maxImageBytes;
  static const _timeout = Duration(seconds: 2);

  final http.Client Function() _createClient;
  final _cache = <String, Uint8List>{};
  final _pending = <String, _PosterLoad>{};
  int _retainedBytes = 0;
  bool _disposed = false;

  Future<Uint8List?> load(
    String url, {
    Map<String, String> headers = const {},
  }) {
    final publicUrl = HomeHeroPrewarmStore.sanitizePublicUrl(url);
    if (_disposed || publicUrl == null) return Future.value(null);
    final normalizedHeaders = <String, String>{
      for (final entry in headers.entries) entry.key.toLowerCase(): entry.value,
    };
    final names = normalizedHeaders.keys.toList()..sort();
    final key = jsonEncode([
      publicUrl,
      for (final name in names) [name, normalizedHeaders[name]],
    ]);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return Future.value(cached);
    }
    final ongoing = _pending[key];
    if (ongoing != null) return ongoing.result.future;

    final http.Client client;
    try {
      client = _createClient();
    } catch (_) {
      return Future.value(null);
    }
    final loading = _PosterLoad(client);
    _pending[key] = loading;
    loading.timer = Timer(_timeout, () => _finish(key, loading, null));
    unawaited(_fetch(key, loading, publicUrl, normalizedHeaders));
    return loading.result.future;
  }

  void clear() {
    for (final entry in _pending.entries.toList()) {
      _finish(entry.key, entry.value, null);
    }
    _cache.clear();
    _retainedBytes = 0;
  }

  void dispose() {
    _disposed = true;
    clear();
  }

  Future<void> _fetch(
    String key,
    _PosterLoad loading,
    String url,
    Map<String, String> headers,
  ) async {
    try {
      final request =
          http.AbortableRequest(
              'GET',
              Uri.parse(url),
              abortTrigger: loading.abort.future,
            )
            ..followRedirects = false
            ..headers.addAll(headers);
      final response = await loading.client.send(request);
      if (loading.result.isCompleted) {
        _discard(response.stream);
        return;
      }
      final declaredHeader = response.headers['content-length'];
      final declared = declaredHeader == null
          ? response.contentLength
          : int.tryParse(declaredHeader);
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          (declaredHeader != null && declared == null) ||
          (declared != null && (declared < 0 || declared > _maxImageBytes)) ||
          (response.contentLength != null &&
              (response.contentLength! > _maxImageBytes ||
                  (declared != null && response.contentLength != declared)))) {
        _discard(response.stream);
        _finish(key, loading, null);
        return;
      }
      loading.subscription = response.stream.listen(
        (chunk) {
          if (loading.result.isCompleted) return;
          if (chunk.length > _maxImageBytes - loading.bytes.length) {
            _finish(key, loading, null);
            return;
          }
          loading.bytes.add(chunk);
        },
        onError: (Object error, StackTrace stack) =>
            _finish(key, loading, null),
        onDone: () {
          if (loading.result.isCompleted) return;
          final bytes = loading.bytes.takeBytes();
          _finish(
            key,
            loading,
            (declared == null || bytes.length == declared) && _isImage(bytes)
                ? bytes.asUnmodifiableView()
                : null,
          );
        },
        cancelOnError: true,
      );
    } catch (_) {
      _finish(key, loading, null);
    }
  }

  void _finish(String key, _PosterLoad loading, Uint8List? bytes) {
    if (loading.result.isCompleted) return;
    loading.timer?.cancel();
    loading.timer = null;
    loading.abort.complete();
    final subscription = loading.subscription;
    loading.subscription = null;
    if (subscription != null) _cancel(subscription);
    loading.bytes.clear();
    try {
      loading.client.close();
    } catch (_) {}
    if (identical(_pending[key], loading)) {
      _pending.remove(key);
      if (!_disposed && bytes != null) {
        while (_cache.isNotEmpty &&
            (_cache.length >= _maxEntries ||
                _retainedBytes + bytes.length > _maxRetainedBytes)) {
          _retainedBytes -= _cache.remove(_cache.keys.first)!.length;
        }
        _cache[key] = bytes;
        _retainedBytes += bytes.length;
      }
    }
    loading.result.complete(bytes);
  }

  static void _discard(Stream<List<int>> stream) {
    try {
      _cancel(stream.listen((_) {}, onError: (Object _, StackTrace _) {}));
    } catch (_) {}
  }

  static void _cancel(StreamSubscription<List<int>> subscription) {
    try {
      unawaited(subscription.cancel().catchError((Object _) {}));
    } catch (_) {}
  }

  static bool _isImage(Uint8List bytes) {
    const png = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length >= png.length) {
      var matches = true;
      for (var i = 0; i < png.length; i++) {
        if (bytes[i] != png[i]) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    if (bytes.length >= 3 &&
        bytes[0] == 255 &&
        bytes[1] == 216 &&
        bytes[2] == 255) {
      return true;
    }
    return bytes.length >= 12 &&
        bytes[0] == 82 &&
        bytes[1] == 73 &&
        bytes[2] == 70 &&
        bytes[3] == 70 &&
        bytes[8] == 87 &&
        bytes[9] == 69 &&
        bytes[10] == 66 &&
        bytes[11] == 80;
  }
}

class _PosterLoad {
  _PosterLoad(this.client);
  final http.Client client;
  final result = Completer<Uint8List?>();
  final abort = Completer<void>();
  final bytes = BytesBuilder(copy: false);
  Timer? timer;
  StreamSubscription<List<int>>? subscription;
}
