/// 换源合并助手：把**外部站点**的线路并入当前详情页线路时需要的两件纯函数。
///
/// 为什么要单独一层：并入后的 [VodPlayLine.flag] 必须**页面内唯一**（详情页
/// 线路 chip 的 key、最近播放标记、外部来源色点都按 flag 索引），而
/// [VodPlayLine.playbackFlag] 又必须**仍然指向目标站点自己的线路标识**——播放
/// 时要拿它回站源解析真实地址。两件事必须分开做，混在一起就会出现
/// 「并入后点播放，站源告诉你没有这条线路」。
///
/// 本文件只依赖协议层，不碰 UI、不做网络请求：
/// 合并规则要能被单测逐条钉住，而不是在浮层里顺手拼字符串。
library;

import 'episode_aggregation.dart' show metadataEpisodeNumber;
import 'protocol.dart';
import 'tmdb_title.dart' show parseChineseNumber, sourceSeasonNumber;

/// 外部线路并入后的显示 flag：`站点名 · 原线路名`。
///
/// [taken] 是页面内已占用的 flag 集合（只读语义，本函数**不**修改它）。
/// 重名时依次追加 ` (2)`、` (3)`……直到不冲突——**不是**无限追加随机串：
/// 后缀必须是可预测的序号，否则用户每次并入看到的名字都不一样。
String externalLineFlag({
  required String siteName,
  required String lineFlag,
  required Set<String> taken,
}) {
  // 空线路名没有可读的"原线路名"，与 [VodPlayLine.displayName] 保持同一个
  // 回落（`线路`），避免并入后出现「A 站 · 」这种悬空的中点。
  final original = lineFlag.trim().isEmpty ? '线路' : lineFlag;
  final base = '$siteName · $original';
  if (!taken.contains(base)) return base;
  var suffix = 2;
  while (taken.contains('$base ($suffix)')) {
    suffix += 1;
  }
  return '$base ($suffix)';
}

/// 把一条外部站点的线路包装成详情页可直接渲染的线路。
///
/// - `flag` 走 [externalLineFlag]，保证页面内唯一；
/// - `sourceFlag` **保留**原 `line.playbackFlag`——播放时靠它定向解析到目标
///   站点自己的线路，而不是回报文里的展示名；
/// - 新 flag 写回 [taken]，让后续并入的行接上序号。
VodPlayLine externalPlayLine({
  required String siteName,
  required VodPlayLine line,
  required Set<String> taken,
}) {
  final flag = externalLineFlag(
    siteName: siteName,
    lineFlag: line.flag,
    taken: taken,
  );
  taken.add(flag);
  return VodPlayLine(
    flag: flag,
    episodes: line.episodes,
    sourceFlag: line.playbackFlag,
  );
}

/// 一条外部线路的**来源路由**：播放时必须按它定向解析到这一个站点。
///
/// 键是并入后的页面内 flag（见 [externalLineFlag]），值是来源站点与它自己的
/// `vod_id`——两者都不是当前全局站源，也绝不能写回全局站源。
class SwapLineRoute {
  const SwapLineRoute({
    required this.siteKey,
    required this.siteName,
    required this.vodId,
    this.shareTitle,
  });

  final String siteKey;
  final String siteName;
  final String vodId;

  /// 仅目录中手选的分享使用；播放仍按原来的站点、资源和 flag 定向。
  final String? shareTitle;

  (String, String)? get shareKey =>
      shareTitle == null ? null : (siteKey, vodId);
}

/// 构造供线路栏与选集面板分组的展示路由；不把本站目录条目冒充为外部换源路由。
Map<String, SwapLineRoute> folderShareRoutes({
  required List<VodPlayLine> lines,
  required String siteKey,
  required String siteName,
  required String vodId,
  required String shareTitle,
  bool fromFolder = false,
  Map<String, SwapLineRoute> externalRoutes = const {},
}) {
  final title = shareTitle.trim();
  if (title.isEmpty || lines.length < 2) return externalRoutes;
  final local = lines
      .where((line) => !externalRoutes.containsKey(line.flag))
      .toList();
  if (local.length < 2) return externalRoutes;

  // 直接点击搜索卡片时没有目录标记，只用不同的编号和明确的子目录作为证据。
  if (!fromFolder) {
    final numbers = <int>{};
    var nested = false;
    for (final line in local) {
      final path = line.playbackFlag.trim();
      final leaf = SwapLineGroup._leaf(path);
      final number = SwapLineGroup._chapterNumber(leaf);
      if (number == null) continue;
      nested = nested || path != leaf;
      numbers.add(number);
    }
    if (!nested || numbers.length < 2) return externalRoutes;
  }

  final route = SwapLineRoute(
    siteKey: siteKey,
    siteName: siteName,
    vodId: vodId,
    shareTitle: title,
  );
  return {for (final line in local) line.flag: route, ...externalRoutes};
}

