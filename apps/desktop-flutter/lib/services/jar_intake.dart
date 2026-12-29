/// T3（csp_*）桌面 JAR 站源的**静态检测与导入**（ADR-0002、
/// docs/reference/win-box-borrowings.md §12.6）。
///
/// 约束：
/// - 只**静态读取** zip 目录项与文件树，绝不加载类、绝不执行站源代码
///   （PRODUCT.md：UI/服务层不得直接执行 Spider / 网络逻辑）；
/// - classes.dex 用 **zip 条目名精确匹配**判定，不再用裸字节子串搜索
///   （后者在普通桌面 jar 里恰好出现该字样即假阳，见 §12.6.2 缺陷①）；
/// - **目录入口**（含 .class 的目录）同样在检测范围内（旧实现直接返回 false，
///   属漏判，见 §12.6.2 缺陷②）；
/// - 判定结论只有一处来源：spider_router.dart 的可用性文案与设置页的检测结果
///   都读本文件，避免「设置页说 A、站点页说 B」（§12.6.2 缺陷③）；
/// - 解析失败与非 zip 一律给出**结构化**结论，不把异常抛给 UI。
///
/// 诚实边界（§12.6.5）：本文件只是**静态判定**。能通过 desktopReady 只说明
/// 「不含 dex、不含原生库、可被宿主按 zip 加载」，**不保证**站点可用——入口类仍须
/// 继承 webhtv.spider.Spider 或提供静态 createSpider(Map)
/// （sidecars/spider-host-jvm/.../EntryLoader.java:84-99）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'log_service.dart';

/// 单次静态检测的结论分级。
enum JarVerdict {
  /// 桌面 JVM 可直接加载：无 *.dex、无 *.so，且含 class 条目。
  desktopReady,

  /// 源码入口（.java 或含 .java 的目录）：需宿主用 JDK 编译。
  ///
  /// 当前 csp_* 绑定只解析 index.jar 或类目录（CspJvmBinding.entryFor），
  /// 因此源码入口**不落盘**，如实提示改用 manifest（spider-local:）。
  sourceReady,

  /// 含 *.dex、且**不含** ABI 原生库（`lib/**/*.so`）：可在导入期预转译为桌面 JVM
  /// 可加载的 class jar（sidecar 的 `webhtv.spider.DexIntakeCli`）。
  ///
  /// `assets/**/*.so` **不**构成拒绝理由：安卓只从 `lib/<abi>/` 加载 ABI 原生库，
  /// assets 下的 .so 只能由加固壳自己按绝对路径 load，dex 照样能转译（见 [JarInspection.note]）。
  ///
  /// 只在正常解析路径上给出——兜底字节扫描无法确认有没有 lib/*.so，见 [androidJar]。
  translatableDex,

  /// 含 *.dex、但**无法确认**是否也能转译的 Android 站源：JVM 无法加载（ADR-0002）。
  ///
  /// 当前只有一条产生路径：zip 中央目录解析失败后的字节扫描兜底——该路径只看到
  /// 「内容里出现过 classes.dex」，看不到完整条目名清单，因此无法排除 lib/*.so，
  /// 不能当作可转译入口。
  androidJar,

  /// 含 `lib/**/*.so`（ABI 原生库，安卓只会从这里加载），或**没有 dex 可转译**的
  /// 裸 .so 条目：依赖 Android/ARM 原生库，桌面 JVM 无法加载。
  nativeLibrary,

  /// 检测到 Guard / DexNative 系加固壳特征，不承诺 dex 转译可用。
  shellGuard,

  /// 无 dex / 无原生库，但没有任何 class 条目：宿主加载时以 ClassNotFound 收场。
  missingEntryClass,

  /// 无法按 zip 解析（不是 jar，或文件已损坏），或入口为空。
  malformed,

  /// 入口路径不存在。
  missingSource,
}

/// 静态检测报告（纯数据，可单测）。
class JarInspection {
  const JarInspection({
    required this.verdict,
    required this.sourcePath,
    this.entryCount = 0,
    this.dexEntries = const [],
    this.nativeEntries = const [],
    this.classEntries = const [],
    this.sourceEntries = const [],
    this.shellEntries = const [],
    this.expectedClass,
    this.entryClassFound = false,
    this.note = '',
    this.unpackedPayload = false,
  });

  final JarVerdict verdict;
  final String sourcePath;
  final int entryCount;
  final List<String> dexEntries;
  final List<String> nativeEntries;
  final List<String> classEntries;
  final List<String> sourceEntries;

  /// 命中的加固壳资源条目（`assets/*.guard`）。
  ///
  /// 加固壳的拒绝文案必须**点名**壳资源（例 `assets/wexshinidie.guard`），
  /// 否则用户看到的是「含原生库」这种和他手里的 jar 对不上的结论。
  /// 只有 dex 里带壳标记时该列表为空，此时文案退回到 dex 条目名。
  final List<String> shellEntries;

  /// 该检测对象是**加固壳的解包产物**（见 [JarIntake.inspectUnpackedPayload]）。
  ///
  /// 原生库口径两边一致（只有 `lib/**/*.so` 拒绝，`assets/**/*.so` 都放行），
  /// 本字段只用来标记**入口本身就是 payload**，好让 [summary] 说清「这是解包产物」；
  /// payload 里依赖 native 的调用会抛 UnsatisfiedLinkError，不做静默降级。
  final bool unpackedPayload;

  /// 期望的入口类名（csp_Demo → Demo）。
  final String? expectedClass;

  /// 是否找到了与 [expectedClass] 同名的 class 条目（仅作**提示**，
  /// 不影响 spider_router 的可用性判定——入口类可能带包名或另有 createSpider）。
  final bool entryClassFound;

  /// 附加说明（例如「类目录入口」）。
  final String note;

  /// 是否可落盘到 `<config>/spiders/csp/<siteKey>/`。
  ///
  /// 两种情况可以通过：[JarVerdict.desktopReady]（桌面 jar 直接可加载）与
  /// [JarVerdict.translatableDex]（导入期预转译成桌面 class jar，见 [JarIntake.install]
  /// 的 translateDex）。含 ABI 原生库（lib/**）、无类条目、损坏、不可转译的 dex 一律拒绝且不落盘
  /// （§12.6.4 ①②）。
  bool get installable =>
      verdict == JarVerdict.desktopReady ||
      verdict == JarVerdict.translatableDex;

  bool get isAndroid => verdict == JarVerdict.androidJar;

  /// 面向用户的一句话结论（与 spider_router.dart 的措辞保持一致）。
  String get summary {
    switch (verdict) {
      case JarVerdict.desktopReady:
        final missing = entryClassFound
            ? ''
            : '（未找到与「${expectedClass ?? '?'}」同名的 class，宿主加载时可能报 ClassNotFound）';
        return '可导入的桌面入口：$entryCount 个条目，无 classes.dex、无原生库。$missing';
      case JarVerdict.sourceReady:
        return '这是源码入口（${sourceEntries.length} 个 .java）：需要 JDK 编译，'
            '当前 csp_ 绑定只解析 index.jar / 类目录，请改用 manifest（spider-local:）。';
      case JarVerdict.translatableDex:
        final shellNative = nativeEntries.isEmpty
            ? ''
            : _previewEntries(nativeEntries);
        if (unpackedPayload) {
          return '这是加固壳的**解包产物**（${dexEntries.length} 个 dex 条目'
              '${shellNative.isEmpty ? '' : '，含原生库条目 $shellNative'}）：'
              'classes.dex 可转译为桌面可加载的 class jar；'
              '依赖 native 的调用会如实抛 UnsatisfiedLinkError，不静默降级。';
        }
        if (nativeEntries.isNotEmpty) {
          // 加固壳形态（FishGuard 这类）：壳把 .so 放在 assets/ 下，安卓不会把它们
          // 当 ABI 原生库加载，所以 dex 仍按可转译放行——但必须点名条目并说清
          // native 调用会失败，不能让人以为白捡了一个完整实现。
          return '这是 Android 站源入口（内含 classes.dex，共 ${dexEntries.length} 个 dex 条目，'
              '另有 assets 下的壳原生库 $shellNative）：安卓只从 lib/<abi>/ 加载 ABI 原生库，'
              '这些条目只能由壳自己按绝对路径 load，不构成拒绝理由；'
              '可在导入时转译为桌面可加载的 class jar，'
              '依赖 native 的调用会如实抛 UnsatisfiedLinkError。';
        }
        return '这是 Android 站源入口（内含 classes.dex，共 ${dexEntries.length} 个 dex 条目）：'
            '无原生库，可在导入时转译为桌面可加载的 class jar。';
      case JarVerdict.androidJar:
        if (note.startsWith('加固壳检测')) {
          return '$note，无法确认可转译性，因此不自动导入；请检查入口或交由安卓端运行。';
        }
        return '该入口看起来含 classes.dex（${dexEntries.take(3).join('、')}），'
            '但 zip 结构已损坏、无法确认是否还含原生库（lib/*.so），'
            '因此不做自动转译；JVM 无法加载（ADR-0002）。';
      case JarVerdict.nativeLibrary:
        return '该入口含原生库（${nativeEntries.take(3).join('、')}），'
            '只能在安卓端运行，桌面 JVM 无法加载。'
            '如需在 PC 上使用，请在安卓端运行该配置，再通过「安卓设备接入」导入。';
      case JarVerdict.shellGuard:
        final shell = (shellEntries.isNotEmpty ? shellEntries : dexEntries)
            .take(3)
            .join('、');
        return '检测到加固壳站源特征'
            '${shell.isEmpty ? '（Guard / DexNative）' : '（$shell）'}：'
            '需要 ARM 解包桥（unidbg）先解出 payload 才能转译，'
            '桌面 JVM 无法直接加载；未安装解包运行时时不自动导入，'
            '也可通过「安卓设备接入」交给安卓端运行。';
      case JarVerdict.missingEntryClass:
        return '可解析但没有任何 .class 条目（宿主会以 ClassNotFound 收场）：'
            '入口必须继承 webhtv.spider.Spider 或提供静态 createSpider(Map)。';
      case JarVerdict.malformed:
        return '无法按 zip 解析（可能不是 jar，或文件已损坏）。';
      case JarVerdict.missingSource:
        return '入口路径不存在：$sourcePath';
    }
  }
}

