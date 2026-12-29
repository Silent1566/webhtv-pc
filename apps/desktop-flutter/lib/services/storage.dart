/// SQLite 存储层（§15、§16）。
///
/// 表结构与设计文档 §16.2 对齐：`configs`、`sites`、`history`、`favorites`、
/// `search_cache`、`site_health`、`spider_logs`。
///
/// 约束：
/// - 数据库损坏或不可写时不得阻塞启动，调用方以“降级为无历史”的方式继续；
/// - 敏感 Header 不明文入库（§16.3）：站点 header 只保存键名与指纹；
/// - 数据库 schema 版本化，便于后续迁移。
library;

import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../core/android_sync.dart';
import '../core/app_error.dart';
import '../core/config_failover.dart';
import '../core/config_loader.dart' show configContentDigest;
import '../core/danmaku_match.dart';
import '../core/following.dart';
import '../core/protocol.dart';
import '../core/site_injection.dart';
import '../core/skip_segments.dart';
import '../core/source_key.dart';
import '../core/subtitle_provider.dart';
import '../core/tmdb_credential_ingress.dart';
import '../core/tmdb_identity.dart';
import '../core/webdav_sync.dart'
    show webDavEpisodeIdDigest, webDavSourceDigest;

/// 归一化媒体类型：只认 `movie` / `tv`，其余回空串。
///
/// 对齐安卓 `History.normalizeMediaType` 的收敛方向——不认识的类型**不参与**
/// TMDB 聚合，避免电影与剧集命名空间里相同的数字 ID 被误合并。
String normalizeMediaTypeValue(String? raw) {
  final value = (raw ?? '').trim().toLowerCase();
  return value == 'movie' || value == 'tv' ? value : '';
}

/// 播放历史（§15.1）。
class PlaybackHistory {
  const PlaybackHistory({
    required this.id,
    required this.siteKey,
    required this.vodId,
    required this.vodName,
    this.vodPic,
    required this.flag,
    required this.episodeName,
    required this.episodeId,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
    this.completed = false,
    this.sourceKey = '',
    this.vodYear = '',
    this.tmdbId = 0,
    this.mediaType = '',
  });

  final int id;
  final String siteKey;
  final String vodId;
  final String vodName;
  final String? vodPic;
  final String flag;
  final String episodeName;
  final String episodeId;
  final int positionMs;
  final int durationMs;
  final int updatedAt;
  final bool completed;

  /// 记录归属的播放源（见 core/source_key.dart）。
  ///
  /// 空串表示「迁移前/来源不明」：查询时对所有源可见，
  /// 保证升级后既有历史不凭空消失；下一次写入会重写成具体源。
  final String sourceKey;

  /// 作品年份（可空串）。用于同名聚合的年份消歧，见
  /// `core/history_grouping.dart`。
  final String vodYear;

  /// TMDB 数字 ID；0 = 未绑定（迁移前的旧行一律为 0，不回填猜测）。
  final int tmdbId;

  /// `movie` / `tv`；空串 = 未绑定。
  final String mediaType;

  /// 是否带可用的 TMDB 身份（ID 与类型都齐）。
  bool get hasTmdbIdentity =>
      tmdbId > 0 && (mediaType == 'movie' || mediaType == 'tv');

  double get progress {
    if (durationMs <= 0) return 0;
    final ratio = positionMs / durationMs;
    return ratio.clamp(0.0, 1.0);
  }

  int get progressPercent => (progress * 100).round();

  static PlaybackHistory fromRow(Row row) => PlaybackHistory(
    id: row['id'] as int,
    siteKey: row['site_key'] as String,
    vodId: row['vod_id'] as String,
    vodName: row['vod_name'] as String,
    vodPic: row['vod_pic'] as String?,
    flag: row['flag'] as String,
    episodeName: row['episode_name'] as String,
    episodeId: row['episode_id'] as String,
    positionMs: row['position_ms'] as int,
    durationMs: row['duration_ms'] as int,
    updatedAt: row['updated_at'] as int,
    completed: (row['completed'] as int) != 0,
    sourceKey: (row['source_key'] as String?) ?? '',
    vodYear: (row['vod_year'] as String?) ?? '',
    tmdbId: (row['tmdb_id'] as int?) ?? 0,
    mediaType: (row['media_type'] as String?) ?? '',
  );
}

/// 收藏条目（§15.2）。
class FavoriteEntry {
  const FavoriteEntry({
    required this.id,
    required this.kind,
    required this.siteKey,
    required this.targetId,
    required this.title,
    this.subtitle,
    this.vodPic = '',
    this.sourceDigest = '',
    required this.updatedAt,
  });

  final int id;

  /// `site`、`vod` 或 `group`。
  final String kind;
  final String siteKey;
  final String targetId;
  final String title;
  final String? subtitle;

  /// 不可逆的播放源标识；无来源的旧收藏或其他协议写入的记录保持空值。
  final String sourceDigest;

  /// 海报地址（v9 起）。旧收藏与安卓同步来的收藏为空串——同步协议里没有海报，
  /// 卡片据此显示占位图。
  final String vodPic;
  final int updatedAt;

  static FavoriteEntry fromRow(Row row) => FavoriteEntry(
    id: row['id'] as int,
    kind: row['kind'] as String,
    siteKey: row['site_key'] as String,
    targetId: row['target_id'] as String,
    title: row['title'] as String,
    subtitle: row['subtitle'] as String?,
    sourceDigest: (row['source_digest'] as String?) ?? '',
    vodPic: (row['vod_pic'] as String?) ?? '',
    updatedAt: row['updated_at'] as int,
  );
}

/// 配置记录（§7.5 “能记录配置名称、URL、更新时间、站点数、直播数”）。
class ConfigRecord {
  const ConfigRecord({
    required this.id,
    required this.name,
    required this.origin,
    required this.updatedAt,
    required this.siteCount,
    required this.liveCount,
    this.contentType,
    this.repositoryIndex,
    this.repositoryEntries = const [],
    this.backupUrls = const [],
    this.json = const {},
    this.isActive = false,
    this.sourceKey = '',
    this.bridgeDevice = '',
    this.bridgeInterfaceKey = '',
    this.bridgeConfigUrl = '',
    this.bridgeTransport = '',
    this.etag = '',
    this.lastModified = '',
    this.contentHash = '',
    this.lastCheckedAt,
    this.lastCheckError,
    this.lastUsedAt,
  });

  final int id;
  final String name;
  final String origin;
  final DateTime updatedAt;

  /// 成功切换或导入使用的时间；内容刷新不改变它，旧记录为 null。
  final DateTime? lastUsedAt;

  final int siteCount;
  final int liveCount;
  final String? contentType;
  final int? repositoryIndex;
  final List<ConfigRepositoryEntry> repositoryEntries;

  /// 同一配置的备用地址（按回退优先级排序，不含主地址 [origin]）。
  final List<String> backupUrls;

  /// 完整配置 JSON，用于重启后恢复（未知字段原样保留）。
  final Map<String, Object?> json;
  final bool isActive;

  /// 播放源身份（见 core/source_key.dart）。
  /// 桥接源形如 `bridge|<deviceUuid>|<interfaceKey>`，本机源形如 `local|<origin>`。
  final String sourceKey;

  /// 桥接设备地址（仅桥接源非空）。
  final String bridgeDevice;

  /// 安卓端 Config.interfaceKey（仅桥接源非空；空值表示旧协议记录）。
  final String bridgeInterfaceKey;

  /// 该源在安卓端的真实配置地址（/vod/api?ac=config&configKey=...）。
  ///
  /// 推送历史必须发这个值：空值表示不知道该源的安卓地址，
  /// 宁可不推送也不能发设备网关地址——安卓 Config.find 查不到就会 insert，
  /// 凭空多出一行「桥接源」。
  final String bridgeConfigUrl;

  /// 内部传输标记：`''` = 老 HTTP 桥接，`'adb'` = 管理型（runtime 拥有网关）。
  ///
  /// 不是用户可见身份：`source_key` 仍是唯一的来源身份；这一列只回答
  /// 「这条记录的网关/转发归谁拥有」，决定播放路径要不要经过老的
  /// `AndroidPlaybackBridge`（它会自己 `adb forward`，与 runtime 抢转发所有权）。
  final String bridgeTransport;

  /// 上一轮刷新拿到的条件请求校验值：下一轮原样带回，服务端答 304 就省掉下载。
  final String etag;
  final String lastModified;

  /// 上一次落库的内容摘要（[configRecordContentHash]），增量刷新据此判断
  /// 「拉到了但内容没变」。
  final String contentHash;

  /// 上一次后台检查的时间与失败原因；两者都不进入 [updatedAt] 语义——
  /// 「更新」时间只表达内容变化，检查时间表达「有没有去看过」。
  final DateTime? lastCheckedAt;
  final String? lastCheckError;

  AppConfig? get config => json.isEmpty ? null : _decode(json);

  static AppConfig? _decode(Map<String, Object?> value) {
    try {
      return parseConfigRecord(value);
    } catch (_) {
      return null;
    }
  }

  static ConfigRecord fromRow(Row row) {
    final rawJson = row['json'] as String?;
    final entriesRaw = row['repository_entries'] as String?;
    return ConfigRecord(
      id: row['id'] as int,
      name: row['name'] as String,
      origin: row['origin'] as String,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
      lastUsedAt: row['last_used_at'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(row['last_used_at'] as int),
      siteCount: row['site_count'] as int,
      liveCount: row['live_count'] as int,
      contentType: row['content_type'] as String?,
      repositoryIndex: row['repository_index'] as int?,
      repositoryEntries:
          entriesRaw == null || entriesRaw.isEmpty
          ? const []
          : (jsonDecode(entriesRaw) as List)
                .map(ConfigRepositoryEntry.fromJson)
                .whereType<ConfigRepositoryEntry>()
                .toList(),
      backupUrls: _decodeConfigBackupUrls(
        row['backup_urls'],
        primary: (row['origin'] as String?) ?? '',
      ),
      json: rawJson == null || rawJson.isEmpty
          ? const {}
          : TmdbCredentialIngress.stripRootField((jsonDecode(rawJson) as Map)),
      isActive: (row['is_active'] as int? ?? 0) != 0,
      sourceKey: (row['source_key'] as String?) ?? '',
      bridgeDevice: (row['bridge_device'] as String?) ?? '',
      bridgeInterfaceKey: (row['bridge_interface_key'] as String?) ?? '',
      bridgeConfigUrl: (row['bridge_config_url'] as String?) ?? '',
      bridgeTransport: (row['bridge_transport'] as String?) ?? '',
      etag: (row['etag'] as String?) ?? '',
      lastModified: (row['last_modified'] as String?) ?? '',
      contentHash: (row['content_hash'] as String?) ?? '',
      lastCheckedAt: row['last_checked_at'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(row['last_checked_at'] as int),
      lastCheckError: row['last_check_error'] as String?,
    );
  }
}

List<String> _decodeConfigBackupUrls(Object? raw, {String primary = ''}) {
  if (raw is! String || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return List<String>.unmodifiable(
      normalizeConfigBackupAddresses(primary, decoded.whereType<String>()),
    );
  } catch (_) {
    return const [];
  }
}

/// 站点健康统计（§14.2）。
class SiteHealth {
  const SiteHealth({
    required this.siteKey,
    required this.homeOk,
    required this.homeTotal,
    required this.categoryOk,
    required this.categoryTotal,
    required this.detailOk,
    required this.detailTotal,
    required this.playOk,
    required this.playTotal,
    required this.avgLatencyMs,
    this.lastError,
    required this.updatedAt,
  });

  final String siteKey;
  final int homeOk;
  final int homeTotal;
  final int categoryOk;
  final int categoryTotal;
  final int detailOk;
  final int detailTotal;
  final int playOk;
  final int playTotal;
  final int avgLatencyMs;
  final String? lastError;
  final DateTime updatedAt;

  /// 成功率，无样本时返回 null（UI 显示“暂无数据”而不是 0%）。
  static double? rate(int ok, int total) => total == 0 ? null : ok / total;

  static SiteHealth fromRow(Row row) => SiteHealth(
    siteKey: row['site_key'] as String,
    homeOk: row['home_ok'] as int,
    homeTotal: row['home_total'] as int,
    categoryOk: row['category_ok'] as int,
    categoryTotal: row['category_total'] as int,
    detailOk: row['detail_ok'] as int,
    detailTotal: row['detail_total'] as int,
    playOk: row['play_ok'] as int,
    playTotal: row['play_total'] as int,
    avgLatencyMs: row['avg_latency_ms'] as int,
    lastError: row['last_error'] as String?,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int),
  );
}

/// 存储打开结果：失败时 [database] 为 null，调用方降级运行。
class StoreOpenResult {
  const StoreOpenResult({this.database, this.error});

  final AppDatabase? database;
  final String? error;

  bool get succeeded => database != null;
}

/// 数据库封装。
class AppDatabase {
  AppDatabase._(this._db);

  final Database _db;

  /// 必须订阅同步流：异步事件到达时，远端 apply 的作用域可能已退出。
  /// 不暴露行数据，订阅者只能安排延迟任务，不能在 SQLite 回调中重入。
  Stream<void> get portableUpdates => _db.updatesSync
      .where(
        (change) => const {
          'history',
          'history_deletions',
          'favorites',
          'configs',
        }.contains(change.tableName),
      )
      .map<void>((_) {});

  /// 当前 schema 版本。
  ///
  /// - `1` → `2`：Phase 4 新增四张 TMDB 表（`docs/phase4/design/03` §6.1）；
  /// - `2` → `3`：Phase 5 新增 `history_deletions` 删除标记表
  ///   （`docs/phase5/design/02` §4.5）；
  /// - `3` → `4`：Phase 9 新增 `skip_segments`（片头片尾）、`subtitle_match`
  ///   与 `danmaku_match`（字幕/弹幕匹配记忆），见 `docs/phase9/design/01`–`02`；
  /// - `4` → `5`：Phase 9 站点注入（`injected_sites`），见 `README.md` P1-2；
  /// - `5` → `6`：Phase 9 追番（`following`），见 `README.md` P2-1；
  /// - `6` → `7`：播放源身份（`source_key`）。`configs` 加法式加列；
  ///   `history` 与 `history_deletions` 需要**重建表**——唯一键要从
  ///   `(site_key, …)` 扩成 `(source_key, site_key, …)`，而 SQLite 不能
  ///   `ALTER` 唯一约束。重建前先留 `history_backup_v6` 底表。
  /// - `7` → `8`：历史同名聚合所需的作品身份（`vod_year`、`tmdb_id`、
  ///   `media_type`）。**纯加法式**：三列默认值分别是空串 / 0 / 空串，
  ///   旧行升级后一律「身份未知」，聚合时自然回退到按片名分组。
  /// - `8` → `9`：收藏卡片所需的海报（`favorites.vod_pic`）。**纯加法式**：
  ///   默认空串，旧收藏与安卓同步来的收藏一律「无海报」，卡片渲染占位图。
  /// - `9` → `10`：AI 季集逐集映射（`ai_season_episode_mappings`）。**纯加法式**：
  ///   旧库打开后自动获得新表，既有绑定/进度行不受影响。
  /// - 10 → 11：按来源/站点/作品/标题隔离的观影元数据表，只加表。
  /// - 11 → 12：启动后台增量刷新所需的条件请求校验值与检查记录
  ///   （`configs.etag`、`last_modified`、`content_hash`、`last_checked_at`、
  ///   `last_check_error`）。**纯加法式**：旧库按现有内容回填摘要，
  ///   因此升级后的第一次后台刷新不会把「没变」误判成「变了」。
  /// - 12 → 13：桥接记录的**内部传输标记**（`configs.bridge_transport`）。
  ///   纯加法式：旧行读回 `''` = 老 HTTP 桥接，`'adb'` 只由管理型
  ///   （runtime 拥有网关/转发的）导入写入。`source_key` 语义不动
  ///   （`parseSourceKey` 把第 3 段之后折叠进 `interfaceKey`，加段就是改身份）。
  ///
  /// - 13 → 14：WebDAV订阅名称/地址的独立观察基线，不复用缓存刷新时间。
  /// - 14 → 15：配置最近成功使用时间（`configs.last_used_at`），独立于内容更新。
  /// - 15 → 16：配置备用地址（`configs.backup_urls`，JSON 字符串数组）。**纯加法式**：
  ///   旧行默认 `'[]'`，主地址仍由 `origin` 持有。
  /// - 16 → 17：收藏来源摘要（仅用于 Mesh 对应，旧记录不猜来源）。
  /// - 17 → 18：按源记录明确清空历史的时间，不从旧单集墓碑推断。
  ///
  /// 除 v7 的两张表之外，升级都是**加法式**（`CREATE TABLE IF NOT EXISTS` 或
  /// `ALTER TABLE ADD COLUMN`）：旧库打开后自动获得新表/新列且不丢数据，
  /// 无需分支式升级逻辑。
  static const int schemaVersion = 18;

  /// 打开数据库；失败返回错误原因而不是抛出，保证启动不被阻塞（§16.3）。
  static StoreOpenResult open(String path) {
    try {
      final db = sqlite3.open(path);
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA foreign_keys = ON;');
      final instance = AppDatabase._(db);
      instance._migrate();
      return StoreOpenResult(database: instance);
    } catch (error) {
      return StoreOpenResult(error: '$error');
    }
  }

  /// Open an existing database without migration or write access.
  static AppDatabase openReadOnly(String path) =>
      AppDatabase._(sqlite3.open(path, mode: OpenMode.readOnly));

