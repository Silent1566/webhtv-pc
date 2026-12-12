/// Bangumi 每日放送周表客户端（对齐安卓 `BangumiCalendarClient`）。
///
/// 多路由回退顺序：`api.kazumi.fyi/p1/calendar` -> `next.bgm.tv/p1/calendar`
/// -> `api.bgm.tv/calendar`。
/// 支持新格式（`{"1": [{"subject": ...}]}`）与旧格式（`[{"weekday": {"id": 1}, "items": [...]}]`）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/following_calendar.dart';
import 'bangumi_service.dart' show bangumiUserAgent;

typedef CalendarHttpGetter = Future<String> Function(
  Uri uri,
  Map<String, String> headers,
);

/// Bangumi 每日放送（周表）抓取与解析。
class BangumiCalendarClient {
  BangumiCalendarClient({
    http.Client? client,
    CalendarHttpGetter? transport,
    this.userAgent = bangumiUserAgent,
    this.timeout = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) : _client = client,
       _transport = transport,
       _clock = clock ?? DateTime.now;

  // ignore_for_file: prefer_initializing_formals
  static const List<String> _coverUpgradeHosts = [
    'lain.bgm.tv',
    'lain.bangumi.tv',
  ];

  static final List<Uri> routes = List.unmodifiable([
    Uri.parse('https://api.kazumi.fyi/p1/calendar'),
    Uri.parse('https://next.bgm.tv/p1/calendar'),
    Uri.parse('https://api.bgm.tv/calendar'),
  ]);

  final http.Client? _client;
  final CalendarHttpGetter? _transport;
  final String userAgent;
  final Duration timeout;
  final DateTime Function() _clock;

  /// 按 Asia/Shanghai (UTC+8) 计算当前自然日，对齐安卓 `ZoneId.of("Asia/Shanghai")`。
  static DateTime shanghaiDateOf(DateTime instant) {
    final shanghai = instant.toUtc().add(const Duration(hours: 8));
    return DateTime(shanghai.year, shanghai.month, shanghai.day);
  }

  Future<List<CalendarDiscoveryEntry>> fetchWeek({DateTime? today}) async {
    final anchor = today != null
        ? DateTime(today.year, today.month, today.day)
        : shanghaiDateOf(_clock());
    final headers = <String, String>{'User-Agent': userAgent};
    Object? lastError;
    for (final uri in routes) {
      try {
        final body = await _get(uri, headers);
        return parseWeek(body, today: anchor);
      } catch (error) {
        lastError = error;
      }
    }
    if (lastError != null) throw lastError;
    throw const HttpException('Bangumi calendar unavailable');
  }

  Future<String> _get(Uri uri, Map<String, String> headers) async {
    final transport = _transport;
    if (transport != null) return transport(uri, headers);
    final ownsClient = _client == null;
    final client = _client ?? http.Client();
    try {
      final response = await client.get(uri, headers: headers).timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Bangumi HTTP ${response.statusCode}', uri: uri);
      }
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    } finally {
      if (ownsClient) client.close();
    }
  }