/// 导入结果。
class JarInstallResult {
  const JarInstallResult({
    required this.ok,
    required this.siteKey,
    this.targetPath,
    this.error,
    this.inspection,
    this.dexTranslation,
  });

  /// 是否**落盘成功**。与转译成败**无关**：转译结果单独看 [dexTranslation]，
  /// 文案由上层（spider_router）决定。落盘成功而转译失败时本字段仍为 true。
  final bool ok;
  final String siteKey;
  final String? targetPath;
  final String? error;
  final JarInspection? inspection;

  /// 导入期预转译（DexIntakeCli）的一行 JSON 结果，原样来自 CLI：
  /// 成功 `{'ok': true, 'bundle': …, 'classCount': …, 'cached': …, 'sourceSha256': …, 'archive': …}`，
  /// 失败 `{'ok': false, 'stage': …, 'message': …}`。
  ///
  /// 为 null 表示**没有转译**（调用方未注入 translateDex，或入口本来不是 dex）。
  /// 分工：本文件只负责记录，可用性/文案由上层按 `dexTranslation['ok']` 决定。
  final Map<String, Object?>? dexTranslation;
}

/// 已安装到缓存目录的一个 csp_* 条目（含当前磁盘内容的静态结论）。
class InstalledJar {
  const InstalledJar({
    required this.siteKey,
    required this.directory,
    required this.entryPath,
    required this.inspection,
  });

  final String siteKey;
  final String directory;
  final String entryPath;
  final JarInspection inspection;
}

/// T3 桌面 jar 的静态检测与导入。
/// 把解压输出按块交给回调；回调返回 false 后不再接收任何数据。
class _LimitedByteSink implements Sink<List<int>> {
  _LimitedByteSink(this._accept);

  final bool Function(List<int> block) _accept;
  bool _closed = false;

  @override
  void add(List<int> data) {
    if (_closed || data.isEmpty) return;
    if (!_accept(data)) _closed = true;
  }

  @override
  void close() => _closed = true;
}

/// 中央目录里的一条记录（只保留检测需要的字段）。
class _ZipEntry {
  const _ZipEntry({
    required this.name,
    required this.method,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.isSymbolicLink,
  });

  final String name;
  final int method;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final bool isSymbolicLink;
}

/// 中央目录扫描结果。
class _ZipCatalog {
  const _ZipCatalog({
    required this.entries,
    required this.totalEntries,
    required this.centralDirectoryOffset,
    required this.centralDirectorySize,
  });

  final List<_ZipEntry> entries;
  final int totalEntries;
  final int centralDirectoryOffset;
  final int centralDirectorySize;
}

/// 加固壳 dex 扫描：是否命中 / 未能完成的原因。
typedef ShellScan = ({bool guarded, String? failure});

/// 文案里点名条目：最多 3 个，其余只报总数（长列表会把结论本身淹没）。
String _previewEntries(List<String> entries) {
  final head = entries.take(3).join('、');
  return entries.length > 3 ? '$head 等 ${entries.length} 个' : head;
}

typedef _JvmProxyMigration = ({int changed, List<String> warnings});

class JarIntake {
  const JarIntake._();

  static final _siteCommits = <String, Future<void>>{};

  /// Orders automatic assembly with installs and probe writes for this target.
  /// Owner callbacks must not reenter a commit for the same target.
  static Future<T?> withAutomaticCommit<T>(
    String targetDir, {
    required Future<bool> Function() stillCurrent,
    required Future<T> Function() commit,
  }) => _withSiteCommit<T?>(targetDir, () async {
    if (!await stillCurrent()) return null;
    return await commit();
  });

  static Future<T> _withSiteCommit<T>(
    String targetDir,
    Future<T> Function() work,
  ) async {
    final normalized = p.normalize(p.absolute(targetDir));
    final key = Platform.isWindows ? normalized.toLowerCase() : normalized;
    final previous = _siteCommits[key] ?? Future<void>.value();
    final done = Completer<void>();
    _siteCommits[key] = done.future;
    await previous;
    try {
      return await work();
    } finally {
      done.complete();
      if (identical(_siteCommits[key], done.future)) _siteCommits.remove(key);
    }
  }

  /// 检测时最多读取的条目数（防御超大 jar）。
  static const int maxEntries = 50000;

  /// csp_* → 类名（对齐 EntryLoader.resolveClassName：去 csp_ 前缀）。
  static String classNameFor(String siteKey) {
    final trimmed = siteKey.trim();
    if (trimmed.toLowerCase().startsWith('csp_')) return trimmed.substring(4);
    return trimmed;
  }

  /// 入口是否为**不可转译**的 Android jar（即判为 [JarVerdict.androidJar]）。
  ///
  /// 供 `CspJvmBinding.isAndroidJar`（services/spider_registry.dart）委托调用，
  /// 保证站点列表文案与设置页检测结论来自**同一处判定**（§12.6.2 缺陷③）。
  ///
  /// 边界：含 dex 且无原生库的入口现在是 [JarVerdict.translatableDex]（可转译），
  /// **不再**算「Android 站源」；只有兜底字节扫描出来的结论才算。
  /// 把已装站点的 `limits` 抬到**当前最小值**（512 MiB / 120 s CPU）。
  ///
  /// 为什么需要：限额写在每个站点的 `manifest.json` 里，改默认值只影响**新装**站点。
  /// 而 256 MiB 会被「首次在进程内转译 payload」的 257 MiB 峰值顶穿 → 作业对象静默
  /// 杀进程（2026-11-21 实测：WexAiWenCai / WexAiBoBo / WexAiReBo 就是这么崩的，
  /// 用户只看到 `code=1`）。不迁移的话老目录会继续崩，用户只能手动删目录。
  ///
  /// 只升不降：用户手工调得更大的站点保持原样。返回被改写的站点数。
  static int ensureMinimumLimits({
    required String root,
    LogService? log,
    int memoryMiB = 512,
    int cpuSeconds = 120,
  }) {
    final cspDir = Directory(p.join(root, 'csp'));
    if (!cspDir.existsSync()) return 0;
    var changed = 0;
    for (final site in cspDir.listSync().whereType<Directory>()) {
      final manifest = File(p.join(site.path, 'manifest.json'));
      if (!manifest.existsSync()) continue;
      try {
        final decoded = jsonDecode(manifest.readAsStringSync());
        if (decoded is! Map) continue;
        final map = Map<String, Object?>.from(decoded);
        final limits = map['limits'];
        final current = limits is Map
            ? Map<String, Object?>.from(limits)
            : <String, Object?>{};
        final memory = current['memoryMiB'];
        final cpu = current['cpuSeconds'];
        final needsMemory = memory is! int || memory < memoryMiB;
        final needsCpu = cpu is! int || cpu < cpuSeconds;
        if (!needsMemory && !needsCpu) continue;
        if (needsMemory) current['memoryMiB'] = memoryMiB;
        if (needsCpu) current['cpuSeconds'] = cpuSeconds;
        map['limits'] = current;
        manifest.writeAsStringSync(jsonEncode(map), flush: true);
        changed++;
      } catch (error) {
        log?.warning('迁移站点限额失败 ${site.path}：$error', scope: 'spider');
      }
    }
    if (changed > 0) {
      notifySiteFilesChanged();
      log?.info(
        '站点限额已迁移：$changed 个抬到 memoryMiB>=$memoryMiB / cpuSeconds>=$cpuSeconds',
        scope: 'spider',
      );
    }
    return changed;
  }

