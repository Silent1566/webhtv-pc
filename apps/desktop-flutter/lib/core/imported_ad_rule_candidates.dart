import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../services/log_service.dart';
import 'ad_rule_library.dart';
import 'ad_rules.dart';
import 'protocol.dart';

const String importedAdRuleCandidatesFileName =
    'imported_ad_rule_candidates.json';
const int _version = 1, _maxItems = 200, _maxValues = 32, _maxStored = 500;
final RegExp _host = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?\.)+[a-z0-9-]{2,63}$',
  caseSensitive: false,
);

class ImportedAdRuleCandidate {
  ImportedAdRuleCandidate({
    required this.id,
    required this.fingerprint,
    required this.name,
    required this.sourceConfigName,
    required this.sourceConfigUrlHash,
    required this.sourceRuleName,
    required this.sourceType,
    required this.riskLevel,
    required this.status,
    required List<String> hosts,
    required List<String> regex,
    required List<String> exclude,
    required List<String> reasons,
    required this.confidence,
    required this.firstSeenAt,
    required this.lastSeenAt,
    required this.seenCount,
    this.libraryRuleId,
  }) : hosts = List.unmodifiable(hosts),
       regex = List.unmodifiable(regex),
       exclude = List.unmodifiable(exclude),
       reasons = List.unmodifiable(reasons);
  final String id,
      fingerprint,
      name,
      sourceConfigName,
      sourceConfigUrlHash,
      sourceRuleName,
      sourceType,
      riskLevel,
      status;
  final List<String> hosts, regex, exclude, reasons;
  final double confidence;
  final int firstSeenAt, lastSeenAt, seenCount;
  final String? libraryRuleId;
  Map<String, Object?> toJson() => {
    'id': id,
    'fingerprint': fingerprint,
    'name': name,
    'sourceConfigName': sourceConfigName,
    'sourceConfigUrlHash': sourceConfigUrlHash,
    'sourceRuleName': sourceRuleName,
    'sourceType': sourceType,
    'riskLevel': riskLevel,
    'status': status,
    'hosts': hosts,
    'regex': regex,
    'exclude': exclude,
    'reasons': reasons,
    'confidence': confidence,
    'firstSeenAt': firstSeenAt,
    'lastSeenAt': lastSeenAt,
    'seenCount': seenCount,
    'libraryRuleId': libraryRuleId,
  };
  static ImportedAdRuleCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      String s(String k) => raw[k] as String;
      List<String> l(String k) {
        final x = raw[k];
        if (x is! List || x.any((e) => e is! String)) {
          throw const FormatException();
        }
        return List<String>.from(x);
      }

      final c = ImportedAdRuleCandidate(
        id: s('id'),
        fingerprint: s('fingerprint'),
        name: s('name'),
        sourceConfigName: s('sourceConfigName'),
        sourceConfigUrlHash: s('sourceConfigUrlHash'),
        sourceRuleName: s('sourceRuleName'),
        sourceType: s('sourceType'),
        riskLevel: s('riskLevel'),
        status: s('status'),
        hosts: l('hosts'),
        regex: l('regex'),
        exclude: l('exclude'),
        reasons: l('reasons'),
        confidence: (raw['confidence'] as num).toDouble(),
        firstSeenAt: raw['firstSeenAt'] as int,
        lastSeenAt: raw['lastSeenAt'] as int,
        seenCount: raw['seenCount'] as int,
        libraryRuleId: raw['libraryRuleId'] as String?,
      );
      if (c.id.isEmpty ||
          c.fingerprint.isEmpty ||
          !['pending', 'imported', 'ignored'].contains(c.status) ||
          !['ads', 'rules'].contains(c.sourceType)) {
        return null;
      }
      return c;
    } catch (_) {
      return null;
    }
  }

  ImportedAdRuleCandidate copyWith({
    String? status,
    String? libraryRuleId,
    int? lastSeenAt,
    int? seenCount,
  }) => ImportedAdRuleCandidate(
    id: id,
    fingerprint: fingerprint,
    name: name,
    sourceConfigName: sourceConfigName,
    sourceConfigUrlHash: sourceConfigUrlHash,
    sourceRuleName: sourceRuleName,
    sourceType: sourceType,
    riskLevel: riskLevel,
    status: status ?? this.status,
    hosts: hosts,
    regex: regex,
    exclude: exclude,
    reasons: reasons,
    confidence: confidence,
    firstSeenAt: firstSeenAt,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    seenCount: seenCount ?? this.seenCount,
    libraryRuleId: libraryRuleId ?? this.libraryRuleId,
  );
}