/// 一条可见线路。篇章持有原始线路对象，不能跨篇章拼接或重排分集。
class SwapLineGroup {
  SwapLineGroup._(this._shareName, VodPlayLine first) : lines = [first];

  final String? _shareName;
  final List<VodPlayLine> lines;

  bool get hasChapters => lines.length > 1;

  int get totalEpisodeCount =>
      lines.fold(0, (count, line) => count + line.episodes.length);

  /// “全部”是显示索引，起播必须回到对应的原线路及其局部下标。
  List<ShareEpisode> get allEpisodes {
    final entries = <ShareEpisode>[];
    for (final line in displayChapters) {
      final name = chapterName(line);
      for (var i = 0; i < line.episodes.length; i++) {
        entries.add(ShareEpisode(line, i, name));
      }
    }
    return entries;
  }

  /// 只重排同类编号的显示位置。原始线路顺序仍决定默认选线和播放路由。
  List<VodPlayLine> get displayChapters {
    if (!hasChapters) return lines;
    final result = List.of(lines);
    final numbered = <(int, int)>[];
    final byEpisode = <(int, int)>[];
    for (final (index, line) in lines.indexed) {
      final number = _chapterNumber(_leaf(line.playbackFlag));
      if (number != null) {
        numbered.add((index, number));
        continue;
      }
      int? first;
      for (final episode in line.episodes) {
        final n = metadataEpisodeNumber(episode.name);
        if (n > 0 && (first == null || n < first)) first = n;
        if (first == 1) break;
      }
      if (first != null) byEpisode.add((index, first));
    }
    for (final entries in [numbered, byEpisode]) {
      if (entries.length < 2) continue;
      final slots = [for (final entry in entries) entry.$1];
      entries.sort((a, b) {
        final order = a.$2.compareTo(b.$2);
        return order != 0 ? order : a.$1.compareTo(b.$1);
      });
      for (final (i, slot) in slots.indexed) {
        result[slot] = lines[entries[i].$1];
      }
    }
    return result;
  }

  static final _chapterPrefix = RegExp(r'^(\d{1,3})(?=$|[.．、:_：\s-])');
  static final _chapterLabel = RegExp(r'第\s*([零〇一二三四五六七八九十两0-9]+)\s*[篇章卷]');

  static int? _chapterNumber(String name) {
    final prefix = _chapterPrefix.firstMatch(name);
    if (prefix != null) return int.tryParse(prefix[1]!);
    final chapter = _chapterLabel.firstMatch(name);
    if (chapter != null) return parseChineseNumber(chapter[1]!);
    final season = sourceSeasonNumber(name);
    return season > 0 ? season : null;
  }

  String get title =>
      hasChapters ? '$_shareName（${lines.length} 篇）' : lines.first.displayName;

  bool contains(String flag) => lines.any((line) => line.flag == flag);

  VodPlayLine lineFor(String selectedFlag) => lines.firstWhere(
    (line) => line.flag == selectedFlag,
    orElse: () => lines.first,
  );

  String chapterName(VodPlayLine line) {
    final path = line.playbackFlag;
    final name = _leaf(path);
    if (name.isEmpty ||
        lines.any(
          (other) =>
              other.flag != line.flag && _leaf(other.playbackFlag) == name,
        )) {
      return path.isEmpty ? line.displayName : path;
    }
    return name;
  }

  static String _leaf(String path) =>
      path.replaceAll('\\', '/').split('/').last.trim();
}

class ShareEpisode {
  const ShareEpisode(this.line, this.episodeIndex, this.chapterName);

  final VodPlayLine line;
  final int episodeIndex;
  final String chapterName;

  VodEpisode get episode => line.episodes[episodeIndex];
}

List<SwapLineGroup> groupSwapLines(
  List<VodPlayLine> lines,
  Map<String, SwapLineRoute> routes,
) {
  final groups = <SwapLineGroup>[];
  final shares = <(String, String), SwapLineGroup>{};
  final names = <String>{};
  for (final line in lines) {
    final route = routes[line.flag];
    final key = route?.shareKey;
    if (route == null || key == null) {
      groups.add(SwapLineGroup._(null, line));
      continue;
    }
    final existing = shares[key];
    if (existing != null) {
      existing.lines.add(line);
      continue;
    }
    final name = externalLineFlag(
      siteName: route.siteName,
      lineFlag: route.shareTitle!,
      taken: names,
    );
    names.add(name);
    final group = SwapLineGroup._(name, line);
    shares[key] = group;
    groups.add(group);
  }
  return groups;
}