  /// 给 **jvm** 站源的 manifest 补上本机代理授权（对齐安卓：所有已加载站源
  /// 都能用 `/proxy?do=…`，应用再把参数转给站源的 `proxy(Map)`）。
  ///
  /// 纯函数、幂等；返回是否改动。只碰 `localProxy` 与 `proxy` 能力，
  /// 其它权限与能力原样保留；非 jvm 运行时一律不动（python/js 站源没有这条数据面）。
  ///
  /// **声明 `proxy` 能力不代表一定能用**：宿主在握手时会按站源是否真的实现了
  /// `proxy(Map)` 重新裁剪能力集（`SidecarServer` 的 `supportsProxyHttp()`），
  /// 所以这里多声明是安全的，不会给没有该方法的站源凭空开通道。
  static bool upgradeJvmProxyAuthorization(Map<String, Object?> manifest) {
    if (manifest['runtime'] != 'jvm') return false;
    var changed = false;
    final permissions = manifest['permissions'] is Map
        ? Map<String, Object?>.from(manifest['permissions'] as Map)
        : <String, Object?>{};
    if (permissions['localProxy'] != true) {
      permissions['localProxy'] = true;
      changed = true;
    }
    final capabilities = manifest['capabilities'] is List
        ? List<Object?>.from(manifest['capabilities'] as List)
        : <Object?>[];
    if (!capabilities.contains('proxy')) {
      capabilities.add('proxy');
      changed = true;
    }
    if (!changed) return false;
    manifest['permissions'] = permissions;
    manifest['capabilities'] = capabilities;
    return true;
  }

  /// 启动迁移：把存量 `csp/*/manifest.json` 里 jvm 站源的授权补齐。
  ///
  /// 前置条件（2026-11-27 已修）：`CatVodSpiderAdapter.supportsProxyHttp()` 现在把
  /// 「非静态 proxy」当作**不支持**而不是抛异常——在此之前的真机版本会在能力协商阶段
  /// 崩掉整个 sidecar（`SPIDER_CRASHED code=1 代理处理器必须是静态 Object[] 方法`）。
  ///
  /// 为什么必须有：权限写在每个站点的 manifest 里，改默认值只影响新装站点；
  /// 存量站点不迁移的话，用户只能逐个删目录重导才用得上弹幕等 `/proxy` 能力。
  static int ensureJvmLocalProxy({required String root, LogService? log}) {
    return _reportJvmProxyMigration(_migrateJvmLocalProxy(root), log);
  }

  /// 启动时在单个后台 isolate 逐站迁移，注册表扫描前须等待完成。
  /// 日志和站点缓存属于调用方，只把变更数和失败信息带回来。
  static Future<int> ensureJvmLocalProxyAsync({
    required String root,
    LogService? log,
  }) async {
    final result = await Isolate.run(() => _migrateJvmLocalProxy(root));
    return _reportJvmProxyMigration(result, log);
  }

  static _JvmProxyMigration _migrateJvmLocalProxy(String root) {
    final cspDir = Directory(p.join(root, 'csp'));
    if (!cspDir.existsSync()) return (changed: 0, warnings: const []);
    final warnings = <String>[];
    var changed = 0;
    for (final site in cspDir.listSync().whereType<Directory>()) {
      final manifest = File(p.join(site.path, 'manifest.json'));
      try {
        if (!manifest.existsSync()) continue;
        final decoded = jsonDecode(manifest.readAsStringSync());
        if (decoded is! Map) continue;
        final map = Map<String, Object?>.from(decoded);
        if (!upgradeJvmProxyAuthorization(map)) continue;
        manifest.writeAsStringSync(jsonEncode(map), flush: true);
        changed++;
      } catch (error) {
        warnings.add('迁移本机代理授权失败 ${site.path}：$error');
      }
    }
    return (changed: changed, warnings: warnings);
  }

  static int _reportJvmProxyMigration(
    _JvmProxyMigration result,
    LogService? log,
  ) {
    for (final message in result.warnings) {
      log?.warning(message, scope: 'spider');
    }
    final changed = result.changed;
    if (changed > 0) {
      notifySiteFilesChanged();
      log?.info('本机代理授权已迁移：$changed 个 jvm 站源', scope: 'spider');
    }
    return changed;
  }

  static bool hasAndroidDex(String path) =>
      inspectPath(path).verdict == JarVerdict.androidJar;

  /// 静态检测一个入口（jar 文件 / 目录 / .java 文件）。
  ///
  /// 不加载类、不执行代码、不落盘；仅有界读取 dex 元数据识别加固壳。
  /// 同一入口的静态结论缓存（`path + size + mtime + 参数` 失效）。
  ///
  /// 为什么需要：站点选择器与路由会对**同一个入口**反复调用 [inspectPath]（列表每次
  /// 重建、每次分类都调一次），而每次都要打开 zip 读中央目录。实测上百个站点连着
  /// 做一遍是几百毫秒的同步 I/O，全压在 UI isolate 上——点开站点列表会明显顿一下。
  /// 只缓存**文件**入口：目录入口的 mtime 不随内容变化，缓存会给出过期结论。
  static final Map<String, ({int size, int mtimeMs, JarInspection result})>
  _inspectCache = {};

  static Future<JarInspection> inspectPathInBackground(
    String sourcePath, {
    String? expectedClass,
    bool unpackedPayload = false,
  }) => Isolate.run(
    () => inspectPath(
      sourcePath,
      expectedClass: expectedClass,
      unpackedPayload: unpackedPayload,
    ),
  );

  static JarInspection inspectPath(
    String sourcePath, {
    String? expectedClass,
    bool unpackedPayload = false,
  }) {
    final type = FileSystemEntity.typeSync(sourcePath);
    if (type == FileSystemEntityType.notFound) {
      return JarInspection(
        verdict: JarVerdict.missingSource,
        sourcePath: sourcePath,
      );
    }
    if (type == FileSystemEntityType.directory) {
      return _inspectDirectory(
        Directory(sourcePath),
        expectedClass: expectedClass,
        unpackedPayload: unpackedPayload,
      );
    }
    final key = '$sourcePath|${expectedClass ?? ''}|$unpackedPayload';
    final stat = FileStat.statSync(sourcePath);
    final mtime = stat.modified.millisecondsSinceEpoch;
    final cached = _inspectCache[key];
    if (cached != null && cached.size == stat.size && cached.mtimeMs == mtime) {
      return cached.result;
    }
    final result = _inspectFile(
      File(sourcePath),
      expectedClass: expectedClass,
      unpackedPayload: unpackedPayload,
    );
    if (_inspectCache.length > 512) _inspectCache.clear();
    _inspectCache[key] = (size: stat.size, mtimeMs: mtime, result: result);
    return result;
  }

  /// 检测**加固壳解包产物**（`ShellUnpack` 产出的 payload jar）。
  ///
  /// 与 [inspectPath] 的唯一区别：payload 里的 `assets/*.so` / `lib/*.so`
  /// **不**触发 [JarVerdict.nativeLibrary]——它们是 payload 自己的原生依赖，
  /// 要跑的那一份仍然是 `classes.dex`。结论为 [JarVerdict.translatableDex]，
  /// 并在 [JarInspection.note] 里写明「native 调用会抛 UnsatisfiedLinkError」，
  /// 不做静默降级：能装就装，装不了的调用如实失败。
  static JarInspection inspectUnpackedPayload(
    String path, {
    String? expectedClass,
  }) => inspectPath(path, expectedClass: expectedClass, unpackedPayload: true);

  // ---------------------------------------------------------------------------
  // 检测
  // ---------------------------------------------------------------------------

  static JarInspection _inspectFile(
    File file, {
    String? expectedClass,
    bool unpackedPayload = false,
  }) {
    final path = file.path;

    if (path.toLowerCase().endsWith('.java')) {
      return JarInspection(
        verdict: JarVerdict.sourceReady,
        sourcePath: path,
        entryCount: 1,
        sourceEntries: [p.basename(path)],
        expectedClass: expectedClass,
        note: '单文件源码入口',
      );
    }

    final catalog = _readZipCatalog(path);
    if (catalog == null) {
      // 兜底：只有**确实是 zip**（魔数 50 4B 03 04）却解析失败时才做字节扫描，
      // 避免「文件里恰好出现 classes.dex 字样」被误判（§12.6.4 ⑦）。
      //
      // 这条分支只能看到字节流，看不到条目名清单，因此**无法确认**有没有原生库
      // （lib/*.so）：不能当作可转译入口，仍判 androidJar（拒绝落盘）。
      if (_hasZipMagic(file) && _containsAscii(file, 'classes.dex')) {
        return JarInspection(
          verdict: JarVerdict.androidJar,
          sourcePath: path,
          dexEntries: const ['classes.dex'],
          expectedClass: expectedClass,
          note: 'zip 解析失败，按字节扫描兜底判定',
        );
      }
      return JarInspection(
        verdict: JarVerdict.malformed,
        sourcePath: path,
        expectedClass: expectedClass,
      );
    }
    // 中央目录不完整时不能只看「我读到的这些条目」——漏掉的 lib/*.so 会让整个
    // 拒绝链失效（旧实现的 maxEntries 截断就是这个洞）。按「无法确认」处置。
    if (catalog.entries.length != catalog.totalEntries) {
      return JarInspection(
        verdict: JarVerdict.androidJar,
        sourcePath: path,
        entryCount: catalog.entries.length,
        expectedClass: expectedClass,
        note: 'zip 中央目录不完整，无法确认是否含原生库',
      );
    }
    if (catalog.entries.any((entry) => entry.isSymbolicLink)) {
      return JarInspection(
        verdict: JarVerdict.androidJar,
        sourcePath: path,
        entryCount: catalog.entries.length,
        expectedClass: expectedClass,
        note: '含符号链接条目，无法安全检测',
      );
    }
    return _classifyNames(
      path,
      [for (final entry in catalog.entries) entry.name],
      expectedClass: expectedClass,
      allowNativeEntries: unpackedPayload,
      scanDex: (dexNames) => _scanJarDex(path, catalog, dexNames),
    );
  }