  /// 内存数据库，用于单元测试。
  static AppDatabase inMemory() {
    final db = sqlite3.openInMemory();
    final instance = AppDatabase._(db);
    instance._migrate();
    return instance;
  }

  void _migrate() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS configs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        origin TEXT NOT NULL,
        content_type TEXT,
        repository_index INTEGER,
        repository_entries TEXT,
        json TEXT NOT NULL,
        site_count INTEGER NOT NULL DEFAULT 0,
        live_count INTEGER NOT NULL DEFAULT 0,
        is_active INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS config_sites (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        config_id INTEGER NOT NULL REFERENCES configs(id) ON DELETE CASCADE,
        site_key TEXT NOT NULL,
        name TEXT NOT NULL,
        type INTEGER NOT NULL,
        header_key_names TEXT NOT NULL DEFAULT '',
        enabled INTEGER NOT NULL DEFAULT 1,
        last_used_at INTEGER,
        UNIQUE(config_id, site_key)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        source_key TEXT NOT NULL DEFAULT '',
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        vod_name TEXT NOT NULL,
        vod_pic TEXT,
        flag TEXT NOT NULL DEFAULT '',
        episode_name TEXT NOT NULL DEFAULT '',
        episode_id TEXT NOT NULL DEFAULT '',
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        completed INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        vod_year TEXT NOT NULL DEFAULT '',
        tmdb_id INTEGER NOT NULL DEFAULT 0,
        media_type TEXT NOT NULL DEFAULT '',
        UNIQUE(source_key, site_key, vod_id, flag, episode_id)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_history_updated ON history(updated_at DESC);',
    );
    _db.execute('''
      CREATE TABLE IF NOT EXISTS favorites (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        site_key TEXT NOT NULL,
        target_id TEXT NOT NULL,
        title TEXT NOT NULL,
        subtitle TEXT,
        vod_pic TEXT NOT NULL DEFAULT '',
        source_digest TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL,
        UNIQUE(kind, site_key, target_id)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS search_cache (
        keyword TEXT NOT NULL,
        site_key TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (keyword, site_key)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS site_health (
        site_key TEXT PRIMARY KEY,
        home_ok INTEGER NOT NULL DEFAULT 0,
        home_total INTEGER NOT NULL DEFAULT 0,
        category_ok INTEGER NOT NULL DEFAULT 0,
        category_total INTEGER NOT NULL DEFAULT 0,
        detail_ok INTEGER NOT NULL DEFAULT 0,
        detail_total INTEGER NOT NULL DEFAULT 0,
        play_ok INTEGER NOT NULL DEFAULT 0,
        play_total INTEGER NOT NULL DEFAULT 0,
        avg_latency_ms INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        updated_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS spider_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        site_key TEXT NOT NULL,
        level TEXT NOT NULL,
        message TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    _migrateTmdb();
    _migrateAiSeasonMappings();
    _migrateEpisodeManualBindings();
    _migrateSync();
    _migratePlaybackExtras();
    _migrateSiteInjection();
    _migrateFollowing();
    _migrateSources();
    _migrateHistoryIdentity();
    _migrateFavorites();
    _migrateConfigRefreshState();
    _migrateBridgeTransport();
    _migrateConfigBackupUrls();
    _addConfigColumn('last_used_at', 'INTEGER');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS webdav_subscription_observations (
        config_id INTEGER PRIMARY KEY REFERENCES configs(id) ON DELETE CASCADE,
        origin TEXT NOT NULL,
        name TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      INSERT OR IGNORE INTO webdav_subscription_observations(config_id, origin, name, updated_at)
      SELECT id, origin, name, updated_at FROM configs;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS webdav_subscription_insert AFTER INSERT ON configs
      BEGIN
        INSERT OR REPLACE INTO webdav_subscription_observations(config_id, origin, name, updated_at)
        VALUES(NEW.id, NEW.origin, NEW.name, NEW.updated_at);
      END;
    ''');
    _db.execute('''
      CREATE TRIGGER IF NOT EXISTS webdav_subscription_identity AFTER UPDATE OF name, origin ON configs
      WHEN NEW.name != OLD.name OR NEW.origin != OLD.origin
      BEGIN
        INSERT INTO webdav_subscription_observations(config_id, origin, name, updated_at)
        VALUES(NEW.id, NEW.origin, NEW.name, MAX(1, CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)))
        ON CONFLICT(config_id) DO UPDATE SET origin=excluded.origin, name=excluded.name,
          updated_at=MAX(excluded.updated_at, webdav_subscription_observations.updated_at + 1);
      END;
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS viewing_metadata (
        source_key TEXT NOT NULL,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        source_title TEXT NOT NULL,
        metadata TEXT NOT NULL,
        PRIMARY KEY(source_key, site_key, vod_id, source_title)
      );
    ''');
    _stripLegacyTmdbRootCredentials();
    _db.execute(
      "INSERT INTO meta(key, value) VALUES('schema_version', '$schemaVersion') "
      'ON CONFLICT(key) DO UPDATE SET value=excluded.value;',
    );
  }

  /// 旧库里的根订阅 key 不再进入记录读取或数据库快照导出。
  void _stripLegacyTmdbRootCredentials() {
    for (final row in _db.select('SELECT id, json FROM configs;')) {
      final raw = row['json'] as String;
      final ingress = TmdbCredentialIngress.extractRootAndStrip(raw);
      if (raw == ingress.sanitizedJson) continue;
      _db.execute('UPDATE configs SET json=? WHERE id=?;', [
        ingress.sanitizedJson,
        row['id'],
      ]);
    }
  }

  /// Phase 5 · 删除标记表（`docs/phase5/design/02` §4.5）。
  ///
  /// 上游的删除墓碑同步仍是「待实现」，PC 侧本阶段只做**最小可行的墓碑
  /// 替代方案**：记录「我删过这条，删除时刻是 T」。远端再推来
  /// `updatedAt < T` 的旧记录时跳过插入，于是被删掉的记录**不会复活**。
  ///
  /// 为什么必须单独一张表：合并裁决（`design/02` §4.4）里
  /// `local == null` 的分支是**插入**——这正是「复活」的路径。
  /// 只有本地记得「我删过」，才能把它与「从没见过这条」区分开。
  ///
  /// 同样是加法式迁移，不需要分支升级逻辑。
  void _migrateSync() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS history_source_clears (
        source_key TEXT PRIMARY KEY,
        deleted_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS history_deletions (
        source_key TEXT NOT NULL DEFAULT '',
        match_key TEXT NOT NULL,
        site_key TEXT NOT NULL DEFAULT '',
        vod_id TEXT NOT NULL DEFAULT '',
        flag TEXT NOT NULL DEFAULT '',
        episode_id TEXT NOT NULL DEFAULT '',
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY(source_key, match_key)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_history_deletions_at '
      'ON history_deletions(deleted_at DESC);',
    );
  }