List<ImportedAdRuleCandidate> analyzeInterfaceAdRules({
  required Map<String, Object?> config,
  required String sourceName,
  required String sourceUrl,
}) {
  final sh = _hash(_normalizeUrl(sourceUrl));
  final out = <String, ImportedAdRuleCandidate>{};
  final now = DateTime.now().millisecondsSinceEpoch;
  void add({
    required String type,
    required List<String> hosts,
    required List<String> regex,
    required List<String> exclude,
    required String name,
    required String risk,
    List<String> reasons = const [],
  }) {
    final fp = _contentFingerprint(type, hosts, regex, exclude);
    out.putIfAbsent(
      fp,
      () => ImportedAdRuleCandidate(
        id: 'candidate-$fp',
        fingerprint: fp,
        name: '$sourceName · $name',
        sourceConfigName: sourceName,
        sourceConfigUrlHash: sh,
        sourceRuleName: name,
        sourceType: type,
        riskLevel: risk,
        status: 'pending',
        hosts: hosts,
        regex: regex,
        exclude: exclude,
        reasons: reasons,
        confidence: risk == 'low' ? 0.9 : 0.65,
        firstSeenAt: now,
        lastSeenAt: now,
        seenCount: 1,
      ),
    );
  }

  final ads = config['ads'];
  if (ads is List) {
    for (final x in ads.take(_maxItems)) {
      if (x is! String) continue;
      final h = _normalizeHost(x);
      if (h != null) {
        add(
          type: 'ads',
          hosts: [h],
          regex: const [],
          exclude: const [],
          name: h,
          risk: 'low',
          reasons: const ['订阅 ads 字段中的有效广告域名'],
        );
      }
    }
  }
  final rules = config['rules'];
  if (rules is List) {
    for (final raw in rules.take(_maxItems)) {
      if (raw is! Map) continue;
      final n = raw['name'],
          hs = raw['hosts'],
          pro = raw['regex'],
          ad = raw['exclude'];
      if (n is! String ||
          n.isEmpty ||
          (n.toLowerCase().contains(RegExp(r'script|sniff|嗅探|脚本')) ||
              raw.containsKey('script') ||
              raw.containsKey('sniff'))) {
        continue;
      }
      if (hs is! List ||
          hs.isEmpty ||
          hs.length > _maxValues ||
          hs.any((x) => x is! String || !_validPlaylistHost(x))) {
        continue;
      }
      if (pro is! List ||
          pro.isEmpty ||
          pro.length > _maxValues ||
          pro.any((x) => x is! String || !_safePattern(x))) {
        continue;
      }
      if (ad is! List ||
          ad.isEmpty ||
          ad.length > _maxValues ||
          ad.any((x) => x is! String || !_safePattern(x) || !_hasAdSignal(x))) {
        continue;
      }
      final hosts = hs.cast<String>().map((x) => x.toLowerCase()).toList()
        ..sort();
      final adsRe = ad.cast<String>().map((x) => x.trim()).toList()..sort();
      final protects = pro.cast<String>().map((x) => x.trim()).toList()..sort();
      add(
        type: 'rules',
        hosts: hosts,
        regex: adsRe,
        exclude: protects,
        name: n,
        risk: 'medium',
        reasons: const [
          '保留清单适用主机范围',
          'Android exclude 广告条件映射为分片规则',
          'Android regex 正片保护映射为排除条件',
        ],
      );
    }
  }
  return List.unmodifiable(out.values.take(_maxItems));
}

