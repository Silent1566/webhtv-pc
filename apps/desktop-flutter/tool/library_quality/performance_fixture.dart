import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:webhtv_pc/core/protocol.dart';
import 'package:webhtv_pc/services/app_paths.dart';
import 'package:webhtv_pc/services/log_service.dart';
import 'package:webhtv_pc/services/storage.dart';
import 'package:webhtv_pc/state/app_state.dart';

const performanceSizes = [100, 1000, 5000];
const performanceFontFamily = 'LibraryPerformanceCJK';
const performanceSearch = 'needle';

class PerformanceData {
  PerformanceData(this.count) {
    captions = List.generate(
      count,
      (i) => (
        title:
            '${i % 10 == 0 ? "needle" : "library"} 星海漫游 ${i.toString().padLeft(5, "0")}',
        subtitle: '国语中字 · 第${i % 24 + 1}集',
      ),
    );
    home = SiteResult(
      list: [
        for (var i = 0; i < count; i++)
          Vod(
            vodId: '$i',
            vodName: captions[i].title,
            vodRemarks: captions[i].subtitle,
          ),
      ],
    );
    history = [
      for (var i = 0; i < count; i++)
        PlaybackHistory(
          id: i + 1,
          siteKey: 'fixture',
          vodId: '$i',
          vodName: captions[i].title,
          flag: '线路一',
          episodeName: captions[i].subtitle,
          episodeId: '$i',
          positionMs: 120000,
          durationMs: 3600000,
          updatedAt: 1700000000000 - i,
        ),
    ];
    favorites = [
      for (var i = 0; i < count; i++)
        FavoriteEntry(
          id: i + 1,
          kind: 'vod',
          siteKey: 'fixture',
          targetId: '$i',
          title: captions[i].title,
          subtitle: captions[i].subtitle,
          updatedAt: 1700000000000 - i,
        ),
    ];
  }

  final int count;
  late final List<({String title, String subtitle})> captions;
  late final SiteResult home;
  late final List<PlaybackHistory> history;
  late final List<FavoriteEntry> favorites;
  String get fingerprint => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            for (var i = 0; i < count; i++)
              [
                i,
                captions[i].title,
                captions[i].subtitle,
                history[i].updatedAt,
              ],
          ]),
        ),
      )
      .toString();
}

class PerformanceState extends AppState {
  PerformanceState(this.data, Directory temp)
    : super(
        paths: AppPaths.resolve(
          overrides: {
            'roaming': temp.path,
            'local': temp.path,
            'xdgConfig': temp.path,
            'xdgData': temp.path,
            'xdgCache': temp.path,
            'xdgState': temp.path,
          },
        ),
        log: LogService(),
        warmAutoRoutes: false,
      );

  final PerformanceData data;
  final historyLibraryInputCounts = <int>[];
  final searchInputCounts = <int>[];
  final searchKeywords = <String>[];
  @override
  bool get hasConfig => true;
  @override
  Site get selectedSite => Site(key: 'fixture', name: '离线片库', type: 1, api: '');
  @override
  SiteResult get homeResult => data.home;

  // Return the complete synthetic result to stress the real history grouping and
  // lazy grid builder without coupling the benchmark to SQLite.
  @override
  List<PlaybackHistory> recentHistory({int limit = 100, String? sourceKey}) {
    return data.history;
  }

  @override
  List<PlaybackHistory> historyLibrary({String? sourceKey}) {
    historyLibraryInputCounts.add(data.history.length);
    return data.history;
  }

  @override
  List<PlaybackHistory> searchHistoryLibrary(
    String keyword, {
    String? sourceKey,
  }) {
    historyLibraryInputCounts.add(data.history.length);
    searchInputCounts.add(data.history.length);
    searchKeywords.add(keyword);
    return data.history
        .where(
          (row) =>
              row.vodName.contains(keyword) ||
              row.episodeName.contains(keyword),
        )
        .toList();
  }

  @override
  List<PlaybackHistory> searchHistory(String keyword, {String? sourceKey}) {
    return searchHistoryLibrary(keyword, sourceKey: sourceKey);
  }

  @override
  List<FavoriteEntry> favorites({String? kind}) => data.favorites;
}

Future<Map<String, Object?>> loadPerformanceEnvironment() async {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) throw StateError('FLUTTER_ROOT is required');
  final font = File(
    Platform.environment['LIBRARY_CJK_FONT'] ??
        '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  );
  final bytes = font.readAsBytesSync();
  final hash = sha256.convert(bytes).toString();
  if (hash !=
      'b76b0433203017ca80401b2ee0dd69350349871c4b19d504c34dbdd80541690a') {
    throw StateError('Unexpected CJK font SHA256: $hash');
  }
  await (FontLoader(
    performanceFontFamily,
  )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  final icons = File(
    '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync()))))
      .load();
  return {
    'os': Platform.operatingSystem,
    'os_version': Platform.operatingSystemVersion,
    'dart_version': Platform.version,
    'processors': Platform.numberOfProcessors,
    'flutter': jsonDecode(
      File('$root/bin/cache/flutter.version.json').readAsStringSync(),
    ),
    'font_path': font.path,
    'font_sha256': hash,
    'font_family': performanceFontFamily,
    'icon_sha256': sha256.convert(icons.readAsBytesSync()).toString(),
  };
}

Map<String, Object> performanceStatistics(List<int> values) {
  final sorted = [...values]..sort();
  int rank(double percentile) =>
      sorted[(percentile * sorted.length).ceil() - 1];
  return {
    'raw_micros': values,
    'median_micros': rank(.5),
    'p95_micros': rank(.95),
    'min_micros': sorted.first,
    'max_micros': sorted.last,
    'samples': values.length,
  };
}
