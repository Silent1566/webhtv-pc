import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/protocol.dart';
import 'site_self_check.dart';

class SiteCheckStoredState {
  SiteCheckStoredState({
    this.options = const SiteCheckOptions.defaults(),
    Iterable<SiteCheckReport> reports = const [],
  }) : reports = List.unmodifiable(reports);
  final SiteCheckOptions options;
  final List<SiteCheckReport> reports;
}

/// Stores diagnostic summaries, never runtime input, response payloads or errors.
class SiteCheckStore {
  SiteCheckStore({required String dataDirectory})
    : _root = p.normalize(p.absolute(p.join(dataDirectory, 'site-check')));
  static const _version = 1;
  static const _maxBytes = 1024 * 1024;
  static final Map<String, Future<void>> _tails = {};
  final String _root;

  Future<T> _serial<T>(Future<T> Function() body) {
    final previous = _tails[_root] ?? Future<void>.value();
    final result = previous.then((_) => body());
    late final Future<void> tail;
    tail = result
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_tails[_root], tail)) _tails.remove(_root);
        });
    _tails[_root] = tail;
    return result;
  }

  String _reportPath(String scopeKey) =>
      p.join(_root, 'report-${sha256.convert(utf8.encode(scopeKey))}.json');
  String get _optionsPath => p.join(_root, 'options.json');

  Future<Map<String, Object?>?> _read(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    if (await file.length() > _maxBytes) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['version'] != _version) return null;
      return Map<String, Object?>.from(decoded);
    } on FormatException {
      return null;
    }
  }

  Future<void> _write(String path, Map<String, Object?> value) async {
    final bytes = utf8.encode(jsonEncode(value));
    if (bytes.length > _maxBytes) {
      throw ArgumentError('体检记录超过 1 MiB 存储上限');
    }
    final target = File(path);
    final pending = File('$path.tmp');
    await target.parent.create(recursive: true);
    try {
      await pending.writeAsBytes(bytes, flush: true);
      await pending.rename(path);
    } finally {
      if (await pending.exists()) await pending.delete();
    }
  }

  Future<SiteCheckStoredState> load({
    required String scopeKey,
    required Iterable<Site> currentSites,
  }) {
    final sites = {for (final site in currentSites) site.key: site};
    return _serial(() async {
      final options = _decodeOptions(await _read(_optionsPath));
      final stored = await _read(_reportPath(scopeKey));
      final reports = _decodeReports(stored, sites);
      return SiteCheckStoredState(
        options: options,
        reports: [
          for (final r in reports)
            SiteCheckReport(
              site: r.site,
              status: r.status,
              mode: r.mode,
              checkedAt: r.checkedAt,
              elapsed: r.elapsed,
              stages: r.stages,
              slowThresholdMs: options.slowThresholdMs,
            ),
        ],
      );
    });
  }

  Future<void> saveOptions(SiteCheckOptions options) {
    final normalized = options.normalized();
    return _serial(() async {
      if (normalized.searchKeyword.runes.length > 80) {
        throw ArgumentError('体检搜索词最多 80 个字符');
      }
      await _write(_optionsPath, {
        'version': _version,
        'options': {
          'mode': normalized.mode.name,
          'scope': normalized.scope.name,
          'concurrency': normalized.concurrency,
          'stepTimeoutMs': normalized.stepTimeout.inMilliseconds,
          'slowThresholdMs': normalized.slowThresholdMs,
          'searchKeyword': normalized.searchKeyword,
          'playCheck': normalized.playCheck,
        },
      });
    });
  }

  Future<void> saveReport({
    required String scopeKey,
    required Iterable<SiteCheckReport> reports,
  }) {
    final incoming = reports.where((r) => r.isTerminal).toList();
    return _serial(() async {
      final path = _reportPath(scopeKey);
      final previous = await _read(path);
      final storedSites = <String, Site>{};
      final rows = previous?['reports'];
      if (rows is List) {
        for (final row in rows.take(SiteSelfCheck.maxSites)) {
          if (row is Map && row['key'] is String && row['name'] is String) {
            storedSites[row['key'] as String] = Site(
              key: row['key'] as String,
              name: row['name'] as String,
              type: 0,
              api: '',
            );
          }
        }
      }
      final merged = {
        for (final r in _decodeReports(previous, storedSites)) r.site.key: r,
      };
      for (final report in incoming) {
        merged.remove(report.site.key);
        merged[report.site.key] = report;
      }
      final bounded = merged.values
          .toList()
          .reversed
          .take(SiteSelfCheck.maxSites)
          .toList()
          .reversed;
      await _write(path, {
        'version': _version,
        'reports': [for (final r in bounded) _encodeReport(r)],
      });
    });
  }

  Future<void> clearReport({required String scopeKey}) => _serial(
    () => _write(_reportPath(scopeKey), {
      'version': _version,
      'reports': const [],
    }),
  );

  static SiteCheckOptions _decodeOptions(Map<String, Object?>? data) {
    final value = data?['options'];
    if (value is! Map) return const SiteCheckOptions.defaults();
    return SiteCheckOptions(
      mode: _enum(SiteCheckMode.values, value['mode']) ?? SiteCheckMode.quick,
      scope: _enum(SiteCheckScope.values, value['scope']) ?? SiteCheckScope.all,
      concurrency: value['concurrency'] is int
          ? value['concurrency'] as int
          : 2,
      stepTimeout: Duration(
        milliseconds: value['stepTimeoutMs'] is int
            ? value['stepTimeoutMs'] as int
            : 10000,
      ),
      slowThresholdMs: value['slowThresholdMs'] is int
          ? value['slowThresholdMs'] as int
          : 8000,
      searchKeyword: value['searchKeyword'] is String
          ? value['searchKeyword'] as String
          : '爱',
      playCheck: value['playCheck'] == true,
    ).normalized();
  }

  static T? _enum<T extends Enum>(List<T> values, Object? name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }

  static int? _count(Object? value) =>
      value is int && value >= 0 && value <= 1000000000 ? value : null;

  static List<SiteCheckReport> _decodeReports(
    Map<String, Object?>? data,
    Map<String, Site> sites,
  ) {
    final rows = data?['reports'];
    if (rows is! List) return const [];
    final result = <String, SiteCheckReport>{};
    for (final row in rows.take(SiteSelfCheck.maxSites * 2)) {
      if (row is! Map) continue;
      final site = sites[row['key']];
      final status = _enum(SiteCheckStatus.values, row['status']);
      final mode = _enum(SiteCheckMode.values, row['mode']);
      final elapsed = _count(row['elapsedMs']);
      final checkedAt = row['checkedAt'] is String
          ? DateTime.tryParse(row['checkedAt'] as String)
          : null;
      if (site == null ||
          status == null ||
          mode == null ||
          elapsed == null ||
          checkedAt == null ||
          status == SiteCheckStatus.queued ||
          status == SiteCheckStatus.running ||
          row['stages'] is! List) {
        continue;
      }
      final stages = <SiteCheckStage>[];
      var valid = true;
      for (final step in (row['stages'] as List).take(8)) {
        if (step is! Map) {
          valid = false;
          break;
        }
        final phase = _enum(SiteCheckPhase.values, step['phase']);
        final status = _enum(SiteCheckStageStatus.values, step['status']);
        final items = _count(step['itemCount']);
        final categories = _count(step['categoryCount']);
        final elapsed = _count(step['elapsedMs']);
        if (phase == null ||
            status == null ||
            status == SiteCheckStageStatus.running ||
            items == null ||
            categories == null ||
            elapsed == null) {
          valid = false;
          break;
        }
        stages.add(
          SiteCheckStage(
            phase: phase,
            status: status,
            itemCount: items,
            categoryCount: categories,
            elapsed: Duration(milliseconds: elapsed),
          ),
        );
      }
      if (valid) {
        result[site.key] = SiteCheckReport(
          site: site,
          status: status,
          mode: mode,
          checkedAt: checkedAt,
          stages: stages,
          elapsed: Duration(milliseconds: elapsed),
        );
      }
      if (result.length >= SiteSelfCheck.maxSites) break;
    }
    return result.values.toList();
  }

  static Map<String, Object?> _encodeReport(SiteCheckReport report) => {
    'key': report.site.key,
    'name': report.site.name,
    'status': report.status.name,
    'mode': report.mode.name,
    'checkedAt': (report.checkedAt ?? DateTime.now()).toUtc().toIso8601String(),
    'elapsedMs': report.elapsed.inMilliseconds.clamp(0, 1000000000),
    'stages': [
      for (final stage
          in report.stages
              .where((s) => s.status != SiteCheckStageStatus.running)
              .take(8))
        {
          'phase': stage.phase.name,
          'status': stage.status.name,
          'itemCount': stage.itemCount.clamp(0, 1000000000),
          'categoryCount': stage.categoryCount.clamp(0, 1000000000),
          'elapsedMs': stage.elapsed.inMilliseconds.clamp(0, 1000000000),
        },
    ],
  };
}