  /// Phase 9 · 播放增强的三张表（`docs/phase9/design/01`–`02`）。
  ///
  /// - `skip_segments`：按「影片」保存片头/片尾标记（不是按集：同一部剧各集
  ///   的片头片尾通常一致，按集存会让用户逐集标记）；
  /// - `subtitle_match` / `danmaku_match`：按「站点 + 影片 + 集名」记住用户
  ///   手动选择，避免每次播放都重新搜索。
  ///
  /// 全部加法式，不改既有表。
  void _migratePlaybackExtras() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS skip_segments (
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        opening_ms INTEGER,
        ending_ms INTEGER,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY(site_key, vod_id)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS subtitle_match (
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        episode_name TEXT NOT NULL,
        provider_id TEXT NOT NULL,
        asset_id TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        language TEXT NOT NULL DEFAULT '',
        url TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL,
        PRIMARY KEY(site_key, vod_id, episode_name)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS danmaku_match (
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        episode_name TEXT NOT NULL,
        provider_id TEXT NOT NULL,
        entry_id TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        episode TEXT NOT NULL DEFAULT '',
        url TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL,
        PRIMARY KEY(site_key, vod_id, episode_name)
      );
    ''');
  }

  /// Phase 9 · 站点注入表（`README.md` P1-2）。
  ///
  /// 注入站点与用户导入的配置**分开存放**：配置记录保持原样，注入在读取时合并，
  /// 删除注入即恢复原配置，不会污染导出/同步的配置 JSON。
  void _migrateSiteInjection() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS injected_sites (
        key TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        type INTEGER NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1,
        json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
  }

  /// Phase 4 · TMDB 元数据增强的四张新表（`docs/phase4/design/03` §6.1）。
  ///
  /// 全部为**加法式**新增：不改动任何既有表的列或主键，因此无需分支式迁移，
  /// 旧数据库打开后自动获得新表且不丢数据（§6.2）。
  void _migrateTmdb() {
    // 媒体匹配（`01` §2.3）
    _db.execute('''
      CREATE TABLE IF NOT EXISTS tmdb_matches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        config_id INTEGER NOT NULL DEFAULT 0,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        source_title TEXT NOT NULL DEFAULT '',
        scope TEXT NOT NULL,
        tmdb_id INTEGER NOT NULL,
        media_type TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        subtitle TEXT,
        overview TEXT,
        poster_url TEXT,
        backdrop_url TEXT,
        credit TEXT,
        rating REAL NOT NULL DEFAULT 0,
        original_language TEXT NOT NULL DEFAULT '',
        origin_country TEXT NOT NULL DEFAULT '',
        manual INTEGER NOT NULL DEFAULT 0,
        manual_titles TEXT,
        matched_at INTEGER NOT NULL,
        UNIQUE(config_id, site_key, vod_id, source_title, scope)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tmdb_matches_identity '
      'ON tmdb_matches(config_id, media_type, tmdb_id);',
    );

    // 线路级季度绑定（`02` §5.1）
    _db.execute('''
      CREATE TABLE IF NOT EXISTS tmdb_season_bindings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        config_id INTEGER NOT NULL DEFAULT 0,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        source_title TEXT NOT NULL DEFAULT '',
        flag_key TEXT NOT NULL DEFAULT '',
        tmdb_id INTEGER NOT NULL,
        media_type TEXT NOT NULL DEFAULT 'tv',
        mode TEXT NOT NULL,
        season_number INTEGER,
        source_fingerprint TEXT NOT NULL DEFAULT '',
        source_episode_count INTEGER NOT NULL DEFAULT 0,
        tmdb_season_episode_count INTEGER NOT NULL DEFAULT 0,
        segments TEXT,
        version INTEGER NOT NULL DEFAULT 1,
        updated_at INTEGER NOT NULL,
        UNIQUE(config_id, site_key, vod_id, source_title, flag_key)
      );
    ''');

    // 季度→线路索引（`02` §5.5）
    _db.execute('''
      CREATE TABLE IF NOT EXISTS tmdb_route_bindings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        config_id INTEGER NOT NULL DEFAULT 0,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        flag_key TEXT NOT NULL,
        source_flag TEXT NOT NULL DEFAULT '',
        source_fingerprint TEXT NOT NULL DEFAULT '',
        tmdb_id INTEGER NOT NULL,
        media_type TEXT NOT NULL DEFAULT 'tv',
        scope_kind TEXT NOT NULL,
        season_numbers TEXT NOT NULL DEFAULT '',
        segments TEXT,
        updated_at INTEGER NOT NULL,
        UNIQUE(config_id, site_key, vod_id, flag_key)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tmdb_route_identity '
      'ON tmdb_route_bindings(config_id, tmdb_id, media_type);',
    );

    // 季度进度（`02` §6.1）
    _db.execute('''
      CREATE TABLE IF NOT EXISTS tmdb_season_progress (
        config_id INTEGER NOT NULL DEFAULT 0,
        media_type TEXT NOT NULL DEFAULT 'tv',
        tmdb_id INTEGER NOT NULL,
        season_number INTEGER NOT NULL,
        episode_number INTEGER NOT NULL DEFAULT 0,
        position_ms INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        source_flag TEXT NOT NULL DEFAULT '',
        source_episode_name TEXT NOT NULL DEFAULT '',
        source_episode_url TEXT NOT NULL DEFAULT '',
        source_history_key TEXT NOT NULL DEFAULT '',
        source_binding_key TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (config_id, media_type, tmdb_id, season_number)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tmdb_season_progress_history '
      'ON tmdb_season_progress(config_id, source_history_key);',
    );
  }

  /// Task5 · AI 季集逐集映射表（安卓 `AiEpisodeSeasonService` 应用结果持久化）。
  ///
  /// 加法式新增：不改动任何既有表，旧数据库打开后自动获得本表且不丢数据；
  /// `mappings` 是 `[{sourceIndex, seasonNumber, episodeNumber}]` 的 JSON，
  /// `snapshot` 是确认时的**顺序敏感**逐集指纹，读取时不一致即判 stale；
  /// `status` / `skipped_source_indexes` 保真保存应用结果（partial 读回不能被
  /// 谎报成完整 applied）。
  void _migrateAiSeasonMappings() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS ai_season_episode_mappings (
        config_id INTEGER NOT NULL DEFAULT 0,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        source_title TEXT NOT NULL DEFAULT '',
        flag_key TEXT NOT NULL DEFAULT '',
        tmdb_id INTEGER NOT NULL DEFAULT 0,
        media_type TEXT NOT NULL DEFAULT '',
        mode TEXT NOT NULL,
        season_number INTEGER NOT NULL DEFAULT -1,
        confidence REAL NOT NULL DEFAULT 0,
        mappings TEXT NOT NULL DEFAULT '[]',
        snapshot TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'applied',
        skipped_source_indexes TEXT NOT NULL DEFAULT '[]',
        updated_at INTEGER NOT NULL,
        UNIQUE(config_id, site_key, vod_id, source_title, flag_key)
      );
    ''');
    // v10 早期的表没有这两列：逐列补齐，不重建表、不丢行。
    _addAiSeasonMappingColumn('status', "TEXT NOT NULL DEFAULT 'applied'");
    _addAiSeasonMappingColumn(
      'skipped_source_indexes',
      "TEXT NOT NULL DEFAULT '[]'",
    );
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ai_season_mappings_scope '
      'ON ai_season_episode_mappings(config_id, site_key, vod_id);',
    );
  }

  /// 给 `ai_season_episode_mappings` 补列（幂等：已存在即跳过）。
  void _addAiSeasonMappingColumn(String name, String declaration) {
    final columns = _db
        .select('PRAGMA table_info(ai_season_episode_mappings);')
        .map((row) => row['name'] as String? ?? '')
        .toSet();
    if (columns.contains(name)) return;
    _db.execute(
      'ALTER TABLE ai_season_episode_mappings ADD COLUMN $name $declaration;',
    );
  }

  /// 集级手动匹配表（`episode_manual_match_service` 的持久化底座）。
  ///
  /// 加法式新增：不改动任何既有表，旧数据库打开后自动获得本表且不丢数据。
  /// `anchors` 是 `[{sourceIndex, sourceName, seasonNumber, episodeNumber,
  /// spread}]` 的 JSON；不存全局快照——锚点自带 `sourceName` 自校验，失效按
  /// 逐条 `relocate` 判定（与 AI 表「整批 stale」语义不同）。
  void _migrateEpisodeManualBindings() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS episode_manual_bindings (
        config_id INTEGER NOT NULL DEFAULT 0,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        source_title TEXT NOT NULL DEFAULT '',
        flag_key TEXT NOT NULL DEFAULT '',
        tmdb_id INTEGER NOT NULL DEFAULT 0,
        media_type TEXT NOT NULL DEFAULT '',
        anchors TEXT NOT NULL DEFAULT '[]',
        updated_at INTEGER NOT NULL,
        UNIQUE(config_id, site_key, vod_id, source_title, flag_key)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_episode_manual_bindings_scope '
      'ON episode_manual_bindings(config_id, site_key, vod_id);',
    );
  }

  /// Phase 9 · 追番表（`docs/phase9/README.md` P2-1）。
  ///
  /// 主键 `(series_key, season)`：同一部剧的不同季各自一条。
  /// `has_update` / `unwatched` 不落库，由模型按水位实时算，避免两处漂移。
  void _migrateFollowing() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS following (
        series_key TEXT NOT NULL,
        season INTEGER NOT NULL DEFAULT 0,
        site_key TEXT NOT NULL,
        vod_id TEXT NOT NULL,
        vod_name TEXT NOT NULL,
        vod_pic TEXT,
        flag TEXT NOT NULL DEFAULT '',
        source_flag TEXT NOT NULL DEFAULT '',
        tracked_season INTEGER NOT NULL DEFAULT 0,
        latest_released_season INTEGER NOT NULL DEFAULT 0,
        latest_released_episode INTEGER NOT NULL DEFAULT 0,
        season_released_episodes INTEGER NOT NULL DEFAULT 0,
        season_total_episodes INTEGER NOT NULL DEFAULT 0,
        watched_episode INTEGER NOT NULL DEFAULT 0,
        read_watermark INTEGER NOT NULL DEFAULT 0,
        last_notified_episode INTEGER NOT NULL DEFAULT 0,
        last_notified_at INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT '',
        next_air_at INTEGER NOT NULL DEFAULT 0,
        next_check_at INTEGER NOT NULL DEFAULT 0,
        failure_count INTEGER NOT NULL DEFAULT 0,
        last_error TEXT NOT NULL DEFAULT '',
        latest_episode_name TEXT NOT NULL DEFAULT '',
        latest_episode_target TEXT NOT NULL DEFAULT '',
        metadata_updated_at INTEGER NOT NULL DEFAULT 0,
        last_checked_at INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1,
        notify_enabled INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY(series_key, season)
      );
    ''');
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_following_next_check '
      'ON following(next_check_at ASC);',
    );
  }

  /// 6 → 7 · 播放源身份（`source_key`）。
  ///
  /// ## 为什么要重建 `history`
  ///
  /// 桥接多个源之后，两个源可以有**同名 `site_key`**（T4 站点 key 由源自己
  /// 定义，跨源不唯一）。旧的 `UNIQUE(site_key, vod_id, flag, episode_id)`
  /// 会让两个源的同一条记录互相覆盖——用户会看到「在看 A 源，B 源的进度被改了」。
  ///
  /// 唯一键必须变成 `(source_key, site_key, vod_id, flag, episode_id)`，
  /// 而 SQLite 无法 `ALTER` 唯一约束，只能「建新表 → 搬数据 → 换名」。
  ///
  /// ## 为什么先留底表
  ///
  /// `DROP TABLE` 之后数据就只剩一份。先 `CREATE TABLE history_backup_v6`
  /// 把 V6 的行原样存下来，迁移半途失败也能人工取证/回填。
  ///
  /// 全部步骤幂等：按 `PRAGMA table_info` 判断，重复打开旧库不会重复重建。
  void _migrateSources() {
    _addConfigColumn('source_key', "TEXT NOT NULL DEFAULT ''");
    _addConfigColumn('bridge_device', "TEXT NOT NULL DEFAULT ''");
    _addConfigColumn('bridge_interface_key', "TEXT NOT NULL DEFAULT ''");
    _addConfigColumn('bridge_config_url', "TEXT NOT NULL DEFAULT ''");
    _rebuildHistoryWithSourceKey();
    _rebuildHistoryDeletionsWithSourceKey();
  }

  /// 加法式加列：列已存在则跳过（`ALTER TABLE` 不能重复执行）。
  void _addConfigColumn(String name, String declaration) {
    final columns = _columnsOf('configs');
    if (columns.contains(name)) return;
    _db.execute('ALTER TABLE configs ADD COLUMN $name $declaration;');
  }

  Set<String> _columnsOf(String table) => _db
      .select('PRAGMA table_info($table);')
      .map((row) => row['name'] as String)
      .toSet();

  /// v11 → v12：启动后台增量刷新的状态列。
  ///
  /// 为什么把「内容摘要」回填而不留给第一次刷新去填：摘要是「内容有没有变」的
  /// 唯一依据，空摘要等于「从没见过这份内容」，升级后第一次启动就会把每条配置
  /// 当成变了而重写一遍——用户看到的是所有「更新」时间集体跳一次，当前配置
  /// 还会在启动瞬间重拉首页。回填一次就把这段假变化消掉。
  void _migrateConfigRefreshState() {
    _addConfigColumn('etag', "TEXT NOT NULL DEFAULT ''");
    _addConfigColumn('last_modified', "TEXT NOT NULL DEFAULT ''");
    _addConfigColumn('content_hash', "TEXT NOT NULL DEFAULT ''");
    _addConfigColumn('last_checked_at', 'INTEGER');
    _addConfigColumn('last_check_error', 'TEXT');
    for (final row in _db.select(
      "SELECT id, json FROM configs WHERE content_hash = '';",
    )) {
      final raw = (row['json'] as String?) ?? '';
      if (raw.isEmpty) continue;
      try {
        final json = Map<String, Object?>.from(jsonDecode(raw) as Map);
        _db.execute('UPDATE configs SET content_hash=? WHERE id=?;', [
          configRecordContentHash(json),
          row['id'],
        ]);
      } catch (_) {
        // 内容坏了不在这里修：留给刷新/重新导入路径，打开数据库不能因此失败。
      }
    }
  }

  /// v12 → v13：桥接记录的内部传输标记（`configs.bridge_transport`）。
  ///
  /// 为什么是「配置上的列」而不是「按连接描述查表判断」：标记必须跟着记录走。
  /// 只靠新的连接描述文件推断的话，用户删掉/换掉描述后这条记录会被**静默**
  /// 重新归类成老 HTTP 桥接，播放路径就会走老 `adb forward`（与 runtime 争夺
  /// 转发所有权）。空串 = 老 HTTP 桥接，正是旧行该有的解释。
  void _migrateBridgeTransport() {
    _addConfigColumn('bridge_transport', "TEXT NOT NULL DEFAULT ''");
  }

  /// v15 → v16：同一配置的备用地址列表（`configs.backup_urls`）。
  ///
  /// 纯加法式：默认 `'[]'`，主地址继续由 `origin` 持有；顺序即回退优先级。
  void _migrateConfigBackupUrls() {
    _addConfigColumn('backup_urls', "TEXT NOT NULL DEFAULT '[]'");
  }

  /// `history` 重建：唯一键加入 `source_key`。
  void _rebuildHistoryWithSourceKey() {
    if (_columnsOf('history').contains('source_key')) return;
    _db.execute('BEGIN IMMEDIATE;');
    try {
      _db.execute('CREATE TABLE history_backup_v6 AS SELECT * FROM history;');
      _db.execute('''
        CREATE TABLE history_v7 (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          source_key TEXT NOT NULL DEFAULT '',
          site_key TEXT NOT NULL,
          vod_id TEXT NOT NULL,
          vod_name TEXT NOT NULL,
          vod_pic TEXT,
          flag TEXT NOT NULL DEFAULT '',
          episode_name TEXT NOT NULL DEFAULT '',
          episode_id TEXT NOT NULL DEFAULT '',
          position_ms INTEGER NOT NULL DEFAULT 0,
          duration_ms INTEGER NOT NULL DEFAULT 0,
          completed INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER NOT NULL,
          UNIQUE(source_key, site_key, vod_id, flag, episode_id)
        );
      ''');
      _db.execute('''
        INSERT INTO history_v7(
          id, source_key, site_key, vod_id, vod_name, vod_pic, flag,
          episode_name, episode_id, position_ms, duration_ms, completed,
          updated_at)
        SELECT id, '', site_key, vod_id, vod_name, vod_pic, flag,
          episode_name, episode_id, position_ms, duration_ms, completed,
          updated_at
        FROM history;
      ''');
      _db.execute('DROP TABLE history;');
      _db.execute('ALTER TABLE history_v7 RENAME TO history;');
      // `DROP TABLE` 会连带删掉旧索引，重建一次。
      _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_history_updated '
        'ON history(updated_at DESC);',
      );
      _db.execute('COMMIT;');
    } catch (error) {
      _db.execute('ROLLBACK;');
      throw AppError(
        AppErrorKind.storage,
        '升级历史表（按源隔离）失败',
        detail: '$error',
        cause: error,
      );
    }
  }

  /// `history_deletions` 重建：删除墓碑也必须按源隔离。
  ///
  /// 不隔离的话，在 A 源删掉一条记录会连 B 源同 key 的记录一起挡住
  /// （墓碑键是 `siteKey\0vodId\0flag\0episodeId`，不含源）。
  void _rebuildHistoryDeletionsWithSourceKey() {
    if (_columnsOf('history_deletions').contains('source_key')) return;
    _db.execute('BEGIN IMMEDIATE;');
    try {
      _db.execute('''
        CREATE TABLE history_deletions_v7 (
          source_key TEXT NOT NULL DEFAULT '',
          match_key TEXT NOT NULL,
          site_key TEXT NOT NULL DEFAULT '',
          vod_id TEXT NOT NULL DEFAULT '',
          flag TEXT NOT NULL DEFAULT '',
          episode_id TEXT NOT NULL DEFAULT '',
          deleted_at INTEGER NOT NULL,
          PRIMARY KEY(source_key, match_key)
        );
      ''');
      _db.execute('''
        INSERT INTO history_deletions_v7(
          source_key, match_key, site_key, vod_id, flag, episode_id,
          deleted_at)
        SELECT '', match_key, site_key, vod_id, flag, episode_id, deleted_at
        FROM history_deletions;
      ''');
      _db.execute('DROP TABLE history_deletions;');
      _db.execute(
        'ALTER TABLE history_deletions_v7 RENAME TO history_deletions;',
      );
      _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_history_deletions_at '
        'ON history_deletions(deleted_at DESC);',
      );
      _db.execute('COMMIT;');
    } catch (error) {
      _db.execute('ROLLBACK;');
      throw AppError(
        AppErrorKind.storage,
        '升级删除标记表（按源隔离）失败',
        detail: '$error',
        cause: error,
      );
    }
  }

  /// 7 → 8 · 历史同名聚合所需的作品身份（`vod_year` / `tmdb_id` / `media_type`）。
  ///
  /// ## 为什么是加法式而不是重建表
  ///
  /// 唯一键不需要变：聚合是**读视图**（`core/history_grouping.dart` 把多行
  /// 投影成一张卡），写入仍然是「每集一条记录」。重建表只会白白承担搬迁风险。
  ///
  /// ## 为什么旧行不回填
  ///
  /// 旧行确实没法可靠回填：历史表里没有 `tmdbId`，而按片名去反查 TMDB 属于
  /// 「猜」——安卓 §18 明确要求「不根据展示标题猜测回填」。这些行升级后
  /// 保持 `tmdb_id = 0`，聚合时走片名分组；用户下次播放到该作品时，
  /// 由播放器写入真实 TMDB 身份，那张卡自动升级为 TMDB 聚合。
  void _migrateHistoryIdentity() {
    _addHistoryColumn('vod_year', "TEXT NOT NULL DEFAULT ''");
    _addHistoryColumn('tmdb_id', 'INTEGER NOT NULL DEFAULT 0');
    _addHistoryColumn('media_type', "TEXT NOT NULL DEFAULT ''");
    _db.execute(
      'CREATE INDEX IF NOT EXISTS idx_history_tmdb '
      'ON history(media_type, tmdb_id);',
    );
  }

  /// 加法式加列：列已存在则跳过（`ALTER TABLE` 不能重复执行）。
  void _addHistoryColumn(String name, String declaration) {
    final columns = _columnsOf('history');
    if (columns.contains(name)) return;
    _db.execute('ALTER TABLE history ADD COLUMN $name $declaration;');
  }

  /// 收藏海报（v9）和来源摘要（v17）。
  ///
  /// 卡片要把收藏渲染成和最近观看同一套海报格，而 v8 及以前的收藏只有
  /// 片名与备注。加法式补列：旧行取默认空串，由 UI 决定占位表现。
  void _migrateFavorites() {
    final columns = _columnsOf('favorites');
    for (final name in ['vod_pic', 'source_digest']) {
      if (!columns.contains(name)) {
        _db.execute(
          "ALTER TABLE favorites ADD COLUMN $name TEXT NOT NULL DEFAULT '';",
        );
      }
    }
  }
  // -------------------------------------------------------------------------
  // 追番（Phase 9 P2-1）
  // -------------------------------------------------------------------------

  List<Following> followings() => _db
      .select('SELECT * FROM following ORDER BY updated_at DESC;')
      .map(_followingFromRow)
      .toList();

  Following? following(String seriesKey, int season) {
    final rows = _db.select(
      'SELECT * FROM following WHERE series_key=? AND season=?;',
      [seriesKey, season],
    );
    return rows.isEmpty ? null : _followingFromRow(rows.first);
  }

  Following? followingByVod(String siteKey, String vodId) {
    final rows = _db.select(
      'SELECT * FROM following WHERE site_key=? AND vod_id=? '
      'ORDER BY season ASC LIMIT 1;',
      [siteKey, vodId],
    );
    return rows.isEmpty ? null : _followingFromRow(rows.first);
  }

  void upsertFollowing(Following item) {
    _db.execute(
      'INSERT INTO following('
      'series_key, season, site_key, vod_id, vod_name, vod_pic, flag, '
      'source_flag, tracked_season, latest_released_season, '
      'latest_released_episode, season_released_episodes, '
      'season_total_episodes, watched_episode, read_watermark, '
      'last_notified_episode, last_notified_at, status, next_air_at, '
      'next_check_at, failure_count, last_error, metadata_updated_at, '
      'last_checked_at, enabled, notify_enabled, created_at, updated_at, '
      'latest_episode_name, latest_episode_target'
      ') VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(series_key, season) DO UPDATE SET '
      'site_key=excluded.site_key, vod_id=excluded.vod_id, '
      'vod_name=excluded.vod_name, vod_pic=excluded.vod_pic, '
      'flag=excluded.flag, source_flag=excluded.source_flag, '
      'tracked_season=excluded.tracked_season, '
      'latest_released_season=excluded.latest_released_season, '
      'latest_released_episode=excluded.latest_released_episode, '
      'season_released_episodes=excluded.season_released_episodes, '
      'season_total_episodes=excluded.season_total_episodes, '
      'watched_episode=excluded.watched_episode, '
      'read_watermark=excluded.read_watermark, '
      'last_notified_episode=excluded.last_notified_episode, '
      'last_notified_at=excluded.last_notified_at, status=excluded.status, '
      'next_air_at=excluded.next_air_at, next_check_at=excluded.next_check_at, '
      'failure_count=excluded.failure_count, last_error=excluded.last_error, '
      'metadata_updated_at=excluded.metadata_updated_at, '
      'last_checked_at=excluded.last_checked_at, enabled=excluded.enabled, '
      'notify_enabled=excluded.notify_enabled, created_at=excluded.created_at, '
      'latest_episode_name=excluded.latest_episode_name, '
      'latest_episode_target=excluded.latest_episode_target, '
      'updated_at=excluded.updated_at;',
      [
        item.seriesKey,
        item.season,
        item.siteKey,
        item.vodId,
        item.vodName,
        item.vodPic,
        item.flag,
        item.sourceFlag,
        item.trackedSeason,
        item.latestReleasedSeason,
        item.latestReleasedEpisode,
        item.seasonReleasedEpisodes,
        item.seasonTotalEpisodes,
        item.watchedEpisode,
        item.readWatermarkEpisode,
        item.lastNotifiedEpisode,
        item.lastNotifiedAtMs,
        item.status,
        item.nextAirAtMs,
        item.nextCheckAtMs,
        item.failureCount,
        item.lastError,
        item.metadataUpdatedAtMs,
        item.lastCheckedAtMs,
        item.enabled ? 1 : 0,
        item.notifyEnabled ? 1 : 0,
        item.createdAtMs,
        item.updatedAtMs,
        item.latestEpisodeName,
        item.latestEpisodeTarget,
      ],
    );
  }

  void deleteFollowing(String seriesKey, int season) {
    _db.execute('DELETE FROM following WHERE series_key=? AND season=?;', [
      seriesKey,
      season,
    ]);
  }

  int followingCount() =>
      _db.select('SELECT COUNT(*) AS c FROM following;').first['c'] as int;

  static Following _followingFromRow(Row row) => Following(
    seriesKey: row['series_key'] as String,
    season: row['season'] as int,
    siteKey: row['site_key'] as String,
    vodId: row['vod_id'] as String,
    vodName: row['vod_name'] as String,
    vodPic: row['vod_pic'] as String?,
    flag: row['flag'] as String? ?? '',
    sourceFlag: row['source_flag'] as String? ?? '',
    trackedSeason: row['tracked_season'] as int? ?? 0,
    latestReleasedSeason: row['latest_released_season'] as int? ?? 0,
    latestReleasedEpisode: row['latest_released_episode'] as int? ?? 0,
    seasonReleasedEpisodes: row['season_released_episodes'] as int? ?? 0,
    seasonTotalEpisodes: row['season_total_episodes'] as int? ?? 0,
    watchedEpisode: row['watched_episode'] as int? ?? 0,
    readWatermarkEpisode: row['read_watermark'] as int? ?? 0,
    lastNotifiedEpisode: row['last_notified_episode'] as int? ?? 0,
    lastNotifiedAtMs: row['last_notified_at'] as int? ?? 0,
    status: FollowingStatus.normalize(row['status'] as String?),
    nextAirAtMs: row['next_air_at'] as int? ?? 0,
    nextCheckAtMs: row['next_check_at'] as int? ?? 0,
    failureCount: row['failure_count'] as int? ?? 0,
    lastError: row['last_error'] as String? ?? '',
    metadataUpdatedAtMs: row['metadata_updated_at'] as int? ?? 0,
    lastCheckedAtMs: row['last_checked_at'] as int? ?? 0,
    latestEpisodeName: row['latest_episode_name'] as String? ?? '',
    latestEpisodeTarget: row['latest_episode_target'] as String? ?? '',
    enabled: (row['enabled'] as int? ?? 1) != 0,
    notifyEnabled: (row['notify_enabled'] as int? ?? 1) != 0,
    createdAtMs: row['created_at'] as int? ?? 0,
    updatedAtMs: row['updated_at'] as int? ?? 0,
  );

  void dispose() => _db.close();

  /// 生成一致性快照（SQLite `VACUUM INTO`）。
  ///
  /// 直接复制正在写入的 `.sqlite3` 可能拿到半个事务；`VACUUM INTO`
  /// 由 SQLite 自己保证快照一致。目标文件必须不存在，这里先删。
  void backupTo(String path) {
    _stripLegacyTmdbRootCredentials();
    final target = File(path);
    if (target.existsSync()) target.deleteSync();
    final escaped = path.replaceAll("'", "''");
    _db.execute("VACUUM INTO '$escaped';");
  }

  // -------------------------------------------------------------------------
  // 配置
  // -------------------------------------------------------------------------

  /// 保存或更新配置记录。
  ///
  /// ## 去重键：优先 `source_key`，退化为 `origin`
  ///
  /// 单机源（`local|<origin>`）的 `origin` 就是配置地址，天然唯一。
  /// **桥接源不行**：同一台安卓设备上的多个源 `origin` 全是设备网关地址，
  /// 按 `origin` 去重会让第二个源覆盖掉第一个——用户看到「导入后只有最后一个
  /// 源」。所以调用方给出了 [sourceKey] 时按它去重，未给出时才退回旧语义（§7.5）。
  int saveConfig({
    required String name,
    required String origin,
    required Map<String, Object?> json,
    String? contentType,
    int? repositoryIndex,
    List<ConfigRepositoryEntry> repositoryEntries = const [],
    List<String>? backupUrls,
    int siteCount = 0,
    int liveCount = 0,
    bool makeActive = true,
    String sourceKey = '',
    String bridgeDevice = '',
    String bridgeInterfaceKey = '',
    String bridgeConfigUrl = '',
    // 内部传输标记（'' = 老 HTTP 桥接，'adb' = 管理型）。不参与去重键。
    String bridgeTransport = '',
  }) {
    final safeJson = TmdbCredentialIngress.stripRootField(json);
    final contentHash = configRecordContentHash(safeJson);
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('BEGIN IMMEDIATE;');
    try {
      final existing = _existingConfigIdForWrite(
        sourceKey: sourceKey,
        origin: origin,
      );
      final existingRows = existing == null
          ? const <Row>[]
          : _db.select('SELECT backup_urls FROM configs WHERE id=?;', [
              existing,
            ]);
      final existingBackupUrls = existingRows.isEmpty
          ? const <String>[]
          : _decodeConfigBackupUrls(existingRows.first['backup_urls']);
      final nextBackupUrls = normalizeConfigBackupAddresses(
        origin,
        backupUrls ?? existingBackupUrls,
      );
      int id;
      if (existing != null) {
        id = existing;
        _db.execute(
          'UPDATE configs SET name=?, origin=?, content_type=?, '
          'repository_index=?, repository_entries=?, json=?, site_count=?, '
          'live_count=?, content_hash=?, updated_at=?, '
          // 空 `source_key` 不清掉已有的值：本机源以前存过空串，后来补上了
          // `local|<origin>`，任何一次「按 origin 覆盖写」都不该把这层身份抹回去。
          'source_key=COALESCE(NULLIF(?, \'\'), source_key), '
          'bridge_device=?, '
          'bridge_interface_key=?, bridge_config_url=?, bridge_transport=?, '
          'backup_urls=? WHERE id=?;',
          [
            name,
            origin,
            contentType,
            repositoryIndex,
            repositoryEntries.isEmpty
                ? null
                : jsonEncode(repositoryEntries.map((e) => e.toJson()).toList()),
            jsonEncode(safeJson),
            siteCount,
            liveCount,
            contentHash,
            now,
            sourceKey,
            bridgeDevice,
            bridgeInterfaceKey,
            bridgeConfigUrl,
            bridgeTransport,
            jsonEncode(nextBackupUrls),
            id,
          ],
        );
      } else {
        _db.execute(
          'INSERT INTO configs(name, origin, content_type, repository_index, '
          'repository_entries, json, site_count, live_count, content_hash, '
          'is_active, updated_at, source_key, bridge_device, '
          'bridge_interface_key, bridge_config_url, bridge_transport, '
          'backup_urls) '
          'VALUES(?,?,?,?,?,?,?,?,?,0,?,?,?,?,?,?,?);',
          [
            name,
            origin,
            contentType,
            repositoryIndex,
            repositoryEntries.isEmpty
                ? null
                : jsonEncode(repositoryEntries.map((e) => e.toJson()).toList()),
            jsonEncode(safeJson),
            siteCount,
            liveCount,
            contentHash,
            now,
            sourceKey,
            bridgeDevice,
            bridgeInterfaceKey,
            bridgeConfigUrl,
            bridgeTransport,
            jsonEncode(nextBackupUrls),
          ],
        );
        id = _db.lastInsertRowId;
      }
      if (makeActive) {
        _db.execute('UPDATE configs SET is_active = 0;');
        _db.execute('UPDATE configs SET is_active = 1 WHERE id = ?;', [id]);
      }
      _db.execute('COMMIT;');
      return id;
    } catch (error) {
      _db.execute('ROLLBACK;');
      throw AppError(
        AppErrorKind.storage,
        '保存配置记录失败',
        detail: '$error',
        cause: error,
      );
    }
  }

  /// 只记录「这一轮检查过了」：不碰内容、站点数与 updated_at。
  ///
  /// 增量刷新的正常结局（304、或内容摘要与库里一致）走这里。为什么与
  /// [refreshConfigContent] 分开：把「检查过」记成 updated_at 前进，会让配置
  /// 列表的「更新」时间每次启动都跳一次，用户看到的是「配置一直在变」，
  /// 而实际上什么都没变。
  ///
  /// 三个校验值参数为 null 表示本轮没拿到新值、保留原值（304 响应常常只带
  /// 其中一部分头）；[error] 为 null 表示检查成功，会清掉上一轮的错误。
  void markConfigChecked(
    int id, {
    String? etag,
    String? lastModified,
    String? contentHash,
    String? error,
  }) {
    _db.execute(
      'UPDATE configs SET etag=COALESCE(?, etag), '
      'last_modified=COALESCE(?, last_modified), '
      'content_hash=COALESCE(?, content_hash), '
      'last_checked_at=?, last_check_error=? WHERE id=?;',
      [
        etag,
        lastModified,
        contentHash,
        DateTime.now().millisecondsSinceEpoch,
        error,
        id,
      ],
    );
  }

  /// 写入前的去重查找：给出 [sourceKey] 时按它查，否则按 [origin] 查。
  ///
  /// 为什么本机源还要多看一眼 `origin`：老记录的 `source_key` 是空串，光按
  /// `source_key` 查会把「重新导入同一份配置」变成**新增一条**，用户会在配置
  /// 列表里看到两份一样的源。
  ///
  /// **桥接源绝不按 origin 回退**：同一台设备上的多个源 origin 全是设备网关
  /// 地址，按它兜底会让第二个源覆盖掉第一个（`saveConfig` 注释里记过的坑）。
  int? _existingConfigIdForWrite({
    required String sourceKey,
    required String origin,
  }) {
    if (sourceKey.isNotEmpty) {
      final byKey = _db.select(
        'SELECT id FROM configs WHERE source_key = ? LIMIT 1;',
        [sourceKey],
      );
      if (byKey.isNotEmpty) return byKey.first['id'] as int;
      if (!parseSourceKey(sourceKey).isLocal) return null;
    }
    final byOrigin = _db.select(
      'SELECT id FROM configs WHERE origin = ? LIMIT 1;',
      [origin],
    );
    return byOrigin.isEmpty ? null : byOrigin.first['id'] as int;
  }

  int observeWebDavSubscription(ConfigRecord record) {
    final rows = _db.select(
      'SELECT origin, name, updated_at FROM webdav_subscription_observations WHERE config_id=?;',
      [record.id],
    );
    if (rows.isNotEmpty &&
        rows.first['origin'] == record.origin &&
        rows.first['name'] == record.name) {
      return rows.first['updated_at'] as int;
    }
    final previous = rows.isEmpty ? 0 : rows.first['updated_at'] as int;
    final clock = DateTime.now().millisecondsSinceEpoch;
    final timestamp = rows.isEmpty
        ? record.updatedAt.millisecondsSinceEpoch
        : (clock > previous ? clock : previous + 1);
    _rememberWebDavSubscription(
      record.id, record.origin, record.name, timestamp > 0 ? timestamp : 1,
    );
    return timestamp > 0 ? timestamp : 1;
  }

  void _rememberWebDavSubscription(
    int id, String origin, String name, int updatedAt,
  ) {
    _db.execute(
      'INSERT INTO webdav_subscription_observations(config_id, origin, name, updated_at) '
      'VALUES(?,?,?,?) ON CONFLICT(config_id) DO UPDATE SET '
      'origin=excluded.origin, name=excluded.name, updated_at=excluded.updated_at;',
      [id, origin, name, updatedAt],
    );
  }

  // Called inside the sync transaction; existing cache and source identity stay intact.
  int writeWebDavSubscription({
    int? id,
    required String url,
    required String name,
    required int updatedAt,
    required String contentType,
  }) {
    if (id == null) {
      _db.execute(
        'INSERT INTO configs(name, origin, content_type, json, is_active, updated_at, source_key, content_hash) '
        'VALUES(?,?,?, ?,0,?,?,?);',
        [name, url, contentType, '{}', updatedAt, LocalSourceKey.of(url), configRecordContentHash(const {})],
      );
      id = _db.lastInsertRowId;
    } else {
      _db.execute('UPDATE configs SET name=? WHERE id=?;', [name, id]);
    }
    final origin = _db.select('SELECT origin FROM configs WHERE id=?;', [id])
        .single['origin'] as String;
    _rememberWebDavSubscription(id, origin, name, updatedAt);
    return id;
  }

  List<ConfigRecord> listConfigs() {
    final rows = _db.select('SELECT * FROM configs ORDER BY updated_at DESC;');
    return rows.map(ConfigRecord.fromRow).toList();
  }

  /// 只在成功使用时写入；同毫秒切换或系统时钟回拨仍保持使用先后顺序。
  void markConfigUsed(int id) {
    _db.execute(
      'UPDATE configs SET last_used_at = MAX(?, '
      'COALESCE((SELECT MAX(last_used_at) FROM configs), 0) + 1) WHERE id=?;',
      [DateTime.now().millisecondsSinceEpoch, id],
    );
  }

  ConfigRecord? activeConfig() {
    final rows = _db.select(
      'SELECT * FROM configs WHERE is_active = 1 ORDER BY updated_at DESC LIMIT 1;',
    );
    return rows.isEmpty ? null : ConfigRecord.fromRow(rows.first);
  }

  void activateConfig(int id) {
    _db.execute('BEGIN IMMEDIATE;');
    try {
      _db.execute('UPDATE configs SET is_active = 0;');
      _db.execute('UPDATE configs SET is_active = 1 WHERE id = ?;', [id]);
      _db.execute('COMMIT;');
    } catch (error) {
      _db.execute('ROLLBACK;');
      throw AppError(AppErrorKind.storage, '切换配置失败', cause: error);
    }
  }

  void deleteConfig(int id) {
    _db.execute('DELETE FROM config_sites WHERE config_id = ?;', [id]);
    _db.execute('DELETE FROM configs WHERE id = ?;', [id]);
  }

  /// 只改名称/地址，不碰配置内容（`json`、站点数、更新时间都不动）。
  ///
  /// 为什么不复用 [saveConfig]：那个方法按 `source_key`/`origin` 去重，
  /// 改地址时会**查不到原记录**而新插一条，等于用户改个地址就多出一份配置。
  /// 编辑是「就地修改这一条」，必须按主键 id 直达。
  ///
  /// [origin] 为 null 表示只改名。改地址必须调用方先验证成功再传——
  /// 这里不做网络请求，也不回滚，写完就是新的真相。
  void updateConfigIdentity(
    int id, {
    required String name,
    String? origin,
    String? sourceKey,
    List<String>? backupUrls,
  }) {
    _db.execute('BEGIN IMMEDIATE;');
    try {
      if (origin == null) {
        String? encodedBackups;
        if (backupUrls != null) {
          final rows = _db.select(
            'SELECT origin FROM configs WHERE id=?;',
            [id],
          );
          final currentOrigin = rows.isEmpty
              ? ''
              : (rows.first['origin'] as String? ?? '');
          encodedBackups = jsonEncode(
            normalizeConfigBackupAddresses(currentOrigin, backupUrls),
          );
        }
        _db.execute(
          'UPDATE configs SET name=?, '
          'backup_urls=COALESCE(?, backup_urls) WHERE id=?;',
          [name, encodedBackups, id],
        );
      } else {
        final rows = _db.select(
          'SELECT backup_urls FROM configs WHERE id=?;',
          [id],
        );
        final existing = rows.isEmpty
            ? const <String>[]
            : _decodeConfigBackupUrls(rows.first['backup_urls']);
        final nextBackups = normalizeConfigBackupAddresses(
          origin,
          backupUrls ?? existing,
        );
        _db.execute(
          'UPDATE configs SET name=?, origin=?, source_key=?, backup_urls=? '
          'WHERE id=?;',
          [
            name,
            origin,
            sourceKey ?? LocalSourceKey.of(origin),
            jsonEncode(nextBackups),
            id,
          ],
        );
      }
      _db.execute('COMMIT;');
    } catch (error) {
      _db.execute('ROLLBACK;');
      throw AppError(
        AppErrorKind.storage,
        '更新配置记录失败',
        detail: '$error',
        cause: error,
      );
    }
  }

  /// 用重新拉取到的内容覆盖同一条记录（刷新）。
  ///
  /// 与 [saveConfig] 的区别同样是「按 id 直达」：刷新是让**现有这条**记录
  /// 换上最新内容，绝不能因为地址变了就另起一条，否则用户每刷新一次列表就
  /// 长一条。`updated_at` 由这里统一刷新，调用方不必自己算时间。
  /// 传入 [sites] 时在同一事务内替换站点；空列表清空站点，省略或传 null 则保留。
  /// [contentHash] 仅用于复用本次 [json] 的 [configRecordContentHash] 计算结果。
  void refreshConfigContent(
    int id, {
    required Map<String, Object?> json,
    required int siteCount,
    required int liveCount,
    Iterable<Site>? sites,
    String? contentHash,
    String? contentType,
    String? origin,
    String? sourceKey,
    List<String>? backupUrls,
    String etag = '',
    String lastModified = '',
  }) {
    final safeJson = TmdbCredentialIngress.stripRootField(json);
    final now = DateTime.now().millisecondsSinceEpoch;
    final encodedBackups = backupUrls == null
        ? null
        : jsonEncode(normalizeConfigAddresses(backupUrls));
    _db.execute('BEGIN IMMEDIATE;');
    try {
      _db.execute(
        'UPDATE configs SET json=?, site_count=?, live_count=?, '
        'content_type=?, origin=COALESCE(?, origin), '
        'source_key=COALESCE(?, source_key), etag=?, last_modified=?, '
        'content_hash=?, last_checked_at=?, last_check_error=NULL, '
        'backup_urls=COALESCE(?, backup_urls), updated_at=? WHERE id=?;',
        [
          jsonEncode(safeJson),
          siteCount,
          liveCount,
          contentType,
          origin,
          sourceKey,
          etag,
          lastModified,
          contentHash ?? configRecordContentHash(safeJson),
          now,
          encodedBackups,
          now,
          id,
        ],
      );
      if (sites != null) _replaceConfigSites(id, sites);
      _db.execute('COMMIT;');
    } catch (error) {
      _db.execute('ROLLBACK;');
      throw AppError(
        AppErrorKind.storage,
        '保存刷新结果失败',
        detail: '$error',
        cause: error,
      );
    }
  }

  /// 按 `source_key` 查配置记录（桥接源的身份查询）。
  ///
  /// ## 为什么还要按 `origin` 兜底
  ///
  /// 早期版本导入**本机配置**时没有写 `source_key`（那一列是加法式加的），
  /// 但历史行的 `source_key` 一直是按「本机源 = `local|<origin>`」推导写入的。
  /// 于是老数据上 `configs.source_key` 是空串、历史里却是 `local|http://…`，
  /// 两边永远对不上——用户看到的表现就是来源标成「其他来源」、点进去还被告知
  /// 「原播放源已删除」（用户 2026-11 反馈）。
  ///
  /// 所以这里在精确查询落空后，用 `local|<origin>` 反解 origin 再查一次。
  /// 只对**本机源**这样做：桥接源多个配置共用一个设备 origin，按 origin 兜底
  /// 会把它们混成一个（那正是 `saveConfig` 注释里记过的坑）。
  static const _configVersionColumns =
      'id, name, origin, updated_at, content_hash, '
      'content_type, repository_index, site_count, live_count, source_key, '
      'bridge_device, bridge_interface_key, bridge_config_url, bridge_transport';

  /// Validates a cached context without loading or decoding its configuration JSON.
  String? configVersionBySourceKey(String sourceKey) {
    final row = _configRowBySourceKey(sourceKey, _configVersionColumns);
    return row == null ? null : jsonEncode(row.values.toList());
  }

  ConfigRecord? configBySourceKey(String sourceKey) {
    final row = _configRowBySourceKey(sourceKey, '*');
    return row == null ? null : ConfigRecord.fromRow(row);
  }

  /// Looks up only the config identity needed by report metadata matching.
  int? configIdBySourceKey(String sourceKey) {
    final row = _configRowBySourceKey(sourceKey, 'id');
    return row == null ? null : row['id'] as int;
  }

  Row? _configRowBySourceKey(String sourceKey, String columns) {
    final key = sourceKey.trim();
    if (key.isEmpty) return null;
    final rows = _db.select(
      'SELECT $columns FROM configs WHERE source_key = ? LIMIT 1;',
      [key],
    );
    if (rows.isNotEmpty) return rows.first;
    final parsed = parseSourceKey(key);
    if (!parsed.isLocal) return null;
    final byOrigin = _db.select(
      'SELECT $columns FROM configs WHERE origin = ? LIMIT 1;',
      [parsed.origin],
    );
    return byOrigin.firstOrNull;
  }

  /// 站点状态：只保存 header 键名，不保存值（§16.3 敏感 Header 不明文入库）。
  void saveConfigSites(int configId, Iterable<Site> sites) {
    runInTransaction(() => _replaceConfigSites(configId, sites));
  }

  // 由调用方持有事务，刷新配置时与 configs 的更新一起提交。
  void _replaceConfigSites(int configId, Iterable<Site> sites) {
    _db.execute('DELETE FROM config_sites WHERE config_id = ?;', [configId]);
    final statement = _db.prepare(
      'INSERT OR REPLACE INTO config_sites(config_id, site_key, name, type, '
      'header_key_names, enabled) VALUES(?,?,?,?,?,1);',
    );
    try {
      for (final site in sites) {
        statement.execute([
          configId,
          site.key,
          site.name,
          site.type,
          site.header.keyNames.join(','),
        ]);
      }
    } finally {
      statement.close();
    }
  }

  List<Row> configSites(int configId) => _db.select(
    'SELECT * FROM config_sites WHERE config_id = ? ORDER BY id;',
    [configId],
  );

  String? viewingMetadataJson({
    required String sourceKey,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
  }) {
    final rows = _db.select(
      'SELECT metadata FROM viewing_metadata WHERE source_key=? AND '
      'site_key=? AND vod_id=? AND source_title=? LIMIT 1;',
      [sourceKey, siteKey, vodId, sourceTitle],
    );
    return rows.isEmpty ? null : rows.first['metadata'] as String?;
  }

  void upsertViewingMetadataJson({
    required String sourceKey,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String metadata,
  }) {
    _db.execute(
      'INSERT INTO viewing_metadata(source_key, site_key, vod_id, source_title, metadata) '
      'VALUES(?,?,?,?,?) ON CONFLICT(source_key, site_key, vod_id, source_title) '
      'DO UPDATE SET metadata=excluded.metadata;',
      [sourceKey, siteKey, vodId, sourceTitle, metadata],
    );
  }

  Row? viewingMetadataTmdbMatch({
    required String sourceKey,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
  }) {
    final configId = configIdBySourceKey(sourceKey);
    if (configId == null) return null;
    return viewingMetadataTmdbMatchByConfigId(
      configId: configId,
      siteKey: siteKey,
      vodId: vodId,
      sourceTitle: sourceTitle,
    );
  }

  Row? viewingMetadataTmdbMatchByConfigId({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
  }) {
    final title = TmdbCacheKey.normalizeSourceTitle(sourceTitle);
    if (title.isEmpty) return null;
    final rows = _db.select(
      'SELECT * FROM tmdb_matches WHERE config_id=? AND site_key=? AND vod_id=? '
      'ORDER BY manual DESC, matched_at DESC;',
      [configId, siteKey, vodId],
    );
    for (final row in rows) {
      if (TmdbIdentity.from(row['media_type'], row['tmdb_id']) == null) continue;
      final aliases = (row['manual_titles'] as String? ?? '').split('\u0001');
      if (TmdbCacheKey.normalizeSourceTitle(row['source_title'] as String?) == title ||
          TmdbCacheKey.normalizeSourceTitle(row['title'] as String?) == title ||
          (row['manual'] == 1 &&
              aliases.any(
                (alias) => TmdbCacheKey.normalizeSourceTitle(alias) == title,
              ))) {
        return row;
      }
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // 历史
  // -------------------------------------------------------------------------

  void upsertHistory({
    required String siteKey,
    required String vodId,
    required String vodName,
    String? vodPic,
    required String flag,
    required String episodeName,
    required String episodeId,
    required int positionMs,
    required int durationMs,
    bool? completed,
    int? updatedAt,
    int? openingMs,
    int? endingMs,
    String sourceKey = '',
    bool adoptLegacySourceRows = true,
    String vodYear = '',
    int tmdbId = 0,
    String mediaType = '',
  }) {
    final isCompleted =
        completed ??
        (durationMs > 0 && positionMs >= durationMs - 5000);
    // 迁移前的记录 `source_key` 为空串（对所有源可见）。首次以具体源写回时
    // 把它**收编**为该源的行，而不是新增一行——否则用户升级后会看到两条
    // 一模一样的记录。收编后旧的空串墓碑也要清掉，否则它会挡住这条记录。
    if (sourceKey.isNotEmpty && adoptLegacySourceRows) {
      _adoptLegacyHistoryRow(
        sourceKey: sourceKey,
        siteKey: siteKey,
        vodId: vodId,
        flag: flag,
        episodeId: episodeId,
      );
    }
    _db.execute(
      'INSERT INTO history(source_key, site_key, vod_id, vod_name, vod_pic, '
      'flag, episode_name, episode_id, position_ms, duration_ms, completed, '
      'updated_at, vod_year, tmdb_id, media_type) '
      'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(source_key, site_key, vod_id, flag, episode_id) DO UPDATE SET '
      'vod_name=excluded.vod_name, vod_pic=excluded.vod_pic, '
      'episode_name=excluded.episode_name, position_ms=excluded.position_ms, '
      'duration_ms=excluded.duration_ms, completed=excluded.completed, '
      'updated_at=excluded.updated_at, '
      // 身份列只在**本次拿到真实值**时覆盖：同步来的记录不带 TMDB 身份，
      // 若无条件覆盖会把播放器刚写好的身份抹掉（那张卡会从 TMDB 聚合退回片名聚合）。
      'vod_year=CASE WHEN excluded.vod_year = \'\' THEN history.vod_year '
      'ELSE excluded.vod_year END, '
      'tmdb_id=CASE WHEN excluded.tmdb_id = 0 THEN history.tmdb_id '
      'ELSE excluded.tmdb_id END, '
      'media_type=CASE WHEN excluded.media_type = \'\' THEN history.media_type '
      'ELSE excluded.media_type END;',
      [
        sourceKey,
        siteKey,
        vodId,
        vodName,
        vodPic,
        flag,
        episodeName,
        episodeId,
        positionMs,
        durationMs,
        isCompleted ? 1 : 0,
        // 本地播放写入用 `now()`；同步写入必须用**远端的时间戳**
        // （`docs/phase5/design/02` §3.4：`createTime` 毫秒直传）。
        // 写成 `now()` 会让一条 2024 年的安卓记录看起来比本地所有记录都新，
        // 下一轮“旧不覆盖新”的裁决随之失真。
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
        vodYear.trim(),
        tmdbId,
        // 只认 movie / tv：留个坏值进来会让聚合键分裂成第三种命名空间。
        normalizeMediaTypeValue(mediaType),
      ],
    );
    // 写入即意味着这条记录重新存在，删除标记不再有意义。
    // `openingMs` / `endingMs` 目前只用于本地播放器行为，不入本表
    // （PC 有独立的 open/end 设置），此处接收只为签名向后兼容与调用方对称。
    final matchKey = SyncHistoryItem.fromLocal(
      siteKey: siteKey,
      vodId: vodId,
      vodName: vodName,
      flag: flag,
      episodeName: episodeName,
      episodeId: episodeId,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
    ).matchKey;
    _forgetHistoryDeletion(matchKey, sourceKey: sourceKey);
    // 收编后空串墓碑同样失效（见上）。
    if (sourceKey.isNotEmpty && adoptLegacySourceRows) _forgetHistoryDeletion(matchKey);
    if (sourceKey.isNotEmpty && !parseSourceKey(sourceKey).isWebDav) {
      _forgetWebDavSourceDeletion(
        sourceKey: sourceKey,
        siteKey: siteKey,
        vodId: vodId,
        flag: flag,
        episodeId: episodeId,
      );
    }
  }

  /// 只回写**作品身份**（TMDB id / 类型），不动进度、集名与更新时间。
  ///
  /// 身份是作品级的：同一部作品在历史里可能有多行（不同线路、不同集），
  /// 一起更新，避免「首页有背景、历史页还是照片墙」这种半更新状态。
  /// [sourceKey] 非空时再按源收窄，防止两个源里同名同 id 的作品互相覆盖。
  ///
  /// 返回实际改动的行数（`0` 表示身份已经是这个值，调用方不必再通知 UI）。
  int updateHistoryIdentity({
    required String siteKey,
    required String vodId,
    required int tmdbId,
    required String mediaType,
    String sourceKey = '',
  }) {
    final type = normalizeMediaTypeValue(mediaType);
    if (tmdbId <= 0 || type.isEmpty) return 0;
    final scoped = sourceKey.trim();
    if (scoped.isNotEmpty && parseSourceKey(scoped).isWebDav) return 0;
    _db.execute(
      'UPDATE history SET tmdb_id = ?, media_type = ? '
      'WHERE site_key = ? AND vod_id = ? AND (tmdb_id != ? OR media_type != ?)'
      "${scoped.isEmpty ? " AND source_key NOT LIKE 'webdav|%'" : ' AND source_key = ?'};",
      [
        tmdbId,
        type,
        siteKey,
        vodId,
        tmdbId,
        type,
        if (scoped.isNotEmpty) scoped,
      ],
    );
    return _db.updatedRows;
  }

  /// 把迁移前的空 `source_key` 行收编为 [sourceKey]（见 [upsertHistory]）。
  void _adoptLegacyHistoryRow({
    required String sourceKey,
    required String siteKey,
    required String vodId,
    required String flag,
    required String episodeId,
  }) {
    _db.execute(
      'UPDATE history SET source_key = ? WHERE source_key = \'\' '
      'AND site_key = ? AND vod_id = ? AND flag = ? AND episode_id = ?;',
      [sourceKey, siteKey, vodId, flag, episodeId],
    );
  }

  /// 最近历史。
  ///
  /// [sourceKey] 为空 = 全局视图（所有源）；非空 = 只看该源。
  /// 默认视图里的「当前源」由 UI 层从当前激活配置推导后传进来——
  /// 存储层不猜「哪个源是当前源」，否则同一份数据在两种上下文里会有两种含义。
  ///
  /// 空 `source_key` 行（迁移前的老记录、实时同步写入的记录）**只**出现在
  /// 全局视图里：按源隔离时把它们放进来，用户会在「当前来源」下看到一堆
  /// 无法归属的「来源未知」卡片，而这正是用户 2026-10-28 反馈的缺陷。
  /// 严格过滤的代价是老记录暂时从按源视图消失——全局视图仍然可见，且它
  /// 一旦被播放或被 `_adoptLegacyHistoryRow` 收编就自动归属到具体源。
  List<PlaybackHistory> recentHistory({
    int limit = 100,
    String sourceKey = '',
    bool includeWebDav = false,
  }) => _db
      .select(
        includeWebDav
            ? "SELECT * FROM history WHERE (? = '' OR source_key = ?) ORDER BY updated_at DESC LIMIT ?;"
            : "SELECT * FROM history WHERE ((? = '' AND source_key NOT LIKE 'webdav|%') OR source_key = ?) ORDER BY updated_at DESC LIMIT ?;",
        [sourceKey, sourceKey, limit],
      )
      .map(PlaybackHistory.fromRow)
      .toList();

  /// 某部剧的全部播放历史（追番「已看集数」回写用，最新在前）。
  ///
  /// 不按 `source_key` 过滤：追番本身没有源的概念，同一部剧的历史可能分散在
  /// 多个源下，只看当前源会让已看集数凭空变少。
  List<PlaybackHistory> historyForVod({
    required String siteKey,
    required String vodId,
  }) => _db
      .select(
        "SELECT * FROM history WHERE site_key=? AND vod_id=? AND source_key NOT LIKE 'webdav|%' "
        'ORDER BY updated_at DESC;',
        [siteKey, vodId],
      )
      .map(PlaybackHistory.fromRow)
      .toList();

  /// 历史行数（[sourceKey] 为空 = 全部；非空 = 只数该源）。
  ///
  /// 用途只有一个：「当前来源」为空时，页面上要能说清**是不是真的没历史**。
  /// 没有这个计数就只能写「暂无播放记录」，而按源严格过滤后它常常是假话
  /// （全部来源里明明有一屏）。
  int historyCount({String sourceKey = '', bool includeWebDav = true}) => _db.select(
    includeWebDav
        ? 'SELECT COUNT(*) AS c FROM history WHERE (? = \'\' OR source_key = ?);'
        : "SELECT COUNT(*) AS c FROM history WHERE ((? = '' AND source_key NOT LIKE 'webdav|%') OR source_key = ?);",
    [sourceKey, sourceKey],
  ).first['c'] as int;

  /// 归属不到任何本地配置的历史行数（`source_key = ''` 或 `webdav|...`）。
  ///
  /// 这些行是迁移前的老记录和实时同步时判不出来源的记录，**只**出现在
  /// 全局视图里（见 [recentHistory]）。空态要用它说清「当前来源为空」到底
  /// 是没记录，还是记录在但归属不到源。
  int unclaimedHistoryCount() => _db.select(
    '''SELECT COUNT(*) AS c FROM history WHERE source_key = '' OR source_key LIKE 'webdav|%';''',
  ).first['c'] as int;

  /// 历史搜索：按片名与剧集名做包含匹配（§15.2）。
  ///
  /// 使用 `instr()` 而不是 `LIKE`：`instr` 是纯子串匹配，用户输入的 `%`、`_`、`\`
  /// 不会被当成通配符或转义符，也就不存在 LIKE 转义控制符写错的风险。
  List<PlaybackHistory> searchHistory(
    String keyword, {
    int limit = 100,
    String sourceKey = '',
  }) {
    return _db
        .select(
          'SELECT * FROM history '
          'WHERE (? = \'\' OR source_key = ?) '
          'AND (instr(vod_name, ?) > 0 OR instr(episode_name, ?) > 0) '
          'ORDER BY updated_at DESC LIMIT ?;',
          [sourceKey, sourceKey, keyword, keyword, limit],
        )
        .map(PlaybackHistory.fromRow)
        .toList();
  }

  /// Unbounded history search for the history library. The library must be able
  /// to find older rows; [searchHistory] retains its bounded default for callers
  /// that only need a recent sample.
  List<PlaybackHistory> searchAllHistory(
    String keyword, {
    String sourceKey = '',
    bool includeWebDav = true,
  }) => _db
      .select(
        includeWebDav
            ? '''SELECT * FROM history WHERE (? = '' OR source_key = ?) AND (instr(vod_name, ?) > 0 OR instr(episode_name, ?) > 0) ORDER BY updated_at DESC;'''
            : '''SELECT * FROM history WHERE ((? = '' AND source_key NOT LIKE 'webdav|%') OR source_key = ?) AND (instr(vod_name, ?) > 0 OR instr(episode_name, ?) > 0) ORDER BY updated_at DESC;''',
        [sourceKey, sourceKey, keyword, keyword],
      )
      .map(PlaybackHistory.fromRow)
      .toList();

  /// 查询某条历史（续播用）。
  ///
  /// ## 为什么要集名兜底
  ///
  /// `history.episode_id` 有**两种互不兼容的语义**（同一列，看写入方）：
  ///
  /// | 写入方 | `episode_id` 存的值 |
  /// | --- | --- |
  /// | 本地播放（`player_page.dart`） | **站点入口 URL**（`episodeTarget`） |
  /// | 同步落库（`_writeSyncHistory`） | 安卓 `episodeId` = **episodeUrl 的 SHA-256** |
  ///
  /// 而续播查询传的是站点入口 URL，于是同步来的记录 `WHERE episode_id = ?`
  /// **永远命不中** → 用户实报「手动拉取的历史点开从头开始播」。
  ///
  /// ## 匹配顺序（只有两级，且都要求“对得上”而不是“猜”）
  ///
  /// 1. **`episode_id` 精确命中**：语义与旧实现完全一致；
  /// 2. **`episode_name` 精确命中**（仅当给了 [episodeName] 且第 1 步落空）。
  ///
  /// ## 为什么**没有**「唯一记录」兜底
  ///
  /// 曾实现过“同剧同线路只剩一条记录就用它”。但那是**错续播**：
  /// 用户点开第 5 集（而库内只有第 3 集的记录）时，会把他送到第 3 集的
  /// 进度上。既有用例 `phase2_resume_test` 的
  /// 「按 flag 与 episodeId 精确匹配，不同剧集互不串扰」明确锁住了这条：
  /// 查不存在的集必须回 `null`。
  ///
  /// 取舍依据：`design/01` §4.1——**宁可不续播，不可错续播**。
  /// 集名对不上时，从 0 开始是安全失败；续到别的集是数据损坏级体验。
  PlaybackHistory? findHistory({
    required String siteKey,
    required String vodId,
    String? flag,
    String? episodeId,
    String? episodeName,
    String sourceKey = '',
  }) {
    if (sourceKey.isNotEmpty && parseSourceKey(sourceKey).isWebDav) return null;
    // ── 第 1 步：精确（旧行为，语义不变；sourceKey 为空则不按源过滤） ──
    final exact = _db.select(
      'SELECT * FROM history WHERE site_key=? AND vod_id=? '
      "AND ((? = '' AND source_key NOT LIKE 'webdav|%') OR source_key = ?) "
      'AND (? IS NULL OR flag = ?) AND (? IS NULL OR episode_id = ?) '
      'ORDER BY updated_at DESC LIMIT 1;',
      [siteKey, vodId, sourceKey, sourceKey, flag, flag, episodeId, episodeId],
    );
    if (exact.isNotEmpty) return PlaybackHistory.fromRow(exact.first);

    // 第 2 步只在「给了 episodeId 但没命中 + 有集名可依据」时起作用。
    // 未给 episodeId 时保持旧行为（上面第 1 步已按 flag 取最新一条）。
    if (episodeId == null) return null;
    final name = (episodeName ?? '').trim();
    if (name.isEmpty) return null;

    // ── 第 2 步：按集名兜底（同步记录的 episode_id 是哈希，只能靠集名对上） ──
    final byName = _db.select(
      'SELECT * FROM history WHERE site_key=? AND vod_id=? '
      "AND ((? = '' AND source_key NOT LIKE 'webdav|%') OR source_key = ?) "
      'AND (? IS NULL OR flag = ?) AND episode_name = ? '
      'ORDER BY updated_at DESC LIMIT 1;',
      [siteKey, vodId, sourceKey, sourceKey, flag, flag, name],
    );
    return byName.isEmpty ? null : PlaybackHistory.fromRow(byName.first);
  }

  /// 同一播放源内、**其它站点**的历史候选（详情页跨爬虫源进度用）。
  ///
  /// ## 与 [findHistory] 的分工
  ///
  /// [findHistory] 回答「本站点这一集播到哪了」；本方法回答「同一部作品在**别的
  /// 爬虫源**上有没有记录」。详情页把两者合起来：本站记录优先（既有行为不变），
  /// 别的源只用来补「本站没有 / 别源更新」的那一半。
  ///
  /// ## 三条硬约束
  ///
  /// 1. **只认传入的 `source_key`**：跨配置的记录归历史页的「用原来源打开」，
  ///    混进详情页会让「历史只显示当前源」的默认偏好失效；空串（来源不明的老行）
  ///    也一律不返回——`docs/phase5/design/05` §6.1「宁可不显示，不可猜源」。
  /// 2. **排除本站点自己那条**：优先级与旗标由详情页既有路径独占，这里再返回
  ///    一份会让「上次看到这里」算两次、选择框里出现重复项。
  /// 3. **TMDB 身份命中排在按片名命中的前面**（对齐安卓 `findPlaybackByTmdb`）：
  ///    同名不同剧（翻拍/短剧）只能靠身份区分。身份缺失或未启用时自动跳过第一段。
  List<PlaybackHistory> findHistoryCandidatesAcrossSites({
    required String sourceKey,
    required String siteKey,
    required String vodId,
    required String vodName,
    int tmdbId = 0,
    String mediaType = '',
    int limit = 40,
  }) {
    final source = sourceKey.trim();
    if (source.isEmpty) return const [];
    final results = <PlaybackHistory>[];
    final seen = <int>{};
    void absorb(List<Row> rows) {
      for (final row in rows) {
        final item = PlaybackHistory.fromRow(row);
        if (seen.add(item.id)) results.add(item);
      }
    }

    final normalizedType = normalizeMediaTypeValue(mediaType);
    if (tmdbId > 0 && normalizedType.isNotEmpty) {
      absorb(
        _db.select(
          'SELECT * FROM history WHERE source_key=? AND tmdb_id=? '
          'AND media_type=? AND NOT (site_key=? AND vod_id=?) '
          'ORDER BY updated_at DESC LIMIT ?;',
          [source, tmdbId, normalizedType, siteKey, vodId, limit],
        ),
      );
    }
    final name = vodName.trim();
    if (name.isNotEmpty) {
      absorb(
        _db.select(
          'SELECT * FROM history WHERE source_key=? AND vod_name=? '
          'AND NOT (site_key=? AND vod_id=?) '
          'ORDER BY updated_at DESC LIMIT ?;',
          [source, name, siteKey, vodId, limit],
        ),
      );
    }
    return results;
  }

  T runInTransaction<T>(T Function() action) {
    _db.execute('BEGIN IMMEDIATE;');
    try {
      final result = action();
      _db.execute('COMMIT;');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  void deleteHistory(int id) {
    final rows = _db.select(
      'SELECT source_key, site_key, vod_id, flag, episode_id '
      'FROM history WHERE id = ?;',
      [id],
    );
    if (rows.isNotEmpty) _rememberDeletionOfRow(rows.first);
    _db.execute('DELETE FROM history WHERE id = ?;', [id]);
  }

  PlaybackHistory? historyById(int id) => _db
      .select('SELECT * FROM history WHERE id = ?;', [id])
      .map(PlaybackHistory.fromRow)
      .firstOrNull;

  /// WebDAV delete targets the captured SQLite primary key and keeps the remote deletion time.
  void deleteHistoryForWebDav(int id, {required int deletedAt}) {
    final rows = _db.select(
      'SELECT source_key, site_key, vod_id, flag, episode_id FROM history WHERE id = ?;',
      [id],
    );
    if (rows.isEmpty) return;
    _rememberDeletionOfRow(rows.first, deletedAt: deletedAt);
    _db.execute('DELETE FROM history WHERE id = ?;', [id]);
  }

  void deleteHistoryByKeys({
    String? sourceKey,
    required String siteKey,
    required String vodId,
    required String flag,
    required String episodeId,
    bool rememberDeletion = true,
  }) {
    final rows = sourceKey == null
        ? _db.select(
            'SELECT source_key, site_key, vod_id, flag, episode_id '
            'FROM history WHERE site_key = ? AND vod_id = ? AND flag = ? AND episode_id = ?;',
            [siteKey, vodId, flag, episodeId],
          )
        : _db.select(
            'SELECT source_key, site_key, vod_id, flag, episode_id '
            'FROM history WHERE source_key = ? AND site_key = ? AND vod_id = ? AND flag = ? AND episode_id = ?;',
            [sourceKey, siteKey, vodId, flag, episodeId],
          );
    if (rememberDeletion) {
      for (final row in rows) {
        _rememberDeletionOfRow(row);
      }
    }
    if (sourceKey == null) {
      _db.execute(
        'DELETE FROM history WHERE site_key = ? AND vod_id = ? AND flag = ? AND episode_id = ?;',
        [siteKey, vodId, flag, episodeId],
      );
      return;
    }
    _db.execute(
      'DELETE FROM history WHERE source_key = ? AND site_key = ? AND vod_id = ? AND flag = ? AND episode_id = ?;',
      [sourceKey, siteKey, vodId, flag, episodeId],
    );
  }

  List<Row> webDavHistoryDeletions() => _db.select(
    'SELECT source_key, site_key, vod_id, flag, episode_id, deleted_at FROM history_deletions;',
  );

  /// Remove a redundant raw/hash alias without inventing a user deletion.
  void removeDuplicateHistoryForWebDav(int id) =>
      _db.execute('DELETE FROM history WHERE id = ?;', [id]);

  /// 读取全部历史记录，不设人为条数上限。
  ///
  /// WebDAV 快照传空来源；历史页可传当前源以保留来源隔离。
  List<PlaybackHistory> allHistory({
    String sourceKey = '',
    bool includeWebDav = true,
  }) => _db
      .select(
        includeWebDav
            ? '''SELECT * FROM history
            WHERE (? = '' OR source_key = ?)
            ORDER BY updated_at DESC;'''
            : '''SELECT * FROM history
            WHERE ((? = '' AND source_key NOT LIKE 'webdav|%') OR source_key = ?)
            ORDER BY updated_at DESC;''',
        [sourceKey, sourceKey],
      )
      .map(PlaybackHistory.fromRow)
      .toList();

  /// 清空历史：只删 history 表，不触碰 configs（§15.3）。
  ///
  /// 同时为每条被删记录留删除标记：否则用户「清空历史」后，安卓再推来
  /// 同一批旧记录就会把它们全部复活（`docs/phase5/design/02` §4.5）。
  /// 标记是**本地行为**，不改变清空本身的可见结果。
  void clearHistory({
    String sourceKey = '',
    Set<String> preserveSourceKeys = const {},
  }) {
    final filters = <String>[];
    final parameters = <Object?>[];
    if (sourceKey.isNotEmpty) {
      filters.add('(source_key = ? OR source_key = \'\')');
      parameters.add(sourceKey);
    }
    if (preserveSourceKeys.isNotEmpty) {
      final keys = preserveSourceKeys.toList()..sort();
      filters.add(
        'source_key NOT IN (${List.filled(keys.length, '?').join(',')})',
      );
      parameters.addAll(keys);
    }
    final where = filters.isEmpty ? '1 = 1' : filters.join(' AND ');
    final rows = _db.select(
      'SELECT source_key, site_key, vod_id, flag, episode_id '
      'FROM history WHERE $where;',
      parameters,
    );
    if (rows.isEmpty) return;
    final deletedAt = DateTime.now().millisecondsSinceEpoch;
    runInTransaction(() {
      final clearedSources = <String>{};
      for (final row in rows) {
        _rememberDeletionOfRow(row, deletedAt: deletedAt);
        final source = row['source_key'] as String;
        if (source.isNotEmpty && !source.startsWith('webdav|')) {
          clearedSources.add(source);
        }
      }
      for (final source in clearedSources) {
        _db.execute(
          '''
          INSERT INTO history_source_clears(source_key, deleted_at) VALUES(?, ?)
          ON CONFLICT(source_key) DO UPDATE SET deleted_at=MAX(deleted_at, excluded.deleted_at);
        ''',
          [source, deletedAt],
        );
      }
      _db.execute('DELETE FROM history WHERE $where;', parameters);
    });
  }

  /// 只记录用户清空整个来源的意图。单集删除与季度清理不得升级为全源删除。
  Map<String, int> portableHistoryClearTimes() => {
    for (final row in _db.select(
      'SELECT source_key, deleted_at FROM history_source_clears;',
    ))
      row['source_key'] as String: row['deleted_at'] as int,
  };

  // -------------------------------------------------------------------------
  // Phase 5 · 同步合并与删除标记（`docs/phase5/design/02` §4.4 / §4.5）
  // -------------------------------------------------------------------------

  /// 本地历史索引：合并匹配键 → 记录（供 [buildHistoryMergePlan] 使用）。
  ///
  /// 匹配键是 `(siteKey, vodId, flag, episodeId)`，**不含 `cid`**
  /// （`design/02` §4.3）——这与 `history` 表的 `UNIQUE` 约束一致。
  Map<String, SyncHistoryItem> historySyncIndex({String sourceKey = ''}) {
    final result = <String, SyncHistoryItem>{};
    for (final history in recentHistory(limit: 100000, sourceKey: sourceKey)) {
      final item = SyncHistoryItem.fromLocal(
        siteKey: history.siteKey,
        vodId: history.vodId,
        vodName: history.vodName,
        vodPic: history.vodPic,
        flag: history.flag,
        episodeName: history.episodeName,
        episodeId: history.episodeId,
        positionMs: history.positionMs,
        durationMs: history.durationMs,
        updatedAt: history.updatedAt,
      );
      result[item.matchKey] = item;
    }
    return result;
  }

  /// 删除标记索引：合并匹配键 → 删除时刻（毫秒）。
  Map<String, int> historyDeletionIndex({String sourceKey = ''}) => {
    for (final row
        in sourceKey.isEmpty
            ? _db.select('SELECT match_key, deleted_at FROM history_deletions;')
            : _db.select(
                'SELECT match_key, deleted_at FROM history_deletions '
                'WHERE source_key = ? OR source_key = \'\';',
                [sourceKey],
              ))
      row['match_key'] as String: row['deleted_at'] as int,
  };

  /// 删除标记条数（证据与门禁用）。
  int get historyDeletionCount => count('history_deletions');

  /// 执行合并计划（`design/02` §4.4）。
  ///
  /// 行为约束（P3）：
  /// - **只增不改不删**：`skipped` 的条目不会导致任何 `DELETE`；
  /// - 写入使用**远端时间戳**（不用 `now()`），保住“旧不覆盖新”的判据；
  /// - 单条写入失败不回滚整批，只计入 `failed`（§4.3）；
  /// - 返回值的不变式必须是 `applied + skipped + failed == total`。
  SyncMergeStats applyHistoryMerge(
    SyncMergePlan plan, {
    String sourceKey = '',
  }) {
    var applied = 0;
    var failed = plan.failures.length;
    for (final item in plan.applied) {
      try {
        _writeSyncHistory(item, sourceKey: sourceKey);
        applied++;
      } catch (_) {
        failed++;
      }
    }
    return SyncMergeStats(
      applied: applied,
      skipped: plan.skipped,
      failed: failed,
      total: plan.total,
    );
  }

  /// 单条同步写入：时间戳用远端值，`completed` 按 PC 规则重算。
  void _writeSyncHistory(SyncHistoryItem item, {String sourceKey = ''}) {
    upsertHistory(
      sourceKey: sourceKey,
      siteKey: item.siteKey,
      vodId: item.vodId,
      vodName: item.vodName,
      vodPic: item.vodPic,
      flag: item.flag,
      episodeName: item.episodeName,
      episodeId: item.episodeId,
      positionMs: item.positionMs,
      durationMs: item.durationMs,
      completed: item.completed,
      updatedAt: item.updatedAt,
    );
  }

  void _rememberHistoryDeletion(
    String matchKey, {
    required String siteKey,
    required String vodId,
    required String flag,
    required String episodeId,
    String sourceKey = '',
    int? deletedAt,
  }) {
    _db.execute(
      'INSERT INTO history_deletions(source_key, match_key, site_key, vod_id, '
      'flag, episode_id, deleted_at) VALUES(?,?,?,?,?,?,?) '
      'ON CONFLICT(source_key, match_key) DO UPDATE SET '
      'deleted_at=excluded.deleted_at;',
      [
        sourceKey,
        matchKey,
        siteKey,
        vodId,
        flag,
        episodeId,
        deletedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 为一行（删除前的）历史记下删除标记。
  void _rememberDeletionOfRow(Row row, {int? deletedAt}) {
    final sourceKey = (row['source_key'] as String?) ?? '';
    final siteKey = row['site_key'] as String;
    final vodId = row['vod_id'] as String;
    final flag = row['flag'] as String;
    final episodeId = row['episode_id'] as String;
    _rememberHistoryDeletion(
      SyncHistoryItem.fromLocal(
        siteKey: siteKey,
        vodId: vodId,
        vodName: '',
        flag: flag,
        episodeName: '',
        episodeId: episodeId,
        positionMs: 0,
        durationMs: 0,
        updatedAt: 0,
      ).matchKey,
      siteKey: siteKey,
      vodId: vodId,
      flag: flag,
      episodeId: episodeId,
      sourceKey: sourceKey,
      deletedAt: deletedAt,
    );
  }

  void _forgetHistoryDeletion(String matchKey, {String sourceKey = ''}) =>
      _db.execute(
        'DELETE FROM history_deletions WHERE source_key = ? AND match_key = ?;',
        [sourceKey, matchKey],
      );

  void _forgetWebDavSourceDeletion({
    required String sourceKey,
    required String siteKey,
    required String vodId,
    required String flag,
    required String episodeId,
  }) {
    final webDavKey = WebDavSourceKey.of(webDavSourceDigest(sourceKey));
    if (webDavKey.isEmpty) return;
    final digest = webDavEpisodeIdDigest(episodeId);
    _db.execute(
      'DELETE FROM history_deletions WHERE source_key = ? AND site_key = ? '
      'AND vod_id = ? AND flag = ? AND (episode_id = ? OR episode_id = ?);',
      [webDavKey, siteKey, vodId, flag, episodeId, digest],
    );
  }

  // -------------------------------------------------------------------------
  // 收藏
  // -------------------------------------------------------------------------

  void upsertFavorite({
    required String kind,
    required String siteKey,
    required String targetId,
    required String title,
    String? subtitle,
    String vodPic = '',
    String sourceDigest = '',
    int? updatedAt,
  }) {
    _db.execute(
      'INSERT INTO favorites(kind, site_key, target_id, title, subtitle, vod_pic, source_digest, updated_at) '
      'VALUES(?,?,?,?,?,?,?,?) '
      'ON CONFLICT(kind, site_key, target_id) DO UPDATE SET '
      'title=excluded.title, subtitle=excluded.subtitle, '
      'source_digest=excluded.source_digest, '
      // 空海报不覆盖已有海报：安卓同步（`type=keep`）不带海报，直接 SET
      // 会把本地刚存下的海报清空。
      "vod_pic=CASE WHEN excluded.vod_pic<>'' THEN excluded.vod_pic "
      'ELSE favorites.vod_pic END, '
      'updated_at=excluded.updated_at;',
      [
        kind,
        siteKey,
        targetId,
        title,
        subtitle,
        vodPic,
        sourceDigest,
        // 本地收藏用 `now()`；同步写入必须用远端 `createTime`
        // （同 `upsertHistory` 的理由，`docs/phase5/design/02` §3.4）。
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 收藏索引：合并匹配键 → 本地 `updated_at`（供
  /// [buildFavoriteMergePlan] 使用）。
  Map<String, int> favoriteSyncIndex() => {
    for (final row in _db.select(
      'SELECT kind, site_key, target_id, updated_at FROM favorites;',
    ))
      '${row['kind']}\x00${row['site_key']}\x00${row['target_id']}':
          row['updated_at'] as int,
  };

  /// 执行收藏合并计划（`design/02` §4.4：“旧不覆盖新”）。
  SyncMergeStats applyFavoriteMerge(SyncFavoriteMergePlan plan) {
    var applied = 0;
    var failed = plan.failures.length;
    for (final item in plan.applied) {
      try {
        upsertFavorite(
          kind: item.kind,
          siteKey: item.siteKey,
          targetId: item.targetId,
          title: item.title,
          subtitle: item.subtitle,
          updatedAt: item.updatedAt,
        );
        applied++;
      } catch (_) {
        failed++;
      }
    }
    return SyncMergeStats(
      applied: applied,
      skipped: plan.skipped,
      failed: failed,
      total: plan.total,
    );
  }

  List<FavoriteEntry> listFavorites({String? kind}) => _db
      .select(
        kind == null
            ? 'SELECT * FROM favorites ORDER BY updated_at DESC;'
            : 'SELECT * FROM favorites WHERE kind = ? ORDER BY updated_at DESC;',
        kind == null ? [] : [kind],
      )
      .map(FavoriteEntry.fromRow)
      .toList();

  bool isFavorite({
    required String kind,
    required String siteKey,
    required String targetId,
  }) {
    final rows = _db.select(
      'SELECT 1 FROM favorites WHERE kind=? AND site_key=? AND target_id=? LIMIT 1;',
      [kind, siteKey, targetId],
    );
    return rows.isNotEmpty;
  }

  void removeFavorite({
    required String kind,
    required String siteKey,
    required String targetId,
  }) {
    _db.execute(
      'DELETE FROM favorites WHERE kind=? AND site_key=? AND target_id=?;',
      [kind, siteKey, targetId],
    );
  }

  // -------------------------------------------------------------------------
  // 搜索缓存与站点健康
  // -------------------------------------------------------------------------

  void cacheSearch({
    required String keyword,
    required String siteKey,
    required Object? payload,
    Duration ttl = const Duration(minutes: 10),
  }) {
    _db.execute(
      'INSERT INTO search_cache(keyword, site_key, payload, updated_at) '
      'VALUES(?,?,?,?) ON CONFLICT(keyword, site_key) DO UPDATE SET '
      'payload=excluded.payload, updated_at=excluded.updated_at;',
      [
        keyword,
        siteKey,
        jsonEncode(payload),
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 读取仍在 [ttl] 内的搜索结果缓存。
  /// 搜索缓存 TTL 读取。`ttl` 非正数表示不使用缓存。
  Object? readSearchCache({
    required String keyword,
    required String siteKey,
    Duration ttl = const Duration(minutes: 10),
  }) {
    if (ttl <= Duration.zero) return null;
    final threshold = DateTime.now()
        .subtract(ttl)
        .millisecondsSinceEpoch;
    final rows = _db.select(
      'SELECT payload FROM search_cache WHERE keyword=? AND site_key=? '
      'AND updated_at >= ? LIMIT 1;',
      [keyword, siteKey, threshold],
    );
    if (rows.isEmpty) return null;
    return jsonDecode(rows.first['payload'] as String);
  }

  void purgeExpiredSearchCache({Duration ttl = const Duration(minutes: 10)}) {
    final threshold = DateTime.now()
        .subtract(ttl)
        .millisecondsSinceEpoch;
    _db.execute('DELETE FROM search_cache WHERE updated_at < ?;', [threshold]);
  }

  /// 记录一次站点调用结果（§14.2）。
  void recordHealth({
    required String siteKey,
    required HealthAction action,
    required bool success,
    int latencyMs = 0,
    String? error,
  }) {
    final column = action.name;
    _db.execute(
      'INSERT INTO site_health(site_key, ${column}_ok, ${column}_total, '
      'avg_latency_ms, last_error, updated_at) VALUES(?,?,?,?,?,?) '
      'ON CONFLICT(site_key) DO UPDATE SET '
      '${column}_ok = site_health.${column}_ok + excluded.${column}_ok, '
      '${column}_total = site_health.${column}_total + excluded.${column}_total, '
      'avg_latency_ms = (site_health.avg_latency_ms + excluded.avg_latency_ms) / 2, '
      'last_error = COALESCE(excluded.last_error, site_health.last_error), '
      'updated_at = excluded.updated_at;',
      [
        siteKey,
        success ? 1 : 0,
        1,
        latencyMs,
        error,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  List<SiteHealth> siteHealth() =>
      _db.select('SELECT * FROM site_health ORDER BY site_key;').map(SiteHealth.fromRow).toList();

  void recordSpiderLog({
    required String siteKey,
    required String level,
    required String message,
  }) {
    _db.execute(
      'INSERT INTO spider_logs(site_key, level, message, created_at) VALUES(?,?,?,?);',
      [siteKey, level, message, DateTime.now().millisecondsSinceEpoch],
    );
  }

  /// 便于测试与诊断：统计各表行数。
  Map<String, int> rowCounts() {
    final result = <String, int>{};
    for (final table in [
      'configs',
      'config_sites',
      'history',
      'history_deletions',
      'favorites',
      'search_cache',
      'site_health',
      'spider_logs',
      'tmdb_matches',
      'tmdb_season_bindings',
      'tmdb_route_bindings',
      'tmdb_season_progress',
      'skip_segments',
      'subtitle_match',
      'danmaku_match',
      'injected_sites',
      'following',
      'ai_season_episode_mappings',
    ]) {
      result[table] =
          _db.select('SELECT COUNT(*) AS c FROM $table;').first['c'] as int;
    }
    return result;
  }

  // -------------------------------------------------------------------------
  // TMDB 元数据增强（§27）
  // -------------------------------------------------------------------------

  /// 读取匹配结论。`scope = 'entry'` 表示条目级键（`source_title` 为 `''`）。
  Row? findTmdbMatch({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String scope,
  }) {
    final rows = _db.select(
      'SELECT * FROM tmdb_matches WHERE config_id=? AND site_key=? AND vod_id=? '
      'AND source_title=? AND scope=? LIMIT 1;',
      [configId, siteKey, vodId, sourceTitle, scope],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 跨配置读取 TMDB 缓存里的海报地址。
  ///
  /// 为什么忽略 [configId]：历史记录可能属于**非生效配置**（桥接源、被切换
  /// 掉的源），而 `DatabaseTmdbMatchStore` 被 `config_id` 绑在生效配置上，
  /// 读不到那些行。补图的场景只关心「这张图有没有」，不关心它当初属于哪份
  /// 配置，所以这里不按配置收窄——按 `manual` 优先、再按新到旧取第一条。
  String? tmdbPosterUrlAcrossConfigs({
    required String siteKey,
    required String vodId,
  }) {
    final rows = _db.select(
      'SELECT poster_url FROM tmdb_matches WHERE site_key=? AND vod_id=? '
      "AND poster_url IS NOT NULL AND TRIM(poster_url)<>'' "
      'ORDER BY manual DESC, matched_at DESC LIMIT 1;',
      [siteKey, vodId],
    );
    if (rows.isEmpty) return null;
    final poster = (rows.first['poster_url'] as String?)?.trim();
    return (poster == null || poster.isEmpty) ? null : poster;
  }

  /// 写入匹配结论（按唯一键 upsert）。
  void upsertTmdbMatch({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String scope,
    required int tmdbId,
    required String mediaType,
    required String title,
    String? subtitle,
    String? overview,
    String? posterUrl,
    String? backdropUrl,
    String? credit,
    double rating = 0,
    String originalLanguage = '',
    String originCountry = '',
    bool manual = false,
    List<String> manualTitles = const [],
    int? matchedAt,
  }) {
    _db.execute(
      'INSERT INTO tmdb_matches(config_id, site_key, vod_id, source_title, scope, '
      'tmdb_id, media_type, title, subtitle, overview, poster_url, backdrop_url, '
      'credit, rating, original_language, origin_country, manual, manual_titles, '
      'matched_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(config_id, site_key, vod_id, source_title, scope) DO UPDATE SET '
      'tmdb_id=excluded.tmdb_id, media_type=excluded.media_type, '
      'title=excluded.title, subtitle=excluded.subtitle, overview=excluded.overview, '
      'poster_url=excluded.poster_url, backdrop_url=excluded.backdrop_url, '
      'credit=excluded.credit, rating=excluded.rating, '
      'original_language=excluded.original_language, '
      'origin_country=excluded.origin_country, manual=excluded.manual, '
      'manual_titles=excluded.manual_titles, matched_at=excluded.matched_at;',
      [
        configId,
        siteKey,
        vodId,
        sourceTitle,
        scope,
        tmdbId,
        mediaType,
        title,
        subtitle,
        overview,
        posterUrl,
        backdropUrl,
        credit,
        rating,
        originalLanguage,
        originCountry,
        manual ? 1 : 0,
        manualTitles.isEmpty ? null : manualTitles.join('\u0001'),
        matchedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 仅删除读到的自动结论，不碰其他标题、手动绑定或新版本。
  void removeObservedAutomaticTmdbMatch(Row row) {
    _db.execute(
      'DELETE FROM tmdb_matches WHERE config_id=? AND site_key=? AND vod_id=? '
      'AND source_title=? AND scope=? AND manual=0 AND media_type=? AND tmdb_id=? '
      'AND matched_at=? AND title=? AND subtitle IS ?;',
      [
        row['config_id'],
        row['site_key'],
        row['vod_id'],
        row['source_title'],
        row['scope'],
        row['media_type'],
        row['tmdb_id'],
        row['matched_at'],
        row['title'],
        row['subtitle'],
      ],
    );
  }

  /// 删除某条目（含全部标题键）的匹配结论。
  int removeTmdbMatches({
    required int configId,
    required String siteKey,
    required String vodId,
  }) {
    _db.execute(
      'DELETE FROM tmdb_matches WHERE config_id=? AND site_key=? AND vod_id=?;',
      [configId, siteKey, vodId],
    );
    return _db.updatedRows;
  }

  /// 读取季度绑定。
  Row? findTmdbSeasonBinding({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
  }) {
    final rows = _db.select(
      'SELECT * FROM tmdb_season_bindings WHERE config_id=? AND site_key=? '
      'AND vod_id=? AND source_title=? AND flag_key=? LIMIT 1;',
      [configId, siteKey, vodId, sourceTitle, flagKey],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 写入季度绑定（按唯一键 upsert）。
  void upsertTmdbSeasonBinding({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
    required int tmdbId,
    required String mediaType,
    required String mode,
    int? seasonNumber,
    String sourceFingerprint = '',
    int sourceEpisodeCount = 0,
    int tmdbSeasonEpisodeCount = 0,
    String? segments,
    int version = 1,
    int? updatedAt,
  }) {
    _db.execute(
      'INSERT INTO tmdb_season_bindings(config_id, site_key, vod_id, source_title, '
      'flag_key, tmdb_id, media_type, mode, season_number, source_fingerprint, '
      'source_episode_count, tmdb_season_episode_count, segments, version, updated_at) '
      'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(config_id, site_key, vod_id, source_title, flag_key) DO UPDATE SET '
      'tmdb_id=excluded.tmdb_id, media_type=excluded.media_type, mode=excluded.mode, '
      'season_number=excluded.season_number, '
      'source_fingerprint=excluded.source_fingerprint, '
      'source_episode_count=excluded.source_episode_count, '
      'tmdb_season_episode_count=excluded.tmdb_season_episode_count, '
      'segments=excluded.segments, version=excluded.version, '
      'updated_at=excluded.updated_at;',
      [
        configId,
        siteKey,
        vodId,
        sourceTitle,
        flagKey,
        tmdbId,
        mediaType,
        mode,
        seasonNumber,
        sourceFingerprint,
        sourceEpisodeCount,
        tmdbSeasonEpisodeCount,
        segments,
        version,
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 删除季度绑定（可指定线路；`flagKey` 为空时删除该条目的全部线路）。
  int removeTmdbSeasonBindings({
    required int configId,
    required String siteKey,
    required String vodId,
    String? sourceTitle,
    String? flagKey,
  }) {
    final clauses = <String>['config_id=?', 'site_key=?', 'vod_id=?'];
    final args = <Object?>[configId, siteKey, vodId];
    if (sourceTitle != null) {
      clauses.add('source_title=?');
      args.add(sourceTitle);
    }
    if (flagKey != null) {
      clauses.add('flag_key=?');
      args.add(flagKey);
    }
    _db.execute(
      'DELETE FROM tmdb_season_bindings WHERE ${clauses.join(" AND ")};',
      args,
    );
    return _db.updatedRows;
  }

  // -------------------------------------------------------------------------
  // Task5 · AI 季集逐集映射（`ai_season_mapping_service` 的持久化原语）
  // -------------------------------------------------------------------------

  /// 读取一条线路的 AI 逐集映射行。
  Row? findAiSeasonMappings({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
  }) {
    final rows = _db.select(
      'SELECT * FROM ai_season_episode_mappings WHERE config_id=? AND '
      'site_key=? AND vod_id=? AND source_title=? AND flag_key=? LIMIT 1;',
      [configId, siteKey, vodId, sourceTitle, flagKey],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 写入（upsert）一条线路的 AI 逐集映射。
  void upsertAiSeasonMappings({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
    required int tmdbId,
    required String mediaType,
    required String mode,
    required int seasonNumber,
    required double confidence,
    required List<Object?> mappings,
    required String snapshot,
    String status = 'applied',
    List<int> skippedSourceIndexes = const [],
    int? updatedAt,
  }) {
    _db.execute(
      'INSERT INTO ai_season_episode_mappings(config_id, site_key, vod_id, '
      'source_title, flag_key, tmdb_id, media_type, mode, season_number, '
      'confidence, mappings, snapshot, status, skipped_source_indexes, '
      'updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(config_id, site_key, vod_id, source_title, flag_key) '
      'DO UPDATE SET tmdb_id=excluded.tmdb_id, media_type=excluded.media_type, '
      'mode=excluded.mode, season_number=excluded.season_number, '
      'confidence=excluded.confidence, mappings=excluded.mappings, '
      'snapshot=excluded.snapshot, status=excluded.status, '
      'skipped_source_indexes=excluded.skipped_source_indexes, '
      'updated_at=excluded.updated_at;',
      [
        configId,
        siteKey,
        vodId,
        sourceTitle,
        flagKey,
        tmdbId,
        mediaType,
        mode,
        seasonNumber,
        confidence,
        jsonEncode(mappings),
        snapshot,
        status,
        jsonEncode(skippedSourceIndexes),
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 删除一条线路（或整条目的）的 AI 逐集映射。
  int removeAiSeasonMappings({
    required int configId,
    required String siteKey,
    required String vodId,
    String? sourceTitle,
    String? flagKey,
  }) {
    final clauses = <String>['config_id=?', 'site_key=?', 'vod_id=?'];
    final args = <Object?>[configId, siteKey, vodId];
    if (sourceTitle != null) {
      clauses.add('source_title=?');
      args.add(sourceTitle);
    }
    if (flagKey != null) {
      clauses.add('flag_key=?');
      args.add(flagKey);
    }
    _db.execute(
      'DELETE FROM ai_season_episode_mappings WHERE ${clauses.join(" AND ")};',
      args,
    );
    return _db.updatedRows;
  }

  // -------------------------------------------------------------------------
  // 集级手动匹配（`episode_manual_match_service` 的持久化原语）
  // -------------------------------------------------------------------------

  /// 读取一条线路的手动匹配行。
  Row? findEpisodeManualBindings({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
  }) {
    final rows = _db.select(
      'SELECT * FROM episode_manual_bindings WHERE config_id=? AND '
      'site_key=? AND vod_id=? AND source_title=? AND flag_key=? LIMIT 1;',
      [configId, siteKey, vodId, sourceTitle, flagKey],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 写入（upsert）一条线路的手动匹配锚点。
  void upsertEpisodeManualBindings({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
    required int tmdbId,
    required String mediaType,
    required List<Object?> anchors,
    int? updatedAt,
  }) {
    _db.execute(
      'INSERT INTO episode_manual_bindings(config_id, site_key, vod_id, '
      'source_title, flag_key, tmdb_id, media_type, anchors, updated_at) '
      'VALUES(?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(config_id, site_key, vod_id, source_title, flag_key) '
      'DO UPDATE SET tmdb_id=excluded.tmdb_id, '
      'media_type=excluded.media_type, anchors=excluded.anchors, '
      'updated_at=excluded.updated_at;',
      [
        configId,
        siteKey,
        vodId,
        sourceTitle,
        flagKey,
        tmdbId,
        mediaType,
        jsonEncode(anchors),
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 删除一条线路的手动匹配行，返回删除行数。
  int removeEpisodeManualBindings({
    required int configId,
    required String siteKey,
    required String vodId,
    required String sourceTitle,
    required String flagKey,
  }) {
    _db.execute(
      'DELETE FROM episode_manual_bindings WHERE config_id=? AND site_key=? '
      'AND vod_id=? AND source_title=? AND flag_key=?;',
      [configId, siteKey, vodId, sourceTitle, flagKey],
    );
    return _db.updatedRows;
  }

  /// 读取线路绑定索引。
  Row? findTmdbRouteBinding({
    required int configId,
    required String siteKey,
    required String vodId,
    required String flagKey,
  }) {
    final rows = _db.select(
      'SELECT * FROM tmdb_route_bindings WHERE config_id=? AND site_key=? '
      'AND vod_id=? AND flag_key=? LIMIT 1;',
      [configId, siteKey, vodId, flagKey],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 写入线路绑定索引。
  void upsertTmdbRouteBinding({
    required int configId,
    required String siteKey,
    required String vodId,
    required String flagKey,
    required String sourceFlag,
    required String sourceFingerprint,
    required int tmdbId,
    required String mediaType,
    required String scopeKind,
    required String seasonNumbers,
    String? segments,
    int? updatedAt,
  }) {
    _db.execute(
      'INSERT INTO tmdb_route_bindings(config_id, site_key, vod_id, flag_key, '
      'source_flag, source_fingerprint, tmdb_id, media_type, scope_kind, '
      'season_numbers, segments, updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(config_id, site_key, vod_id, flag_key) DO UPDATE SET '
      'source_flag=excluded.source_flag, '
      'source_fingerprint=excluded.source_fingerprint, tmdb_id=excluded.tmdb_id, '
      'media_type=excluded.media_type, scope_kind=excluded.scope_kind, '
      'season_numbers=excluded.season_numbers, segments=excluded.segments, '
      'updated_at=excluded.updated_at;',
      [
        configId,
        siteKey,
        vodId,
        flagKey,
        sourceFlag,
        sourceFingerprint,
        tmdbId,
        mediaType,
        scopeKind,
        seasonNumbers,
        segments,
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 删除线路绑定索引。
  int removeTmdbRouteBinding({
    required int configId,
    required String siteKey,
    required String vodId,
    required String flagKey,
  }) {
    _db.execute(
      'DELETE FROM tmdb_route_bindings WHERE config_id=? AND site_key=? '
      'AND vod_id=? AND flag_key=?;',
      [configId, siteKey, vodId, flagKey],
    );
    return _db.updatedRows;
  }

  /// 按 TMDB 身份 + 季度列出全部线路绑定（换源候选，`02` §5.5）。
  List<Row> tmdbRouteBindingsFor({
    required int configId,
    required int tmdbId,
    required String mediaType,
    required int seasonNumber,
  }) {
    // season_numbers 是 JSON 数组文本；用 LIKE 粗筛后在 Dart 侧精确判定。
    return _db.select(
      'SELECT * FROM tmdb_route_bindings WHERE config_id=? AND tmdb_id=? '
      'AND media_type=? ORDER BY updated_at DESC;',
      [configId, tmdbId, mediaType],
    );
  }

  /// 列出某配置下的**全部**线路绑定（容量淘汰用，`02` §5.5）。
  List<Row> tmdbRouteBindingsAll({required int configId}) => _db.select(
    'SELECT * FROM tmdb_route_bindings WHERE config_id=? ORDER BY updated_at ASC;',
    [configId],
  );

  /// 线路绑定索引容量上限（`02` §5.5）：超出时按 `updated_at` 淘汰最旧。
  int trimTmdbRouteBindings({int max = 512}) {
    final total =
        _db.select('SELECT COUNT(*) AS c FROM tmdb_route_bindings;').first['c']
            as int;
    if (total <= max) return 0;
    _db.execute(
      'DELETE FROM tmdb_route_bindings WHERE id IN ('
      'SELECT id FROM tmdb_route_bindings ORDER BY updated_at ASC LIMIT ?);',
      [total - max],
    );
    return _db.updatedRows;
  }

  /// 读取季度进度。
  Row? findTmdbSeasonProgress({
    required int configId,
    required String mediaType,
    required int tmdbId,
    required int seasonNumber,
  }) {
    final rows = _db.select(
      'SELECT * FROM tmdb_season_progress WHERE config_id=? AND media_type=? '
      'AND tmdb_id=? AND season_number=? LIMIT 1;',
      [configId, mediaType, tmdbId, seasonNumber],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 写入季度进度（主键覆盖，`02` §6.2）。
  void upsertTmdbSeasonProgress({
    required int configId,
    required String mediaType,
    required int tmdbId,
    required int seasonNumber,
    int episodeNumber = 0,
    int positionMs = 0,
    int durationMs = 0,
    String sourceFlag = '',
    String sourceEpisodeName = '',
    String sourceEpisodeUrl = '',
    String sourceHistoryKey = '',
    String sourceBindingKey = '',
    int? updatedAt,
  }) {
    _db.execute(
      'INSERT INTO tmdb_season_progress(config_id, media_type, tmdb_id, '
      'season_number, episode_number, position_ms, duration_ms, source_flag, '
      'source_episode_name, source_episode_url, source_history_key, '
      'source_binding_key, updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(config_id, media_type, tmdb_id, season_number) DO UPDATE SET '
      'episode_number=excluded.episode_number, position_ms=excluded.position_ms, '
      'duration_ms=excluded.duration_ms, source_flag=excluded.source_flag, '
      'source_episode_name=excluded.source_episode_name, '
      'source_episode_url=excluded.source_episode_url, '
      'source_history_key=excluded.source_history_key, '
      'source_binding_key=excluded.source_binding_key, '
      'updated_at=excluded.updated_at;',
      [
        configId,
        mediaType,
        tmdbId,
        seasonNumber,
        episodeNumber,
        positionMs,
        durationMs,
        sourceFlag,
        sourceEpisodeName,
        sourceEpisodeUrl,
        sourceHistoryKey,
        sourceBindingKey,
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 列出某节目的全部季度进度（历史投影用，`02` §7.1）。
  List<Row> tmdbSeasonProgressFor({
    required int configId,
    required String mediaType,
    required int tmdbId,
  }) => _db.select(
    'SELECT * FROM tmdb_season_progress WHERE config_id=? AND media_type=? '
    'AND tmdb_id=? ORDER BY season_number ASC;',
    [configId, mediaType, tmdbId],
  );

  /// 删除单个季度进度（删除某季历史时使用，`02` §7.4）。
  int removeTmdbSeasonProgress({
    required int configId,
    required String mediaType,
    required int tmdbId,
    required int seasonNumber,
  }) {
    _db.execute(
      'DELETE FROM tmdb_season_progress WHERE config_id=? AND media_type=? '
      'AND tmdb_id=? AND season_number=?;',
      [configId, mediaType, tmdbId, seasonNumber],
    );
    return _db.updatedRows;
  }

  /// 删除整部节目的全部季度进度（「删除整部节目」二级操作，`02` §7.4）。
  int removeTmdbSeasonProgressForMedia({
    required int configId,
    required String mediaType,
    required int tmdbId,
  }) {
    _db.execute(
      'DELETE FROM tmdb_season_progress WHERE config_id=? AND media_type=? '
      'AND tmdb_id=?;',
      [configId, mediaType, tmdbId],
    );
    return _db.updatedRows;
  }

  /// 清空全部季度进度（「清空历史」使用；**保留**匹配与绑定，`03` §6.5）。
  int clearTmdbSeasonProgress() {
    _db.execute('DELETE FROM tmdb_season_progress;');
    return _db.updatedRows;
  }

  /// 列出某配置下的**全部**季度进度（历史投影，`02` §7.1）。
  List<Row> tmdbSeasonProgressAll({required int configId}) => _db.select(
    'SELECT * FROM tmdb_season_progress WHERE config_id=? '
    'ORDER BY updated_at DESC;',
    [configId],
  );

  /// 按关联的来源历史键查找季度进度（续播恢复用，`02` §6.3）。
  List<Row> tmdbSeasonProgressByHistory({
    required int configId,
    required String sourceHistoryKey,
  }) => _db.select(
    'SELECT * FROM tmdb_season_progress WHERE config_id=? AND '
    'source_history_key=? ORDER BY updated_at DESC;',
    [configId, sourceHistoryKey],
  );

  /// 原生 SQL 计数（健康度检查、集成测试使用）。
  int count(String table) =>
      _db.select('SELECT COUNT(*) AS c FROM $table;').first['c'] as int;

  /// `meta` 表中的 `schema_version` 值（迁移校验用）。
  String? get schemaVersionValue {
    final rows = _db.select('SELECT value FROM meta WHERE key=?;', [
      'schema_version',
    ]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  // -------------------------------------------------------------------------
  // Phase 9 · 站点注入（`README.md` P1-2）
  // -------------------------------------------------------------------------

  List<InjectedSiteEntry> injectedSites() {
    return _db
        .select('SELECT * FROM injected_sites ORDER BY updated_at DESC;')
        .map((row) {
          try {
            return InjectedSiteEntry.fromRow(row);
          } catch (_) {
            return null;
          }
        })
        .whereType<InjectedSiteEntry>()
        .toList();
  }

  void upsertInjectedSite(InjectedSiteEntry entry) {
    _db.execute(
      'INSERT INTO injected_sites(key, name, type, enabled, json, updated_at) '
      'VALUES(?,?,?,?,?,?) '
      'ON CONFLICT(key) DO UPDATE SET name=excluded.name, type=excluded.type, '
      'enabled=excluded.enabled, json=excluded.json, '
      'updated_at=excluded.updated_at;',
      [
        entry.key,
        entry.site.name,
        entry.site.type,
        entry.enabled ? 1 : 0,
        jsonEncode(entry.site.toJson()),
        entry.updatedAt,
      ],
    );
  }

  void deleteInjectedSite(String key) {
    _db.execute('DELETE FROM injected_sites WHERE key=?;', [key]);
  }

  // -------------------------------------------------------------------------
  // Phase 9 · 片头片尾标记 / 字幕与弹幕匹配记忆（`docs/phase9/design/01`–`02`）
  // -------------------------------------------------------------------------

  /// 读取某部影片的片头/片尾标记；没有记录时返回空。
  SkipSegments skipSegmentsFor({
    required String siteKey,
    required String vodId,
  }) {
    final rows = _db.select(
      'SELECT opening_ms, ending_ms FROM skip_segments '
      'WHERE site_key=? AND vod_id=? LIMIT 1;',
      [siteKey, vodId],
    );
    if (rows.isEmpty) return const SkipSegments.none();
    final row = rows.first;
    return SkipSegments.fromMs(
      openingMs: row['opening_ms'],
      endingMs: row['ending_ms'],
    );
  }

  /// 写入/覆盖片头片尾标记。传 null 表示清除该侧标记。
  void upsertSkipSegments({
    required String siteKey,
    required String vodId,
    int? introEndMs,
    int? outroStartMs,
    int? updatedAt,
  }) {
    final intro = _positiveOrNull(introEndMs);
    final outro = _positiveOrNull(outroStartMs);
    if (intro == null && outro == null) {
      deleteSkipSegments(siteKey: siteKey, vodId: vodId);
      return;
    }
    _db.execute(
      'INSERT INTO skip_segments(site_key, vod_id, opening_ms, ending_ms, updated_at) '
      'VALUES(?,?,?,?,?) '
      'ON CONFLICT(site_key, vod_id) DO UPDATE SET '
      'opening_ms=excluded.opening_ms, ending_ms=excluded.ending_ms, '
      'updated_at=excluded.updated_at;',
      [
        siteKey,
        vodId,
        intro,
        outro,
        updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  /// 删除某部影片的标记。
  void deleteSkipSegments({required String siteKey, required String vodId}) {
    _db.execute('DELETE FROM skip_segments WHERE site_key=? AND vod_id=?;', [
      siteKey,
      vodId,
    ]);
  }

  /// 读写字幕匹配记忆（键：站点 + 影片 + 集名）。
  SubtitleMatchRecord? subtitleMatchFor({
    required String siteKey,
    required String vodId,
    required String episodeName,
  }) {
    final rows = _db.select(
      'SELECT * FROM subtitle_match WHERE site_key=? AND vod_id=? '
      'AND episode_name=? LIMIT 1;',
      [siteKey, vodId, episodeName],
    );
    return rows.isEmpty ? null : SubtitleMatchRecord.fromRow(rows.first);
  }

  void upsertSubtitleMatch(SubtitleMatchRecord record) {
    _db.execute(
      'INSERT INTO subtitle_match(site_key, vod_id, episode_name, provider_id, '
      'asset_id, title, language, url, updated_at) VALUES(?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(site_key, vod_id, episode_name) DO UPDATE SET '
      'provider_id=excluded.provider_id, asset_id=excluded.asset_id, '
      'title=excluded.title, language=excluded.language, url=excluded.url, '
      'updated_at=excluded.updated_at;',
      [
        record.siteKey,
        record.vodId,
        record.episodeName,
        record.providerId,
        record.assetId,
        record.title,
        record.language,
        record.url,
        record.updatedAt,
      ],
    );
  }

  void deleteSubtitleMatch({
    required String siteKey,
    required String vodId,
    required String episodeName,
  }) {
    _db.execute(
      'DELETE FROM subtitle_match WHERE site_key=? AND vod_id=? '
      'AND episode_name=?;',
      [siteKey, vodId, episodeName],
    );
  }

  /// 读写弹幕匹配记忆。
  DanmakuMatchRecord? danmakuMatchFor({
    required String siteKey,
    required String vodId,
    required String episodeName,
  }) {
    final rows = _db.select(
      'SELECT * FROM danmaku_match WHERE site_key=? AND vod_id=? '
      'AND episode_name=? LIMIT 1;',
      [siteKey, vodId, episodeName],
    );
    return rows.isEmpty ? null : DanmakuMatchRecord.fromRow(rows.first);
  }

  void upsertDanmakuMatch(DanmakuMatchRecord record) {
    _db.execute(
      'INSERT INTO danmaku_match(site_key, vod_id, episode_name, provider_id, '
      'entry_id, title, episode, url, updated_at) VALUES(?,?,?,?,?,?,?,?,?) '
      'ON CONFLICT(site_key, vod_id, episode_name) DO UPDATE SET '
      'provider_id=excluded.provider_id, entry_id=excluded.entry_id, '
      'title=excluded.title, episode=excluded.episode, url=excluded.url, '
      'updated_at=excluded.updated_at;',
      [
        record.siteKey,
        record.vodId,
        record.episodeName,
        record.providerId,
        record.entryId,
        record.title,
        record.episode,
        record.url,
        record.updatedAt,
      ],
    );
  }

  void deleteDanmakuMatch({
    required String siteKey,
    required String vodId,
    required String episodeName,
  }) {
    _db.execute(
      'DELETE FROM danmaku_match WHERE site_key=? AND vod_id=? '
      'AND episode_name=?;',
      [siteKey, vodId, episodeName],
    );
  }

  static int? _positiveOrNull(int? value) =>
      value == null || value <= 0 ? null : value;

  /// 删除数据目录后重建：关闭并重新打开同一路径由调用方负责。
  bool get isHealthy {
    try {
      _db.select('SELECT 1;');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 数据库文件路径（内存库返回 null）。
  String? get path {
    try {
      return _db.select('PRAGMA database_list;').isEmpty
          ? null
          : _db.select('PRAGMA database_list;').first['file'] as String?;
    } catch (_) {
      return null;
    }
  }
}

enum HealthAction { home, category, detail, play }

/// 配置内容的稳定摘要：先归一化再摘要。
///
/// 为什么不在库里的原文上直接摘要：库里存的是上一次解析并归一化后的 JSON，
/// 而刷新时手里是刚落库前的 AppConfig。两边都走「解析 → toJson」再摘要，
/// 摘要才只表达「内容有没有变」，不受字段顺序或旧版归一化差异影响。
/// 历史坏行解析失败时退回对已剥离敏感字段的原文摘要——摘要只是「变没变」的
/// 判据，退化成字节比较也好过抛异常把刷新打断。
String configRecordContentHash(Map<String, Object?> json) {
  final safe = TmdbCredentialIngress.stripRootField(json);
  try {
    return configContentDigest(parseConfigRecord(safe).toJson());
  } catch (_) {
    return configContentDigest(safe);
  }
}

/// 从存储中的 JSON 恢复 [AppConfig]。
///
/// 复用配置文件解析路径，保证“导入 → 保存 → 恢复”与“重新导入”得到同样的模型，
/// 避免两套逻辑分叉。
AppConfig parseConfigRecord(Map<String, Object?> json) {
  json = TmdbCredentialIngress.stripRootField(json);
  final sites = <Site>[];
  for (final item in asList(json['sites'])) {
    final site = Site.fromJson(item);
    if (site != null) sites.add(site);
  }
  if (sites.isEmpty) {
    throw AppError(AppErrorKind.configInvalid, '恢复的配置没有可用站点');
  }
  final headers = <HeaderRule>[];
  for (final item in asList(json['headers'])) {
    final rule = HeaderRule.fromJson(item);
    if (rule != null) headers.add(rule);
  }
  final parses = <ParseEntry>[];
  for (final item in asList(json['parses'])) {
    final entry = ParseEntry.fromJson(item);
    if (entry != null) parses.add(entry);
  }
  final urls = <ConfigRepositoryEntry>[];
  for (final item in asList(json['urls'])) {
    final entry = ConfigRepositoryEntry.fromJson(item);
    if (entry != null) urls.add(entry);
  }
  final lives = <LiveSource>[];
  for (final item in asList(json['lives'])) {
    final source = LiveSource.fromJson(item);
    if (source != null) lives.add(source);
  }

  final known = <String>{
    'name',
    'spider',
    'sites',
    'parses',
    'flags',
    'lives',
    'doh',
    'proxy',
    'hosts',
    'headers',
    'rules',
    'hlsRules',
    'groupRules',
    'ads',
    'wallpaper',
    'logo',
    'notice',
    'home',
    'parse',
    'urls',
    'msg',
  };
  final extra = <String, Object?>{};
  for (final entry in json.entries) {
    if (!known.contains(entry.key)) extra[entry.key] = entry.value;
  }

  return AppConfig(
    name: asNonEmptyString(json['name']),
    spider: asNonEmptyString(json['spider']),
    sites: sites,
    parses: parses,
    flags: asList(json['flags']).map(asNonEmptyString).whereType<String>().toList(),
    lives: lives,
    doh: asList(json['doh']),
    proxy: asList(json['proxy']),
    hosts: asList(json['hosts']),
    headers: headers,
    rules: asList(json['rules']),
    hlsRules: asList(json['hlsRules']),
    groupRules: asList(json['groupRules']),
    ads: asList(json['ads']),
    wallpaper: asNonEmptyString(json['wallpaper']),
    logo: asNonEmptyString(json['logo']),
    notice: asNonEmptyString(json['notice']),
    home: asNonEmptyString(json['home']),
    parse: asNonEmptyString(json['parse']),
    urls: urls,
    msg: asNonEmptyString(json['msg']),
    hasMsgKey: json.containsKey('msg'),
    extra: extra,
  );
}

/// 删除缓存目录后可重建：清理搜索缓存与图片缓存目录（§16.3）。
Future<void> resetCacheDirectory(String cacheDir) async {
  final directory = Directory(cacheDir);
  if (await directory.exists()) {
    await directory.delete(recursive: true);
  }
  await directory.create(recursive: true);
}