  static JarInspection _inspectDirectory(
    Directory directory, {
    String? expectedClass,
    bool unpackedPayload = false,
  }) {
    final names = <String>[];
    try {
      for (final entity in directory.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        names.add(p.relative(entity.path, from: directory.path));
        if (names.length >= maxEntries) break;
      }
    } catch (_) {
      return JarInspection(
        verdict: JarVerdict.malformed,
        sourcePath: directory.path,
        expectedClass: expectedClass,
      );
    }
    if (names.isEmpty) {
      return JarInspection(
        verdict: JarVerdict.malformed,
        sourcePath: directory.path,
        expectedClass: expectedClass,
        note: '目录为空',
      );
    }
    return _classifyNames(
      directory.path,
      names,
      expectedClass: expectedClass,
      isDirectory: true,
      allowNativeEntries: unpackedPayload,
      scanDex: (dexNames) => _scanDirectoryDex(directory.path, dexNames),
    );
  }

  static JarInspection _classifyNames(
    String sourcePath,
    List<String> names, {
    String? expectedClass,
    bool isDirectory = false,
    // 解包产物（payload）：`lib/*.so` / `assets/*.so` 是 payload 自己的原生
    // 依赖，不构成拒绝理由——要跑的 classes.dex 仍然可以转译。壳 jar 里
    // 的同名条目则相反（见下面的判定顺序注释）。
    bool allowNativeEntries = false,
    ShellScan Function(List<String> dexEntries)? scanDex,
  }) {
    final dex = <String>[];
    final classes = <String>[];
    final sources = <String>[];
    // .so 按位置分两类：只有 lib/<abi>/ 下的是安卓真正会加载的 ABI 原生库；
    // assets/ 下的是壳自带的资源（加固壳自己按绝对路径 load）。其余位置无法确认
    // 安卓会不会加载它，按拒绝处置。
    final native = <String>[];
    final abiNative = <String>[];
    final assetNative = <String>[];
    for (final name in names) {
      final lower = name.toLowerCase();
      // 目录项判定只看**条目名**：不解压、不读内容。
      if (lower.endsWith('/') || lower.endsWith('\\')) continue;
      final base = p.basename(lower);
      if (base.endsWith('.dex')) {
        dex.add(name);
      } else if (base.endsWith('.so')) {
        native.add(name);
        if (lower.replaceAll('\\', '/').startsWith('assets/')) {
          assetNative.add(name);
        } else {
          abiNative.add(name);
        }
      } else if (base.endsWith('.class')) {
        classes.add(name);
      } else if (base.endsWith('.java')) {
        sources.add(name);
      }
    }

    final expected = expectedClass?.trim();
    final found =
        expected != null &&
        expected.isNotEmpty &&
        classes.any((c) => p.basename(c) == '$expected.class');

    // 判定顺序（加固壳 → 原生库 → dex）三条都不是随手排的：
    //
    // 1. **加固壳优先**：wex 这类入口是「dex + assets/*.so + assets/*.guard」，
    //    壳先判就不会被报成「含原生库」——那是让用户去看他自己的 jar 里根本没
    //    提过的东西，而真正该做的是解包（见 shell_unpack.dart）。
    // 2. **原生库其次**：dex 预转译只解决「JVM 不认 dalvik 字节码」，不解决原生
    //    实现只能在 Android/ARM 上跑的依赖（§12.6.4 ①、ADR-0002）；含 lib/*.so
    //    的 jar 一律拒绝落盘，否则转译成功也加载不出原生实现。
    //    但 assets/ 下的 .so **不**构成拒绝理由：安卓只从 lib/<abi>/ 加载 ABI
    //    原生库，加固壳（FishGuard 等）放在 assets/ 的 .so 只能由壳自己按绝对路径
    //    load，而壳包里的 classes.dex 往往能正常转译——拒绝只会让整包一个都用不了。
    //    没有 dex 可转译时仍旧拒绝：纯壳 .so 没有可交付的东西。
    // 3. 最后才看 dex。
    final guard = _scanShellGuard(sourcePath, names, dex, isDirectory, scanDex);
    if (guard.guarded || guard.failure != null) {
      return JarInspection(
        verdict: guard.guarded ? JarVerdict.shellGuard : JarVerdict.androidJar,
        sourcePath: sourcePath,
        entryCount: names.length,
        dexEntries: dex,
        nativeEntries: native,
        classEntries: classes,
        sourceEntries: sources,
        shellEntries: guard.shellEntries,
        expectedClass: expectedClass,
        entryClassFound: found,
        note: guard.failure ?? '',
      );
    }
    final blockedByNative =
        !allowNativeEntries &&
        (abiNative.isNotEmpty || (dex.isEmpty && assetNative.isNotEmpty));
    if (blockedByNative) {
      return JarInspection(
        verdict: JarVerdict.nativeLibrary,
        sourcePath: sourcePath,
        entryCount: names.length,
        dexEntries: dex,
        nativeEntries: native,
        classEntries: classes,
        sourceEntries: sources,
        expectedClass: expectedClass,
        entryClassFound: found,
      );
    }
    if (dex.isNotEmpty) {
      // 走到这里说明 dex 可以在导入期转译：要么确认没有任何原生库，要么原生库
      // 全在 assets/ 下（壳资源，安卓不会当 ABI 原生库加载），要么这是一份**解包
      // 产物**（它的原生库属于 payload 自己）。
      return JarInspection(
        verdict: JarVerdict.translatableDex,
        sourcePath: sourcePath,
        entryCount: names.length,
        dexEntries: dex,
        nativeEntries: native,
        classEntries: classes,
        sourceEntries: sources,
        expectedClass: expectedClass,
        entryClassFound: found,
        note: allowNativeEntries && native.isNotEmpty
            ? '该入口是加固壳的解包产物：含原生库条目（${_previewEntries(native)}），'
                  '依赖 native 的调用会如实抛 UnsatisfiedLinkError，不静默降级'
            : assetNative.isNotEmpty
            ? '含 assets 下的壳原生库（${_previewEntries(assetNative)}）：安卓只从 '
                  'lib/<abi>/ 加载 ABI 原生库，这些条目只能由壳自己按绝对路径 load，'
                  '不构成拒绝理由。代价必须说清：依赖它们的调用在桌面端要么如实抛 '
                  'UnsatisfiedLinkError，要么被壳自己吞掉后返回准入占位信封'
                  '（hostAdmission），适配层识别后按「站在本宿主不可用」上报，两条路都不伪装成功'
            : '',
        unpackedPayload: allowNativeEntries,
      );
    }
    if (classes.isEmpty) {
      if (sources.isNotEmpty) {
        return JarInspection(
          verdict: JarVerdict.sourceReady,
          sourcePath: sourcePath,
          entryCount: names.length,
          sourceEntries: sources,
          expectedClass: expectedClass,
          note: isDirectory ? '源码目录' : '源码入口',
        );
      }
      return JarInspection(
        verdict: JarVerdict.missingEntryClass,
        sourcePath: sourcePath,
        entryCount: names.length,
        expectedClass: expectedClass,
      );
    }
    return JarInspection(
      verdict: JarVerdict.desktopReady,
      sourcePath: sourcePath,
      entryCount: names.length,
      classEntries: classes,
      sourceEntries: sources,
      expectedClass: expectedClass,
      entryClassFound: found,
      note: isDirectory ? '类目录入口' : 'jar 入口',
    );
  }