String? _normalizeHost(String x) {
  var s = x.trim();
  if (s.isEmpty || s.contains('*')) return null;
  try {
    final u = Uri.parse(s.contains('://') ? s : 'https://$s');
    if (u.host.isEmpty) return null;
    s = u.host.toLowerCase();
  } catch (_) {
    return null;
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  return _host.hasMatch(s) ? s : null;
}

bool _validPlaylistHost(String x) =>
    !x.contains('*') && !x.contains('://') && _host.hasMatch(x.trim());
String _normalizeUrl(String x) {
  try {
    final u = Uri.parse(x);
    return Uri(
      scheme: u.scheme,
      host: u.host,
      port: u.hasPort ? u.port : null,
      path: u.path,
    ).toString();
  } catch (_) {
    return x;
  }
}

String _hash(String x) => sha256.convert(utf8.encode(x)).toString();
bool _safePattern(String x) {
  final p = x.trim();
  if (p.isEmpty ||
      p.length > kMaxRuleRegexLength ||
      safeRuleRegex(p, caseSensitive: false) == null) {
    return false;
  }
  if (p.contains(r'\n') ||
      p.contains(r'\r') ||
      p.contains(r'[\s\S]') ||
      p.contains('(?s') ||
      p.contains('(?m') ||
      p == ' .*'.trim() ||
      p == '.+' ||
      p == r'^.*$' ||
      p.contains(r'\1') ||
      p.contains(r'\2') ||
      RegExp(r'\([^)]*[+*][^)]*\)[+*{]').hasMatch(p) ||
      RegExp(r'\([^)]*\|[^)]*\)[+*{]').hasMatch(p)) {
    return false;
  }
  try {
    if (RegExp(p).hasMatch('') || RegExp(p).hasMatch('\n')) return false;
  } catch (_) {
    return false;
  }
  return true;
}

bool _hasAdSignal(String p) => RegExp(
  r'ad|ads|advert|promo|commercial|sponsor|preroll|midroll|广告|推广|插播',
  caseSensitive: false,
).hasMatch(p);

class ImportedAdRuleCandidateStore {
  ImportedAdRuleCandidateStore({required this.path, this.log}) {
    _load();
  }
  final String path;
  final LogService? log;
  List<ImportedAdRuleCandidate> _entries = const [];
  String? _loadError;
  bool get writable => _loadError == null;
  String? get loadError => _loadError;
  List<ImportedAdRuleCandidate> get entries => _entries;
  List<ImportedAdRuleCandidate> get pending =>
      List.unmodifiable(_entries.where((x) => x.status == 'pending'));
  void _load() {
    try {
      final f = File(path);
      if (!f.existsSync()) return;
      final d = jsonDecode(f.readAsStringSync());
      if (d is! Map || d['version'] != _version || d['entries'] is! List) {
        throw const FormatException();
      }
      final rows = <ImportedAdRuleCandidate>[];
      for (final x in d['entries'] as List) {
        final c = ImportedAdRuleCandidate.fromJson(x);
        if (c == null) throw const FormatException();
        rows.add(c);
      }
      if (rows.length > _maxStored) throw const FormatException();
      _entries = List.unmodifiable(rows);
    } catch (_) {
      _loadError = 'Candidate store unreadable';
      log?.warning(_loadError!, scope: 'ad-rules-candidates');
    }
  }

  bool merge(
    List<ImportedAdRuleCandidate> incoming, {
    required AdRuleLibraryStore library,
  }) {
    if (!writable || !library.writable) return false;
    final next = List<ImportedAdRuleCandidate>.of(_entries);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final c in incoming) {
      if (!_validCandidate(c)) continue;
      final i = next.indexWhere((x) => x.fingerprint == c.fingerprint);
      if (i < 0) {
        if (next.length < _maxStored) next.add(c);
        continue;
      }
      final old = next[i];
      var status = old.status;
      var link = old.libraryRuleId;
      if (status == 'imported') {
        final matched = library.entries.where(
          (e) => e.id == link || _entryFingerprint(e) == old.fingerprint,
        );
        if (matched.isEmpty) {
          status = 'pending';
        } else {
          link = matched.first.id;
        }
      }
      next[i] = old.copyWith(
        status: status,
        libraryRuleId: link,
        lastSeenAt: now,
        seenCount: old.seenCount + 1,
      );
    }
    return _save(next);
  }

  int ignoreCandidates(Iterable<String> ids) {
    if (!writable) return 0;
    final wanted = ids.toSet();
    var count = 0;
    final next = <ImportedAdRuleCandidate>[];
    for (final c in _entries) {
      if (wanted.contains(c.id) && c.status == 'pending') {
        next.add(c.copyWith(status: 'ignored'));
        count++;
      } else {
        next.add(c);
      }
    }
    return _save(next) ? count : 0;
  }

  int importCandidates(
    Iterable<String> ids, {
    required AdRuleLibraryStore library,
    bool enabled = false,
  }) {
    if (!writable || !library.writable) return 0;
    final wanted = ids.toSet();
    var next = List<ImportedAdRuleCandidate>.of(_entries);
    var count = 0;
    for (var i = 0; i < next.length; i++) {
      final c = next[i];
      if (!wanted.contains(c.id) ||
          c.status != 'pending' ||
          !_validCandidate(c)) {
        continue;
      }
      final id = 'candidate-rule-${c.fingerprint}';
      final owned = library.entries.where(
        (e) => e.id == c.libraryRuleId || e.id == id,
      );
      final duplicates = owned.isNotEmpty
          ? owned
          : library.entries.where((e) => _entryFingerprint(e) == c.fingerprint);
      if (duplicates.isNotEmpty) {
        next[i] = c.copyWith(
          status: 'imported',
          libraryRuleId: duplicates.first.id,
        );
        count++;
        continue;
      }
      final hls = c.sourceType == 'rules'
          ? [
              {
                'id': 'candidate-hls-${c.fingerprint}',
                'playlistHostSuffixes': c.hosts,
                'segmentUrlRegex': c.regex,
                'excludeUrlRegex': c.exclude,
              },
            ]
          : <Map<String, Object?>>[];
      if (!library.add(
        AdRuleEntry(
          id: id,
          name: c.name,
          enabled: enabled,
          ads: c.sourceType == 'ads' ? c.hosts : const [],
          hlsRules: hls,
          source: kAdRuleSourceImported,
        ),
      )) {
        return 0;
      }
      next[i] = c.copyWith(status: 'imported', libraryRuleId: id);
      count++;
    }
    if (count == 0) return 0;
    return _save(next) ? count : 0;
  }

  String? backupAndStartOver() {
    if (_loadError == null) return null;
    try {
      final f = File(path);
      String? backup;
      if (f.existsSync()) {
        backup = '$path.corrupt-${DateTime.now().millisecondsSinceEpoch}';
        f.renameSync(backup);
      }
      _entries = const [];
      _loadError = null;
      if (!_save(const [])) {
        _loadError = 'Candidate recovery failed';
        return null;
      }
      return backup;
    } catch (_) {
      return null;
    }
  }

  bool _save(List<ImportedAdRuleCandidate> rows) {
    try {
      if (rows.length > _maxStored) return false;
      final tmp = File('$path.tmp');
      if (!tmp.parent.existsSync()) tmp.parent.createSync(recursive: true);
      tmp.writeAsStringSync(
        jsonEncode({
          'version': _version,
          'entries': [for (final x in rows) x.toJson()],
        }),
        flush: true,
      );
      tmp.renameSync(path);
      _entries = List.unmodifiable(rows);
      return true;
    } catch (_) {
      log?.warning(
        'Candidate store write failed',
        scope: 'ad-rules-candidates',
      );
      return false;
    }
  }
}

