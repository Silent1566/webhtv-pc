/// Trakt 公开剧集排期客户端（对齐安卓 `TraktCalendarClient`）。
///
/// 端点：`https://api.trakt.tv/calendars/all/shows/{weekStart-1}/8?extended=full`
/// 要求用户自行配置 Trakt Client ID；未配置时不发请求、仓库不硬编码私钥。
/// 将带时区偏移的 `first_aired` 换算为 Asia/Shanghai (UTC+8) 自然日。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/following_calendar.dart';
import 'bangumi_calendar_client.dart' show CalendarHttpGetter;

const String traktCalendarUserAgent = 'webhtv-pc/0.1';

class TraktCalendarClient {
  // ignore_for_file: prefer_initializing_formals
  TraktCalendarClient({
    http.Client? client,
    CalendarHttpGetter? transport,
    this.userAgent = traktCalendarUserAgent,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client,
       _transport = transport;

  final http.Client? _client;
  final CalendarHttpGetter? _transport;
  final String userAgent;
  final Duration timeout;

  static Uri buildWeekUri(DateTime weekStart) {
    final start = followingCalendarWeekStart(weekStart);
    final queryStart = DateTime(start.year, start.month, start.day - 1);
    final dateStr = _formatIsoDate(queryStart);
    return Uri.https(
      'api.trakt.tv',
      '/calendars/all/shows/$dateStr/8',
      const {'extended': 'full'},
    );
  }

  Map<String, String> buildHeaders(String clientId) {
    final trimmed = clientId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Trakt Client ID unavailable');
    }
    return {
      'Content-Type': 'application/json',
      'User-Agent': userAgent,
      'trakt-api-version': '2',
      'trakt-api-key': trimmed,
    };
  }

  Future<List<CalendarDiscoveryEntry>> fetchWeek(
    DateTime weekStart,
    String clientId,
  ) async {
    final start = followingCalendarWeekStart(weekStart);
    final end = DateTime(start.year, start.month, start.day + 6);
    final uri = buildWeekUri(start);
    final headers = buildHeaders(clientId);
    final body = await _get(uri, headers);
    return parseWindow(body, fromDate: start, toDate: end);
  }

  Future<String> _get(Uri uri, Map<String, String> headers) async {
    final transport = _transport;
    if (transport != null) return transport(uri, headers);
    final ownsClient = _client == null;
    final client = _client ?? http.Client();
    try {
      final response = await client.get(uri, headers: headers).timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Trakt HTTP ${response.statusCode}', uri: uri);
      }
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    } finally {
      if (ownsClient) client.close();
    }
  }

  static List<CalendarDiscoveryEntry> parseWindow(
    String body, {
    DateTime? fromDate,
    DateTime? toDate,
  }) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Empty Trakt calendar');
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      throw const FormatException('Invalid Trakt calendar response');
    }
    final from = fromDate == null
        ? null
        : DateTime(fromDate.year, fromDate.month, fromDate.day);
    final to = toDate == null
        ? null
        : DateTime(toDate.year, toDate.month, toDate.day);
    final entries = <String, CalendarDiscoveryEntry>{};
    for (final rowEl in decoded) {
      if (rowEl is! Map) continue;
      final aired = parseAiredDate(_str(rowEl['first_aired']));
      if (aired == null) continue;
      if (from != null && aired.isBefore(from)) continue;
      if (to != null && aired.isAfter(to)) continue;
      final show = _map(rowEl['show']);
      final ids = _map(show?['ids']);
      final episode = _map(rowEl['episode']);
      if (show == null || ids == null || episode == null) continue;
      final tmdb = _int(ids['tmdb']);
      final trakt = _int(ids['trakt']);
      if (tmdb <= 0 && trakt <= 0) continue;
      final id = tmdb > 0 ? 'tmdb:tv:$tmdb' : 'trakt:show:$trakt';
      final title = _str(show['title']);
      if (title.isEmpty) continue;
      final season = _int(episode['season']);
      final number = _int(episode['number']);
      if (season < 0 || number <= 0) continue;
      final epTitle = _str(episode['title']);
      final poster = extractImage(_map(show['images']), 'poster');
      final yearVal = _int(show['year']);
      final year = yearVal > 0 ? '$yearVal' : '';
      final originalTitle = _str(show['original_title']);
      final overview = _str(show['overview']);
      final key = '$id|$aired|s${season}e$number';
      entries.putIfAbsent(
        key,
        () => CalendarDiscoveryEntry(
          identityKey: id,
          title: title,
          poster: poster,
          subtitle: epTitle,
          seasonNumber: season,
          episodeNumber: number,
          date: aired,
          provider: CalendarDiscoveryProvider.trakt,
          weekly: false,
          searchKeyword: title,
          originalTitle: originalTitle,
          overview: overview,
          year: year,
          tmdbId: tmdb > 0 ? tmdb : null,
        ),
      );
    }
    return entries.values.toList(growable: false);
  }

  /// 将带显式时区偏移的 ISO-8601 `first_aired` 换算为 Asia/Shanghai (UTC+8) 自然日。
  static DateTime? parseAiredDate(String? firstAired) {
    final raw = firstAired?.trim() ?? '';
    if (raw.isEmpty) return null;
    // 必须包含显式时区标记（Z 或 ±HH:MM / ±HHMM），拒绝裸时间戳。
    if (!RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false).hasMatch(raw)) {
      return null;
    }
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    final shanghai = parsed.toUtc().add(const Duration(hours: 8));
    return DateTime(shanghai.year, shanghai.month, shanghai.day);
  }

  static String extractImage(Map<dynamic, dynamic>? images, String field) {
    if (images == null) return '';
    final list = images[field];
    if (list is! List) return '';
    for (final el in list) {
      if (el is! String) continue;
      final raw = el.trim();
      if (raw.isEmpty) continue;
      String candidate;
      if (raw.startsWith('//')) {
        candidate = 'https:$raw';
      } else if (raw.startsWith('https://') || raw.startsWith('http://')) {
        candidate = raw;
      } else if (raw.contains(':') || raw.startsWith('/')) {
        continue;
      } else {
        candidate = 'https://$raw';
      }
      final parsed = Uri.tryParse(candidate);
      if (parsed != null &&
          parsed.host.isNotEmpty &&
          parsed.userInfo.isEmpty &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        return parsed.toString();
      }
    }
    return '';
  }

  static String _formatIsoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static Map<dynamic, dynamic>? _map(Object? value) =>
      value is Map ? value : null;

  static String _str(Object? value) => value is String ? value.trim() : '';

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.truncateToDouble()) {
      return value.toInt();
    }
    return -1;
  }
}