  /// 读取 zip **中央目录**（不解压任何条目）作为检测输入。
  ///
  /// 为什么不用 `ZipDecoder`：它在 `decodeStream` 里会**急切解压**符号链接条目，
  /// 且 `content` 的膨胀量只受内存限制。检测只需要条目名与声明大小，自己走中央
  /// 目录既能拿到完整清单（不再被 `maxEntries` 截断而漏掉骨架里的 lib/*.so），
  /// 也不会因为一个「声明 1 字节、实际 40 MiB」的条目把内存打爆。
  ///
  /// 返回 null 表示无法按 zip 完整解析——调用方必须按「无法确认」处理，不得乐观放行。
  static _ZipCatalog? _readZipCatalog(String path) {
    RandomAccessFile? handle;
    try {
      handle = File(path).openSync();
      final length = handle.lengthSync();
      if (length < 22) return null;
      final tailLength = length < 66 * 1024 ? length : 66 * 1024;
      handle.setPositionSync(length - tailLength);
      final tail = handle.readSync(tailLength);
      final eocd = _findEndOfCentralDirectory(tail);
      if (eocd < 0) return null;
      final totalEntries = _le16(tail, eocd + 10);
      final directorySize = _le32(tail, eocd + 12);
      final directoryOffset = _le32(tail, eocd + 16);
      // zip64 与本实现的定长字段不兼容：如实报「无法完整检测」，不猜。
      if (totalEntries == 0xffff ||
          directorySize == 0xffffffff ||
          directoryOffset == 0xffffffff) {
        return null;
      }
      if (totalEntries == 0) return null;
      if (directorySize > _maxDirectoryBytes) return null;
      if (directoryOffset + directorySize > length) return null;
      handle.setPositionSync(directoryOffset);
      final directory = handle.readSync(directorySize);
      final entries = <_ZipEntry>[];
      var cursor = 0;
      while (cursor + 46 <= directory.length) {
        if (_le32(directory, cursor) != 0x02014b50) return null;
        final madeBy = _le16(directory, cursor + 4);
        final method = _le16(directory, cursor + 10);
        final compressedSize = _le32(directory, cursor + 20);
        final uncompressedSize = _le32(directory, cursor + 24);
        final nameLength = _le16(directory, cursor + 28);
        final extraLength = _le16(directory, cursor + 30);
        final commentLength = _le16(directory, cursor + 32);
        final externalAttributes = _le32(directory, cursor + 38);
        final localOffset = _le32(directory, cursor + 42);
        final nameStart = cursor + 46;
        final nameEnd = nameStart + nameLength;
        if (nameEnd > directory.length) return null;
        entries.add(
          _ZipEntry(
            name: utf8.decode(
              directory.sublist(nameStart, nameEnd),
              allowMalformed: true,
            ),
            method: method,
            compressedSize: compressedSize,
            uncompressedSize: uncompressedSize,
            localHeaderOffset: localOffset,
            // 0xA000 是 UNIX 符号链接；archive 会为它急切解压目标路径。
            isSymbolicLink:
                (madeBy >> 8) == 3 &&
                ((externalAttributes >> 16) & 0xf000) == 0xa000,
          ),
        );
        cursor = nameEnd + extraLength + commentLength;
      }
      return _ZipCatalog(
        entries: entries,
        totalEntries: totalEntries,
        centralDirectoryOffset: directoryOffset,
        centralDirectorySize: directorySize,
      );
    } catch (_) {
      return null;
    } finally {
      // Windows 上必须释放句柄，否则紧接着的移动/删除会失败。
      try {
        handle?.closeSync();
      } catch (_) {}
    }
  }

  /// 中央目录本身的大小上限：超过就不做检测（视为无法完整确认）。
  static const int _maxDirectoryBytes = 16 * 1024 * 1024;

  static int _findEndOfCentralDirectory(List<int> tail) {
    for (var offset = tail.length - 22; offset >= 0; offset--) {
      if (_le32(tail, offset) == 0x06054b50) return offset;
    }
    return -1;
  }

  static int _le16(List<int> bytes, int offset) =>
      bytes[offset] | (bytes[offset + 1] << 8);

  static int _le32(List<int> bytes, int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  /// 只在**读取时**限量：预算必须约束真正读到的字节数，而不是 zip 头里声明的
  /// 大小（后者由攻击者填写，声明 1 字节也能解出 40 MiB）。
  static const int _guardScanBudget = 32 * 1024 * 1024;
  static const int _guardScanBlock = 64 * 1024;

  /// 逐块扫描 dex：先拼上跨块边界的尾部再判定，避免标记被切在块之间而漏检。
  static ({List<int> tail, bool found}) _scanChunk(
    List<int> previousTail,
    List<int> chunk,
  ) {
    final buffer = <int>[...previousTail, ...chunk];
    for (final descriptor in _guardDescriptors) {
      if (_containsAsciiBytes(buffer, descriptor)) {
        return (tail: const <int>[], found: true);
      }
    }
    final keep = _guardDescriptors
        .map((descriptor) => descriptor.length - 1)
        .reduce((a, b) => a > b ? a : b);
    return (
      tail: buffer.length <= keep
          ? buffer
          : buffer.sublist(buffer.length - keep),
      found: false,
    );
  }

  static ShellScan _scanDirectoryDex(String root, List<String> dexEntries) {
    var read = 0;
    var tail = const <int>[];
    try {
      for (final name in dexEntries) {
        final source = File(p.join(root, name)).openSync();
        try {
          while (true) {
            final remaining = _guardScanBudget - read;
            if (remaining <= 0) {
              return (guarded: false, failure: '加固壳检测超过32 MiB预算');
            }
            final block = source.readSync(
              remaining < _guardScanBlock ? remaining : _guardScanBlock,
            );
            if (block.isEmpty) break;
            read += block.length;
            final scanned = _scanChunk(tail, block);
            if (scanned.found) return (guarded: true, failure: null);
            tail = scanned.tail;
          }
        } finally {
          source.closeSync();
        }
      }
      return (guarded: false, failure: null);
    } catch (_) {
      return (guarded: false, failure: '加固壳检测未完成：dex 内容不可读取');
    }
  }

  /// 从 jar 里按块读出 dex 条目内容并扫描。
  ///
  /// 两条硬约束，缺一条这个检测就会被恶意 zip 击穿：
  /// 1. 只从**本地文件头记录的真实偏移**开始读，绝不信中央目录里声明的边界；
  /// 2. 压缩条目的解压输出也要限量——deflate 的膨胀比可达 1000:1，只压压缩大小没用。
  static ShellScan _scanJarDex(
    String path,
    _ZipCatalog catalog,
    List<String> dexEntries,
  ) {
    RandomAccessFile? handle;
    var read = 0;
    var tail = const <int>[];
    try {
      handle = File(path).openSync();
      for (final entry in catalog.entries) {
        if (!dexEntries.contains(entry.name)) continue;
        final dataStart = _localDataOffset(handle, entry);
        if (dataStart == null) {
          return (guarded: false, failure: '加固壳检测未完成：条目偏移不可读');
        }
        if (entry.method != 0 && entry.method != 8) {
          return (guarded: false, failure: '加固壳检测未完成：不支持的压缩方式');
        }
        final remaining = _guardScanBudget - read;
        if (remaining <= 0) {
          return (guarded: false, failure: '加固壳检测超过32 MiB预算');
        }
        // 压缩数据本身也限量：超过剩余预算就不必读了，直接如实报预算不足。
        if (entry.compressedSize > remaining) {
          return (guarded: false, failure: '加固壳检测超过32 MiB预算');
        }
        handle.setPositionSync(dataStart);
        final compressed = handle.readSync(entry.compressedSize);
        if (compressed.length != entry.compressedSize) {
          return (guarded: false, failure: '加固壳检测未完成：条目数据被截断');
        }
        if (!_endsAtStructure(
          handle,
          dataStart + entry.compressedSize,
          catalog,
          handle.lengthSync(),
        )) {
          return (guarded: false, failure: '加固壳检测未完成：条目大小声明与实际不符');
        }
        final blocks = entry.method == 0
            ? <List<int>>[compressed]
            : _inflateBounded(compressed, remaining);
        if (blocks == null) {
          return (guarded: false, failure: '加固壳检测超过32 MiB预算');
        }
        for (final block in blocks) {
          read += block.length;
          if (read > _guardScanBudget) {
            return (guarded: false, failure: '加固壳检测超过32 MiB预算');
          }
          final scanned = _scanChunk(tail, block);
          if (scanned.found) return (guarded: true, failure: null);
          tail = scanned.tail;
        }
      }
      return (guarded: false, failure: null);
    } catch (_) {
      return (guarded: false, failure: '加固壳检测未完成：dex 内容不可读取');
    } finally {
      try {
        handle?.closeSync();
      } catch (_) {}
    }
  }

  /// 同步解压 raw deflate，输出超过 [limit] 立即放弃（返回 null）。
  static List<List<int>>? _inflateBounded(List<int> compressed, int limit) {
    final blocks = <List<int>>[];
    var produced = 0;
    var overflow = false;
    final sink = _LimitedByteSink((block) {
      produced += block.length;
      if (produced > limit) {
        overflow = true;
        return false;
      }
      blocks.add(block);
      return true;
    });
    // zip 的 method 8 是**裸 deflate**，没有 zlib 头/尾；用 zlib 包装解码会抛。
    final conversion = ZLibDecoder(raw: true).startChunkedConversion(sink);
    conversion.add(compressed);
    if (overflow) return null;
    conversion.close();
    return overflow ? null : blocks;
  }

  /// 条目的数据区是否真的在声明大小处结束。
  ///
  /// 声明大小可能说谎（声明 1 字节、实际 36 MiB）。若不校验，检测只读 1 字节
  /// 就宣称「扫过整个 dex」，然后给出可转译结论——把未检查的内容当成检查过。
  /// 数据区之后必须是下一个本地文件头，或中央目录本身。
  static bool _endsAtStructure(
    RandomAccessFile handle,
    int dataEnd,
    _ZipCatalog catalog,
    int fileLength,
  ) {
    if (dataEnd > fileLength) return false;
    if (dataEnd == catalog.centralDirectoryOffset) return true;
    if (dataEnd + 4 > fileLength) return false;
    handle.setPositionSync(dataEnd);
    final probe = handle.readSync(4);
    if (probe.length != 4) return false;
    if (_le32(probe, 0) == 0x04034b50) return true;
    // zip 允许本地头与中央目录之间夹着数据描述符或归档级注释。
    return _le32(probe, 0) == 0x02014b50 || _le32(probe, 0) == 0x08074b50;
  }

  static int? _localDataOffset(RandomAccessFile handle, _ZipEntry entry) {
    handle.setPositionSync(entry.localHeaderOffset);
    final header = handle.readSync(30);
    if (header.length < 30 || _le32(header, 0) != 0x04034b50) return null;
    final nameLength = _le16(header, 26);
    final extraLength = _le16(header, 28);
    return entry.localHeaderOffset + 30 + nameLength + extraLength;
  }

  static const _guardDescriptors = [
    'DexNative;',
    'BaseSpiderGuard;',
    'Shinidie;',
  ];

  static ({bool guarded, String? failure, List<String> shellEntries})
  _scanShellGuard(
    String path,
    List<String> names,
    List<String> dexEntries,
    bool isDirectory,
    ShellScan Function(List<String> dexEntries)? scanDex,
  ) {
    // 壳资源条目（`assets/*.guard`）本身就是结论：wex 的 `assets/wexshinidie.guard`
    // 必须被文案点名，否则用户只看到「含原生库」这种和他手里 jar 对不上的说明。
    final guards = <String>[
      for (final name in names)
        if (_isGuardAsset(name)) name,
    ];
    if (guards.isNotEmpty) {
      return (guarded: true, failure: null, shellEntries: guards);
    }
    if (dexEntries.isEmpty || scanDex == null) {
      return (guarded: false, failure: null, shellEntries: const <String>[]);
    }
    final scanned = scanDex(dexEntries);
    return (
      guarded: scanned.guarded,
      failure: scanned.failure,
      shellEntries: const <String>[],
    );
  }

  static bool _isGuardAsset(String name) {
    final normalized = name.replaceAll('\\', '/').toLowerCase();
    return normalized.startsWith('assets/') && normalized.endsWith('.guard');
  }

  static bool _containsAsciiBytes(List<int> bytes, String marker) {
    final pattern = marker.codeUnits;
    outer:
    for (var offset = 0; offset + pattern.length <= bytes.length; offset++) {
      for (var index = 0; index < pattern.length; index++) {
        if (bytes[offset + index] != pattern[index]) continue outer;
      }
      return true;
    }
    return false;
  }

  static bool _hasZipMagic(File file) {
    try {
      final handle = file.openSync();
      try {
        final head = handle.readSync(4);
        return head.length == 4 &&
            head[0] == 0x50 &&
            head[1] == 0x4b &&
            head[2] == 0x03 &&
            head[3] == 0x04;
      } finally {
        handle.closeSync();
      }
    } catch (_) {
      return false;
    }
  }

  static bool _containsAscii(File file, String needle) {
    final target = needle.codeUnits;
    try {
      final bytes = file.readAsBytesSync();
      outer:
      for (var i = 0; i + target.length <= bytes.length; i++) {
        for (var j = 0; j < target.length; j++) {
          if (bytes[i + j] != target[j]) continue outer;
        }
        return true;
      }
    } catch (_) {}
    return false;
  }

  // ---------------------------------------------------------------------------
  // 导入 / 移除（落盘与回滚）
  // ---------------------------------------------------------------------------

  /// 已安装的 csp_* 站点 key（按目录名，已排序）。
  static List<String> installedSiteKeys(String cspRoot) {
    final installed = describeInstalled(cspRoot);
    return [for (final entry in installed) entry.siteKey];
  }

  /// 已安装的 csp_* 条目（含静态检测结论，供设置页回显）。
  ///
  /// 只读磁盘、不落盘；目录为空或不可读时返回空列表而不抛异常。
  static List<InstalledJar> describeInstalled(String cspRoot) {
    final dir = Directory(cspRoot);
    if (!dir.existsSync()) return const [];
    try {
      final installed = <InstalledJar>[];
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final siteKey = p.basename(entity.path);
        final entry = _entryIn(entity);
        if (entry == null) continue;
        installed.add(
          InstalledJar(
            siteKey: siteKey,
            directory: entity.path,
            entryPath: entry,
            inspection: inspectPath(
              entry,
              expectedClass: classNameFor(siteKey),
            ),
          ),
        );
      }
      installed.sort((a, b) => a.siteKey.compareTo(b.siteKey));
      return installed;
    } catch (_) {
      return const [];
    }
  }