List<String> _sorted(Iterable<String> values) =>
    values.toSet().toList()..sort();
Map<String, Object?> _candidateHls(
  List<String> hosts,
  List<String> patterns,
  List<String> protection,
) => {
  'id': 'candidate',
  'playlistHostSuffixes': hosts,
  'segmentUrlRegex': patterns,
  'excludeUrlRegex': protection,
};
String _contentFingerprint(
  String type,
  List<String> hosts,
  List<String> patterns,
  List<String> protection,
) {
  if (type == 'ads') {
    return _hash(jsonEncode({'ads': _sorted(hosts), 'hlsRules': <Object?>[]}));
  }
  return _semanticFingerprint(const [], [
    _candidateHls(hosts, patterns, protection),
  ]);
}

String _entryFingerprint(AdRuleEntry e) =>
    _semanticFingerprint(e.ads, e.hlsRules);
String _semanticFingerprint(List<String> ads, List<Map<String, Object?>> hls) {
  final rules = HlsAdRule.listFrom(hls);
  if (rules.length != hls.length) return '';
  final canonical =
      rules
          .map(
            (r) => jsonEncode({
              'playlistHostSuffixes': _sorted(
                r.playlistHostSuffixes.map((s) => s.trim().toLowerCase()),
              ),
              'playlistHostRegex': _sorted(r.playlistHostRegex),
              'hostSuffixes': _sorted(
                r.hostSuffixes.map((s) => s.trim().toLowerCase()),
              ),
              'segmentUrlRegex': _sorted(r.segmentUrlRegex),
              'excludeUrlRegex': _sorted(r.excludeUrlRegex),
              'minDuration': r.minDuration,
              'maxDuration': r.maxDuration,
              'requireDiscontinuity': r.requireDiscontinuity,
              'requireCrossDomain': r.requireCrossDomain,
              'minimumSignals': r.minimumSignals,
              'playlistPath': r.playlistPath,
            }),
          )
          .toSet()
          .toList()
        ..sort();
  final hosts = AdRuleSet.fromConfig(AppConfig(ads: ads)).adHosts;
  return _hash(jsonEncode({'ads': _sorted(hosts), 'hlsRules': canonical}));
}

bool _validCandidate(ImportedAdRuleCandidate c) {
  if (c.hosts.isEmpty ||
      c.hosts.length > _maxValues ||
      c.regex.length > _maxValues ||
      c.exclude.length > _maxValues) {
    return false;
  }
  if (c.sourceType == 'ads') {
    if (c.regex.isNotEmpty ||
        c.exclude.isNotEmpty ||
        c.hosts.any((h) => _normalizeHost(h) != h)) {
      return false;
    }
  } else if (c.sourceType == 'rules') {
    if (c.hosts.any((h) => !_validPlaylistHost(h)) ||
        c.regex.isEmpty ||
        c.exclude.isEmpty ||
        c.regex.any((p) => !_safePattern(p) || !_hasAdSignal(p)) ||
        c.exclude.any((p) => !_safePattern(p))) {
      return false;
    }
  } else {
    return false;
  }
  return c.fingerprint ==
          _contentFingerprint(c.sourceType, c.hosts, c.regex, c.exclude) &&
      c.id == 'candidate-${c.fingerprint}';
}