  static List<CalendarDiscoveryEntry> parseWeek(
    String body, {
    required DateTime today,
  }) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Empty Bangumi calendar');
    }
    final weekStart = followingCalendarWeekStart(
      DateTime(today.year, today.month, today.day),
    );
    final decoded = jsonDecode(trimmed);
    if (decoded is Map) return _parseNext(decoded, weekStart);
    if (decoded is! List) {
      throw const FormatException('Invalid Bangumi calendar response');
    }
    final entries = <String, CalendarDiscoveryEntry>{};
    for (final element in decoded) {
      if (element is! Map) continue;
      final weekday = _map(element['weekday']);
      final weekdayId = _int(weekday?['id']);
      if (weekdayId < 1 || weekdayId > 7) continue;
      final date = DateTime(
        weekStart.year,
        weekStart.month,
        weekStart.day + weekdayId - 1,
      );
      final items = element['items'];
      if (items is! List) continue;
      for (final itemEl in items) {
        if (itemEl is! Map) continue;
        final entry = _parseSubject(itemEl, date);
        if (entry != null) {
          entries.putIfAbsent('${entry.identityKey}|$date', () => entry);
        }
      }
    }
    return entries.values.toList(growable: false);
  }

  static List<CalendarDiscoveryEntry> _parseNext(
    Map<dynamic, dynamic> root,
    DateTime weekStart,
  ) {
    final entries = <String, CalendarDiscoveryEntry>{};
    for (var weekday = 1; weekday <= 7; weekday++) {
      final rows = root['$weekday'];
      if (rows is! List) {
        throw const FormatException('Invalid Bangumi next calendar response');
      }
      final date = DateTime(
        weekStart.year,
        weekStart.month,
        weekStart.day + weekday - 1,
      );
      for (final rowEl in rows) {
        if (rowEl is! Map) continue;
        final subject = _map(rowEl['subject']);
        if (subject == null) continue;
        final entry = _parseSubject(subject, date);
        if (entry != null) {
          entries.putIfAbsent('${entry.identityKey}|$date', () => entry);
        }
      }
    }
    return entries.values.toList(growable: false);
  }

  static CalendarDiscoveryEntry? _parseSubject(
    Map<dynamic, dynamic> subject,
    DateTime date,
  ) {
    final id = _int(subject['id']);
    if (id <= 0) return null;
    final type = _int(subject['type']);
    if (type != 2 || subject['nsfw'] == true) return null;
    final originalName = _str(subject['name']);
    var name = _str(subject['name_cn']);
    if (name.isEmpty) name = _str(subject['nameCN']);
    if (name.isEmpty) name = originalName;
    if (name.isEmpty) return null;
    final airtime = _map(subject['airtime']);
    final premiere = followingCalendarParseIsoDate(
      _firstNonEmpty([
        _str(subject['air_date']),
        _str(subject['date']),
        _str(airtime?['date']),
      ]),
    );
    if (premiere != null && premiere.isAfter(date)) return null;
    final poster = extractPoster(subject);
    final score = _extractScore(subject);
    final subtitle = score.isEmpty ? '' : '★ $score';
    final year = premiere == null ? '' : '${premiere.year}';
    final overview = _firstNonEmpty([
      _str(subject['summary']),
      _str(subject['short_summary']),
    ]);
    return CalendarDiscoveryEntry(
      identityKey: 'bangumi:subject:$id',
      title: name,
      poster: poster,
      subtitle: subtitle,
      date: date,
      provider: CalendarDiscoveryProvider.bangumi,
      weekly: true,
      searchKeyword: name,
      originalTitle: originalName,
      overview: overview,
      year: year,
    );
  }

  static String extractPoster(Map<dynamic, dynamic> subject) {
    final images = _map(subject['images']);
    if (images != null) {
      for (final key in const ['large', 'common', 'medium', 'small']) {
        final candidate = upgradeCoverUrl(_str(images[key]));
        if (candidate.isNotEmpty) return candidate;
      }
    }
    return upgradeCoverUrl(_str(subject['image']));
  }

  static String upgradeCoverUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    final normalized = trimmed.startsWith('//') ? 'https:$trimmed' : trimmed;
    final parsed = Uri.tryParse(normalized);
    if (parsed == null || parsed.host.isEmpty || parsed.userInfo.isNotEmpty) {
      return '';
    }
    final scheme = parsed.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return '';
    if (scheme == 'http' && _coverUpgradeHosts.contains(parsed.host.toLowerCase())) {
      return parsed.replace(scheme: 'https').toString();
    }
    return parsed.toString();
  }

  static String _extractScore(Map<dynamic, dynamic> subject) {
    final rating = _map(subject['rating']);
    final raw = rating != null && rating.containsKey('score')
        ? rating['score']
        : subject['score'];
    if (raw is! num) return '';
    final val = raw.toDouble();
    if (!val.isFinite || val <= 0 || val > 10) return '';
    var formatted = val.toString();
    if (formatted.contains('.')) {
      formatted = formatted.replaceFirst(RegExp(r'0+$'), '');
      formatted = formatted.replaceFirst(RegExp(r'\.$'), '');
    }
    return formatted;
  }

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

  static String _firstNonEmpty(List<String> values) {
    for (final v in values) {
      if (v.isNotEmpty) return v;
    }
    return '';
  }
}