  /// 缓存目录内的入口：优先 `index.jar`，其次唯一的一个 jar，最后类目录。
  ///
  /// 顺序与 `CspJvmBinding.entryFor` 保持一致（两处必须给出同一个入口，
  /// 否则设置页检测的与站点页加载的不是同一个文件）。
  static String? _entryIn(Directory directory) {
    final index = File(p.join(directory.path, 'index.jar'));
    if (index.existsSync()) return index.path;
    final jars =
        directory
            .listSync(followLinks: false)
            .whereType<File>()
            .where((file) => file.path.toLowerCase().endsWith('.jar'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    if (jars.isNotEmpty) return jars.first.path;
    for (final entity in directory.listSync(followLinks: false)) {
      if (entity is Directory && _containsClass(entity)) return entity.path;
    }
    return null;
  }

  static bool _containsClass(Directory directory) {
    try {
      for (final entity in directory.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File && entity.path.toLowerCase().endsWith('.class')) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// 静态检测 + 落盘到 [targetDir]。
  ///
  /// 纪律：
  /// - 检测不通过（原生库 / 损坏 / 不可转译的 dex 等）**一律不落盘**，也不覆盖既有文件；
  /// - 落盘采用「暂存名 → 原子 rename」，与 backup_service.dart 同一范式；
  /// - 写入 intake.json 记录来源 / SHA-256 / 时间，供回滚与诊断（§12.6.2）。
  ///
  /// [translateDex]：导入期的预转译钩子（由调用方注入，通常是 sidecar 的
  /// `webhtv.spider.DexIntakeCli`），用依赖注入而非直接 import，避免引入 import 环。
  /// 只有 [JarVerdict.translatableDex] 且钩子非 null 时才调用；失败**不影响** `ok`
  /// （`ok` 表示落盘成功），结果放进 [JarInstallResult.dexTranslation] 与 intake.json
  /// 的 `dexTranslation` 字段。省略时完全跳过转译（既有调用方行为不变）。
  static Future<JarInstallResult> install({
    required String sourcePath,
    required String targetDir,
    required String siteKey,
    String? className,
    LogService? log,
    Future<Map<String, Object?>> Function({
      required String siteDir,
      required String archive,
    })?
    translateDex,
    bool unpackedPayload = false,
    bool manualOverride = false,
    Future<bool> Function()? stillCurrent,
  }) async {
    final expected = className?.trim().isNotEmpty == true
        ? className!.trim()
        : classNameFor(siteKey);
    // 解包产物按**payload 口径**检测：它含 `assets/*.so` 也只是 payload 自己的
    // 原生依赖，要跑的仍是 classes.dex（见 inspectUnpackedPayload）。
    final inspection = await inspectPathInBackground(
      sourcePath,
      expectedClass: expected,
      unpackedPayload: unpackedPayload,
    );
    if (!inspection.installable) {
      log?.warning(
        '拒绝导入 T3 桌面站源 site=$siteKey verdict=${inspection.verdict.name} '
        'source=$sourcePath',
        scope: 'spider',
      );
      return JarInstallResult(
        ok: false,
        siteKey: siteKey,
        error: inspection.summary,
        inspection: inspection,
      );
    }

    Directory? staging;
    try {
      final source = File(sourcePath);
      final targetRoot = Directory(targetDir);
      await targetRoot.create(recursive: true);

      final isJar = sourcePath.toLowerCase().endsWith('.jar');
      final entryName = isJar ? 'index.jar' : 'classes';
      staging = await targetRoot.createTemp('.install-');
      final stagedPath = p.join(staging.path, entryName);

      // 先写暂存名，再原子替换，避免中途失败留下半个入口。
      if (isJar) {
        await source.copy(stagedPath);
      } else {
        await _copyTree(
          Directory(sourcePath),
          await Directory(stagedPath).create(recursive: true),
        );
      }

      final digest = await _sourceSha256InBackground(sourcePath, isJar);
      return await _withSiteCommit(targetDir, () async {
        if (stillCurrent != null && !await stillCurrent()) {
          return JarInstallResult(
            ok: false,
            siteKey: siteKey,
            error: '站源已变更，本次导入已取消',
            inspection: inspection,
          );
        }
        final legacyJar = File(p.join(targetDir, 'index.jar'));
        if (await legacyJar.exists()) await legacyJar.delete();
        final legacyDir = Directory(p.join(targetDir, 'classes'));
        if (await legacyDir.exists()) await legacyDir.delete(recursive: true);

        if (isJar) {
          await File(stagedPath).rename(p.join(targetDir, 'index.jar'));
        } else {
          await Directory(stagedPath).rename(p.join(targetDir, 'classes'));
        }

        // 落盘成功后才转译：转译读的就是刚就位的入口，且失败不回滚落盘结果。
        Map<String, Object?>? dexTranslation;
        if (inspection.verdict == JarVerdict.translatableDex &&
            translateDex != null) {
          dexTranslation = await _translateDex(
            translate: translateDex,
            siteKey: siteKey,
            // 目录入口没有 jar，按入口路径传入，由 CLI 自行判定并如实报失败。
            archive: p.join(targetDir, entryName),
            siteDir: targetDir,
            log: log,
          );
        }

        final bool? unpackedMarker = unpackedPayload ? true : null;
        await File(p.join(targetDir, 'intake.json')).writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'siteKey': siteKey,
            'className': expected,
            'entry': entryName,
            'sourcePath': p.normalize(sourcePath),
            'sourceSha256': digest,
            'installedAt': DateTime.now().toIso8601String(),
            'verdict': inspection.verdict.name,
            'entryCount': inspection.entryCount,
            'note': inspection.note,
            'unpackedPayload': ?unpackedMarker,
            if (manualOverride) 'manualOverride': true,
            'dexTranslation': ?dexTranslation,
          }),
          flush: true,
        );

        // `manifest.json` 是**启动 sidecar 的必需输入**（`Host.java` 在文件缺失时直接
        // 以退出码 2 结束，宿主侧现在会读成「协议或 manifest 非法：…」并判定确定性失败）。此前这里
        // 只写 intake.json，`spider_router.cspLocalSpider` 却按约定指向
        // `<站点目录>/manifest.json`，两者对不上，dex 站点于是每次启动都崩在 2。
        await _writeLaunchManifest(
          targetDir: targetDir,
          siteKey: siteKey,
          entryName: entryName,
          className: expected,
        );

        log?.info(
          'T3 桌面站源已导入 site=$siteKey entry=$entryName '
          'entries=${inspection.entryCount} sha256=${digest.substring(0, 12)}',
          scope: 'spider',
        );
        notifySiteFilesChanged();
        return JarInstallResult(
          ok: true,
          siteKey: siteKey,
          targetPath: targetDir,
          inspection: inspection,
          dexTranslation: dexTranslation,
        );
      });
    } catch (error) {
      log?.error('导入 T3 桌面站源失败 site=$siteKey：$error', scope: 'spider');
      return JarInstallResult(
        ok: false,
        siteKey: siteKey,
        error: '写入失败：$error',
        inspection: inspection,
      );
    } finally {
      if (staging != null) {
        try {
          await staging.delete(recursive: true);
        } catch (error) {
          log?.warning('清理导入暂存失败 site=$siteKey：$error', scope: 'spider');
        }
      }
    }
  }

  /// 调用注入的预转译钩子，**绝不抛出**：异常兜底成 `ok:false` 结论。
  ///
  /// 日志只写 siteKey / cached / classCount / stage / message，不写站点凭据。
  static Future<Map<String, Object?>> _translateDex({
    required Future<Map<String, Object?>> Function({
      required String siteDir,
      required String archive,
    })
    translate,
    required String siteKey,
    required String siteDir,
    required String archive,
    LogService? log,
  }) async {
    try {
      final result = await translate(siteDir: siteDir, archive: archive);
      if (result['ok'] == true) {
        log?.info(
          '导入期预转译完成 site=$siteKey cached=${result['cached']} '
          'classCount=${result['classCount']}',
          scope: 'spider',
        );
      } else {
        log?.warning(
          '导入期预转译失败 site=$siteKey stage=${result['stage']} '
          'message=${result['message']}',
          scope: 'spider',
        );
      }
      return result;
    } on Exception catch (error) {
      log?.warning('导入期预转译异常 site=$siteKey：$error', scope: 'spider');
      return {'ok': false, 'stage': '', 'message': '$error'};
    }
  }

  /// 同步确保 `<targetDir>/manifest.json` 存在（自愈旧导入）。
  ///
  /// 为什么需要自愈：`manifest.json` 的写入是 P1-2 后期才补上的，此前导入的站点
  /// 目录里只有 `index.jar` + `intake.json`，而 `Host.java` 对缺失的 manifest 直接
  /// 退出码 2。不补写的话，用户必须删掉站点目录重新导入才能恢复——那等于把内部
  /// 实现变更的成本转嫁给用户。
  ///
  /// 已有内容只允许按已安装的 generated-shell 证据补授权；普通 manifest 不覆盖。
  /// 把已装入口的 manifest.config.className 对齐到 api 推导的类名。
  ///
  /// 旧版本按站点 key 推类名（中文标签会变成 com.github.catvod.spider.金牌影视），
  /// 站点直接 ClassNotFoundException；缓存复用分支必须先改这行再复用，否则升级
  /// 救不回旧目录，用户只能手删。只改 className，不动其它字段。
  static bool alignLaunchClassName({
    required String targetDir,
    required String siteKey,
    required String className,
  }) {
    final record = probeRecord(targetDir);
    if (record?['siteKey'] != siteKey ||
        record?['installed'] != true ||
        record?['sourceUrl'] is! String ||
        (record?['sourceUrl'] as String).isEmpty ||
        record?['shellPayload'] != null ||
        record?['verdict'] == JarVerdict.shellGuard.name) {
      return false;
    }
    final intake = intakeRecord(targetDir);
    if (intake?['unpackedPayload'] == true ||
        intake?['manualOverride'] == true) {
      return false;
    }
    final automaticSha = record?['sha256'];
    final installedSha = intake?['sourceSha256'];
    if (automaticSha is String &&
        installedSha is String &&
        automaticSha != installedSha) {
      return false;
    }
    final file = File(p.join(targetDir, 'manifest.json'));
    if (!file.existsSync()) return false;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is! Map || raw['key'] != siteKey) return false;
      final config = raw['config'];
      if (config is! Map) return false;
      if (config['className'] == className) return false;
      config['className'] = className;
      file.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(raw),
        flush: true,
      );
      notifySiteFilesChanged();
      return true;
    } catch (_) {
      return false;
    }
  }

  static void ensureLaunchManifest({
    required String targetDir,
    required String siteKey,
    LogService? log,
  }) {
    final manifest = File(p.join(targetDir, 'manifest.json'));
    if (manifest.existsSync()) {
      _authorizeGeneratedShell(targetDir, siteKey, log);
      return;
    }
    final entry = File(p.join(targetDir, 'index.jar')).existsSync()
        ? 'index.jar'
        : (Directory(p.join(targetDir, 'classes')).existsSync()
              ? 'classes'
              : null);
    if (entry == null) return;
    try {
      manifest.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'abi': 'webhtv-ipc-v1',
          'abiMinor': 0,
          'key': siteKey,
          'name': siteKey,
          'runtime': 'jvm',
          'entry': entry,
          'capabilities': const [
            'home',
            'category',
            'detail',
            'search',
            'play',
            'proxy',
          ],
          'permissions': const {
            'network': true,
            // 对齐安卓：jvm 站源可以用 `/proxy?do=…`（弹幕等），应用再转给站源。
            // 非静态 proxy 的站源由宿主在能力协商时判为不支持（不会崩，见 ADR-0003）。
            'localProxy': true,
            'ui': false,
            'storage': 'cache-only',
            'process': false,
            'clipboard': false,
            'browser': false,
          },
          'limits': const {
            // 512 而不是 256：实测加固壳站点**首次**在进程内转译 payload 时峰值 commit
            // 约 257 MiB（1193 类 + dex2jar），正好越过 256 MiB 的作业对象上限，被
            // JOB_OBJECT_LIMIT_PROCESS_MEMORY 静默杀掉——stderr 什么都不留、退出码 1，
            // 用户看到的是「sidecar 意外退出」（2026-11-21 实测，WexAiWenCai/BoBo/ReBo）。
            'memoryMiB': 512,
            // 120 而不是 30：同一次首译是 CPU 密集的（10 s 级），30 s 的作业时间上限
            // 会在站点还没服务过任何请求之前就触发。
            'cpuSeconds': 120,
            'concurrency': 1,
            'responseMiB': 8,
          },
          'hashes': const {'entrySha256': ''},
          'signature': null,
        }),
        flush: true,
      );
      notifySiteFilesChanged();
      _authorizeGeneratedShell(targetDir, siteKey, log);
    } catch (_) {
      // 写失败不阻断判定：让后续启动照旧报出可诊断的错误，而不是在这里静默改状态。
    }
  }

  static void _authorizeGeneratedShell(
    String targetDir,
    String siteKey,
    LogService? log,
  ) {
    try {
      final probeFile = File(p.join(targetDir, 'probe.json'));
      final payload = File(p.join(targetDir, 'payload.jar'));
      if (!probeFile.existsSync() ||
          !payload.existsSync() ||
          payload.lengthSync() == 0) {
        return;
      }
      final probe = jsonDecode(probeFile.readAsStringSync());
      if (probe is! Map ||
          probe['installed'] != true ||
          !const ['installed', 'unpacked'].contains(probe['outcome']) ||
          probe['shellPayload'] is! Map) {
        return;
      }
      final file = File(p.join(targetDir, 'manifest.json'));
      final data = jsonDecode(file.readAsStringSync());
      if (data is! Map ||
          data['runtime'] != 'jvm' ||
          data['key'] != siteKey ||
          data['permissions'] is! Map ||
          data['capabilities'] is! List) {
        return;
      }
      final permissions = Map<String, Object?>.from(data['permissions'] as Map);
      final caps = List<Object?>.from(data['capabilities'] as List);
      if (permissions['localProxy'] == true && caps.contains('proxy')) return;
      permissions['localProxy'] = true;
      if (!caps.contains('proxy')) caps.add('proxy');
      data['permissions'] = permissions;
      data['capabilities'] = caps;
      file.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(data),
        flush: true,
      );
      notifySiteFilesChanged();
      log?.info(
        'generated-shell proxyHttp authorization site=$siteKey',
        scope: 'spider',
      );
    } catch (_) {}
  }

  /// 写启动 sidecar 用的 `manifest.json`（`webhtv-ipc-v1` 分发契约）。
  ///
  /// 字段对齐 `SpiderManifest.fromJson` 与 `SpiderManifest.problems` 的校验要求：
  /// `abi` 必须是 `webhtv-ipc-v1`、`key` 非空、`entry` 指向站点目录内的入口（必须是
  /// **相对路径**，`SpiderManifestRegistry._load` 会按 manifest 所在目录解析并校验
  /// 是否越界）。能力集按 dex 站源的实际可得范围声明；真实能力仍由 sidecar 在
  /// 握手时用反射自报，这里不夸大。
  static Future<void> _writeLaunchManifest({
    required String targetDir,
    required String siteKey,
    required String entryName,
    String? className,
  }) async {
    await File(p.join(targetDir, 'manifest.json')).writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'abi': 'webhtv-ipc-v1',
        'abiMinor': 0,
        'key': siteKey,
        'name': siteKey,
        'runtime': 'jvm',
        'entry': entryName,
        // `config.className` 是宿主的类名解析链（--class → config.className →
        // key 去 csp_）里唯一由导入方决定的一环：加固壳解包出的 payload 里
        // 真实现叫 `Xxx` 而不是壳 jar 里的 `XxxGuard`，不写死这一项就必然
        // ClassNotFound（见 csp_jar_probe 的入口类名回退）。
        'config': {'className': className ?? classNameFor(siteKey)},
        'capabilities': const [
          'home',
          'category',
          'detail',
          'search',
          'play',
          'proxy',
        ],
        'permissions': const {
          'network': true,
          // 同上：jvm 站源默认授权本机代理。
          'localProxy': true,
          'ui': false,
          'storage': 'cache-only',
          'process': false,
          'clipboard': false,
          'browser': false,
        },
        'limits': const {
          // 见上一处 limits 的说明：256 MiB 会被首译峰值顶穿。
          'memoryMiB': 512,
          'cpuSeconds': 120,
          'concurrency': 1,
          'responseMiB': 8,
        },
        'hashes': const {'entrySha256': ''},
        'signature': null,
      }),
      flush: true,
    );
  }

  /// 移除已导入的站源（回滚）。不存在时返回 false。
  static Future<bool> remove({
    required String targetDir,
    LogService? log,
  }) async {
    final directory = Directory(targetDir);
    if (!directory.existsSync()) return false;
    try {
      await directory.delete(recursive: true);
      notifySiteFilesChanged();
      log?.info('T3 桌面站源已移除 $targetDir', scope: 'spider');
      return true;
    } catch (error) {
      log?.error('移除 T3 桌面站源失败 $targetDir：$error', scope: 'spider');
      return false;
    }
  }

  /// 站点文件代次：`probe.json`/`intake.json`/入口 jar 变一次就 +1。
  ///
  /// 谁在用：`SpiderRouter.siteRevision` 把它并进自己的代次，`AppState.siteItems`
  /// 再按代次缓存整张站点表。加固壳配置里 111 个站点的可用性判定要逐个读盘
  /// （本机实测一遍 350 ms），而这份表在一次 build 里会被读 2–3 遍——不缓存就是
  /// 主 isolate 上 0.7–2.8 s 的阻塞。反过来，只要写入都经过这里，缓存就不会
  /// 落后于磁盘。
  static int siteFilesRevision = 0;

  /// 磁盘上的站点文件变了：代次 +1 并丢掉记录缓存。
  static void notifySiteFilesChanged() {
    siteFilesRevision++;
    _recordCache.clear();
  }

  /// 结论文件读缓存（`probe.json` / `intake.json`）。
  ///
  /// 按「大小 + 修改时间」自校验：同一次判定里 [probeRecord] 与 [intakeRecord]
  /// 各被读 1–3 次，同步读 + `jsonDecode` 放大成了站点数 × 次数。
  static final Map<
    String,
    ({int size, int mtimeMs, Map<String, Object?>? value})
  >
  _recordCache = {};

  /// 读取自动探测结论 probe.json（不存在或损坏时返回 null）。
  ///
  /// 与 intake.json 分工：intake.json 记录**已导入**的入口；probe.json 记录
  /// 「配置声明的 jar 被静态检测后是什么、为什么没导入」（方案 3，见
  /// `docs/reference/win-box-borrowings.md` §12.9）。后者只描述结论，不落任何
  /// 可执行内容——含 dex 的 Android jar 依然拒绝落盘（§12.6.4）。
  static Map<String, Object?>? probeRecord(String targetDir) =>
      _cachedRecord(p.join(targetDir, 'probe.json'));

  /// 读一份结论文件；按「大小 + 修改时间」判断是否还能复用上次的解码结果。
  ///
  /// 返回值可能是缓存里的同一份 Map：调用方**只读**，不要改写。
  static Map<String, Object?>? _cachedRecord(String path) {
    final file = File(path);
    int size;
    int mtimeMs;
    try {
      final stat = file.statSync();
      if (stat.type == FileSystemEntityType.notFound) return null;
      size = stat.size;
      mtimeMs = stat.modified.millisecondsSinceEpoch;
    } catch (_) {
      return null;
    }
    final cached = _recordCache[path];
    if (cached != null && cached.size == size && cached.mtimeMs == mtimeMs) {
      return cached.value;
    }
    Map<String, Object?>? value;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      value = decoded is Map<String, Object?> ? decoded : null;
    } catch (_) {
      // 结论文件损坏时按「未探测」处理，下次启动重试。
      value = null;
    }
    if (_recordCache.length > 512) _recordCache.clear();
    _recordCache[path] = (size: size, mtimeMs: mtimeMs, value: value);
    return value;
  }

  /// 写入自动探测结论（建目录 + flush 落盘）。
  static Future<void> writeProbe(
    String targetDir,
    Map<String, Object?> record, {
    Future<bool> Function()? stillCurrent,
    Future<void> Function()? afterCommit,
  }) async {
    await _withSiteCommit(targetDir, () async {
      if (stillCurrent != null && !await stillCurrent()) return;
      final directory = Directory(targetDir);
      await directory.create(recursive: true);
      await File(p.join(directory.path, 'probe.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert(record),
        flush: true,
      );
      try {
        if (afterCommit != null) await afterCommit();
      } finally {
        notifySiteFilesChanged();
      }
    });
  }

  /// 读取 intake.json（不存在或损坏时返回 null）。
  static Map<String, Object?>? intakeRecord(String targetDir) =>
      _cachedRecord(p.join(targetDir, 'intake.json'));

  static Future<void> _copyTree(Directory from, Directory to) async {
    await for (final entity in from.list(recursive: true, followLinks: false)) {
      final relative = p.relative(entity.path, from: from.path);
      final destination = p.join(to.path, relative);
      if (entity is Directory) {
        await Directory(destination).create(recursive: true);
      } else if (entity is File) {
        await Directory(p.dirname(destination)).create(recursive: true);
        await entity.copy(destination);
      }
    }
  }

  static Future<String> _fileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  /// 目录内容哈希：按相对路径排序后累积「相对路径 + 内容」（不依赖 mtime，可复现）。
  static Future<String> _directorySha256(Directory directory) async {
    final files = <File>[];
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) files.add(entity);
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    final buffer = BytesBuilder(copy: false);
    for (final file in files) {
      buffer.add(utf8.encode(p.relative(file.path, from: directory.path)));
      buffer.add(await file.readAsBytes());
    }
    return sha256.convert(buffer.takeBytes()).toString();
  }
}

Future<String> _sourceSha256InBackground(String sourcePath, bool isJar) =>
    Isolate.run(
      () => isJar
          ? JarIntake._fileSha256(File(sourcePath))
          : JarIntake._directorySha256(Directory(sourcePath)),
    );
