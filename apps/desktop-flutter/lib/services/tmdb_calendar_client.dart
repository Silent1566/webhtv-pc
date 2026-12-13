/// TMDB 公开剧集排期客户端（对齐安卓 `TmdbCalendarClient`）。
///
/// 按周查询 7 天 `/discover/tv?air_date.gte=D&air_date.lte=D`，每天最多保留前 20 条。
library;

import '../core/app_error.dart';
import '../core/following_calendar.dart';
import 'tmdb_service.dart';

typedef TmdbCalendarDayReader = Future<Map<String, Object?>> Function(
  DateTime date,
  bool refresh,
);

class TmdbCalendarClient {
  // ignore_for_file: prefer_initializing_formals
  TmdbCalendarClient({
    required bool Function() isConfigured,
    required String Function() imageBase,
    required String Function(String base, String? path) buildImageUrl,
    required TmdbCalendarDayReader readDay,
    this.maxConcurrency = 2,
  }) : _isConfigured = isConfigured,
       _imageBase = imageBase,
       _buildImageUrl = buildImageUrl,
       _readDay = readDay;

  factory TmdbCalendarClient.fromService(TmdbService service) =>
      TmdbCalendarClient(
        isConfigured: () => service.config.isReady,
        imageBase: () => service.config.imageBase,
        buildImageUrl: service.image,
        readDay: (date, refresh) => service.discoverAiringTvDay(
          _formatIsoDate(date),
          page: 1,
          refresh: refresh,
        ),
      );

  final bool Function() _isConfigured;
  final String Function() _imageBase;
  final String Function(String base, String? path) _buildImageUrl;
  final TmdbCalendarDayReader _readDay;
  final int maxConcurrency;

  Future<List<CalendarDiscoveryEntry>> fetchWeek(
    DateTime weekStart, {
    bool refresh = false,
  }) async {
    if (!_isConfigured()) {
      throw AppError(
        AppErrorKind.tmdbNotConfigured,
        'TMDB API key not configured',
      );
    }
    final start = followingCalendarWeekStart(weekStart);
    final days = [
      for (var i = 0; i < 7; i++)
        DateTime(start.year, start.month, start.day + i),
    ];
    final out = <CalendarDiscoveryEntry>[];
    Object? firstError;
    final imageBase = _imageBase();
    final batchSize = maxConcurrency < 1 ? 1 : maxConcurrency;
    for (var offset = 0; offset < days.length; offset += batchSize) {
      final end = offset + batchSize > days.length
          ? days.length
          : offset + batchSize;
      final batch = days.sublist(offset, end);
      final results = await Future.wait(
        batch.map((day) async {
          try {
            final body = await _readDay(day, refresh);
            return (entries: parseDay(body, day, imageBase, _buildImageUrl), error: null as Object?);
          } catch (error) {
            return (entries: const <CalendarDiscoveryEntry>[], error: error as Object?);
          }
        }),
      );
      for (final result in results) {
        if (result.error != null) {
          final err = result.error!;
          if (_isRateLimitOrAuth(err)) throw err;
          firstError ??= err;
        } else {
          out.addAll(result.entries);
        }
      }
    }
    if (out.isEmpty && firstError != null) throw firstError;
    return out;
  }

  static List<CalendarDiscoveryEntry> parseDay(
    Map<String, Object?> body,
    DateTime date,
    String imageBase,
    String Function(String base, String? path) buildImageUrl,
  ) {
    final results = body['results'];
    if (results is! List) return const [];
    final day = DateTime(date.year, date.month, date.day);
    final entries = <String, CalendarDiscoveryEntry>{};
    var count = 0;
    for (final element in results) {
      if (element is! Map) continue;
      if (element['adult'] == true) continue;
      final id = _int(element['id']);
      if (id <= 0) continue;
      final originalTitle = _str(element['original_name']);
      var title = _str(element['name']);
      if (title.isEmpty) title = originalTitle;
      if (title.isEmpty) continue;
      final posterPath = _str(element['poster_path']);
      final poster = posterPath.isEmpty
          ? ''
          : buildImageUrl(imageBase, posterPath);
      final rating = _formatVote(element['vote_average']);
      final subtitle = rating.isEmpty ? '' : '★ $rating';
      final firstAirDate = _str(element['first_air_date']);
      final year = firstAirDate.length >= 4 ? firstAirDate.substring(0, 4) : '';
      final overview = _str(element['overview']);
      final key = 'tmdb:tv:$id';
      entries.putIfAbsent(
        '$key|$day',
        () => CalendarDiscoveryEntry(
          identityKey: key,
          title: title,
          poster: poster,
          subtitle: subtitle,
          date: day,
          provider: CalendarDiscoveryProvider.tmdb,
          weekly: false,
          searchKeyword: title,
          originalTitle: originalTitle,
          overview: overview,
          year: year,
          tmdbId: id,
        ),
      );
      if (++count >= 20) break;
    }
    return entries.values.toList(growable: false);
  }

  static bool _isRateLimitOrAuth(Object error) {
    if (error is TmdbAuthException) return true;
    if (error is AppError) {
      if (error.kind == AppErrorKind.tmdbAuth ||
          error.kind == AppErrorKind.tmdbNotConfigured) {
        return true;
      }
      if (error.kind == AppErrorKind.tmdbHttp &&
          (error.userMessage.contains('429') ||
              (error.detail ?? '').contains('429'))) {
        return true;
      }
    }
    return false;
  }

  static String _formatVote(Object? raw) {
    if (raw is! num) return '';
    final val = raw.toDouble();
    if (!val.isFinite || val <= 0 || val > 10) return '';
    return val.toStringAsFixed(1);
  }

  static String _formatIsoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String _str(Object? value) => value is String ? value.trim() : '';

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.truncateToDouble()) {
      return value.toInt();
    }
    return -1;
  }
}
