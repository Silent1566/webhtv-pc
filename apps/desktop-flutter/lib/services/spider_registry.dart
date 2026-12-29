/// 本地 Spider manifest 注册表（设计文档 §9.7、§17.2、§18.2）。
///
/// Phase 2 的安全边界：只加载**本机已存在**的 manifest 与站源代码，不下载远程脚本，
/// 因此不存在「首次执行远程脚本前必须由用户确认来源和权限」的确认流程——该流程属于
/// Phase 3 远程分发，此时才需要。
///
/// manifest 与代码分离：宿主只信任 manifest 声明的 capability / permission / limits，
/// 站源自报的能力超出 manifest 时以 manifest 为准（§9.7）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/ipc_protocol.dart';
import '../core/protocol.dart';
import 'jar_intake.dart';
import 'log_service.dart';
import 'node_runtime.dart';
import 'spider_process.dart';

/// 一个已发现的本地 Spider。
class LocalSpider {
  const LocalSpider({
    required this.manifest,
    required this.manifestPath,
    required this.rootDir,
    required this.entryPath,
    this.accountStorePath,
  });

  /// Bump when the generated direct CatVod entry template changes.
  static const int directShellGenerationVersion = 1;
  static const String directShellVersionField = 'shellGenerationVersion';

  final SpiderManifest manifest;
  final String manifestPath;

  /// manifest 所在目录；`entry` 相对该目录解析。
  final String rootDir;
  final String entryPath;

  /// 应用级账号文件；只有兼容的 JVM 站源会带上它。
  ///
  /// 值为绝对路径，启动时经 `-Dwebhtv.accountStore` 传给 JVM 宿主；
  /// Python/Node 站源保持 null，命令参数不变。
  final String? accountStorePath;

  String get key => manifest.key;

  bool get entryExists => File(entryPath).existsSync();
}

/// 一次口径准入拒绝：manifest 路径 + 实际读到的 [actual]（`null` = 缺字段）。
class _StaleShell {
  const _StaleShell(this.path, this.actual);

  final String path;
  final Object? actual;
}

/// 注册表：扫描 Spider 目录，加载并校验 manifest（§9.7）。
class SpiderManifestRegistry {
  SpiderManifestRegistry({
    required this.root,
    required this.log,
    Iterable<LocalSpider> initialSpiders = const [],
  }) {
    for (final spider in initialSpiders) {
      _spiders[spider.key] = spider;
    }
  }

  /// Spider 根目录（`%APPDATA%/webhtv-pc/spiders`）。
  final String root;
  final LogService log;

  final Map<String, LocalSpider> _spiders = {};

  Map<String, LocalSpider> get spiders => Map.unmodifiable(_spiders);

  List<LocalSpider> get sortedSpiders {
    final list = _spiders.values.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return list;
  }

  /// 扫描根目录。每次调用都会重读 manifest，使手工编辑后无需重启。
  ///
  /// 三条路径，**根级与本地导入优先**：
  /// 1. 根部第一层目录的 `manifest.json` 与根部直接放的 manifest `.json`；
  /// 2. `root/local/<key>/manifest.json`——本地文件夹导入；
  /// 3. `root/direct/<hash>/manifest.json`——配置直连注册。
  ///
  /// 只扫已知容器的一层，**不递归整棵树**：整树遍历会把站点资源目录、
  /// 用户随手放的备份 JSON 也当成站点，扫出用户没导入过的东西。
  Future<List<LocalSpider>> scan() async {
    _spiders.clear();
    final directory = Directory(root);
    if (await FileSystemEntity.type(root, followLinks: false) !=
        FileSystemEntityType.directory) {
      return const [];
    }

    final staleShells = <_StaleShell>[];
    // 先扫根级：同 key 时根级占用，`local/` 里的重复项被拒绝（见 [_scanDirectory]）。
    await _scanDirectory(directory);
    await _scanDirectory(Directory(p.join(root, 'local')));
    await _scanDirectory(
      Directory(p.join(root, 'direct')),
      directArtifacts: true,
      staleShells: staleShells,
    );
    _reportStaleShells(staleShells);
    log.info(
      'Spider manifest 扫描完成 root=$root found=${_spiders.length}',
      scope: 'spider',
    );
    return sortedSpiders;
  }

  /// 旧口径直连壳汇总成一行。
  ///
  /// 为什么不逐目录写 WARNING：这些目录多数是历次配置留下的孤儿（本机 190 个目录
  /// 里 185 个过闸门且全部缺口径字段），一行一条会淹没真正的错误。
  /// 为什么不是 error：配置内的壳随后会被 `direct_spider_registrar` 用已下载的
  /// loader 重写，重写失败另有"直连站源注册失败"那条路径；配置外的目录只是占盘，
  /// 删不删由用户决定。
  void _reportStaleShells(List<_StaleShell> shells) {
    if (shells.isEmpty) return;
    const sampleLimit = 3;
    final missing = shells.where((shell) => shell.actual == null).length;
    final outdated = shells.length - missing;
    final samples = shells
        .take(sampleLimit)
        .map((shell) => p.basename(p.dirname(shell.path)))
        .join(', ');
    log.info(
      '跳过旧口径直连 Spider 壳 ${shells.length} 个'
      '（actual=missing $missing 个 / actual=过旧 $outdated 个）'
      ' 例：$samples',
      scope: 'spider',
    );
  }

  /// 扫描**一个**目录的第一层；先扫到的 key 占用该 key，后来的同 key 被拒绝。
  Future<void> _scanDirectory(
    Directory directory, {
    bool directArtifacts = false,
    List<_StaleShell>? staleShells,
  }) async {
    final isRoot = p.equals(directory.path, root);
    if (!isRoot &&
        await FileSystemEntity.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return;
    }

    // 每次仅让一小批文件在途；Future.wait 按输入顺序返回，不能按完成顺序抢占 key。
    const batchSize = 8;
    final batch = <Future<(LocalSpider?, _StaleShell?)>>[];
    Future<void> flush() async {
      for (final (loaded, stale) in await Future.wait(batch)) {
        if (stale != null) staleShells?.add(stale);
        if (loaded == null) continue;
        if (_spiders.containsKey(loaded.key)) {
          log.warning(
            '忽略重复的 Spider key=${loaded.key}（已存在 ${_spiders[loaded.key]!.manifestPath}）',
            scope: 'spider',
          );
          continue;
        }
        _spiders[loaded.key] = loaded;
      }
      batch.clear();
    }

    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          isRoot &&
          p.basename(entity.path).toLowerCase() == 'accounts.json') {
        continue;
      }
      final manifestFile = entity is Directory
          ? File(p.join(entity.path, 'manifest.json'))
          : (entity is File && p.basename(entity.path).endsWith('.json')
                ? entity
                : null);
      if (manifestFile == null) continue;
      batch.add(
        _loadForScan(
          manifestFile,
          directArtifact: directArtifacts && entity is Directory,
        ),
      );
      if (batch.length == batchSize) await flush();
    }
    if (batch.isNotEmpty) await flush();
  }

  Future<(LocalSpider?, _StaleShell?)> _loadForScan(
    File file, {
    required bool directArtifact,
  }) async {
    try {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type != FileSystemEntityType.file) return (null, null);
      _StaleShell? stale;
      final loaded = await _load(
        file,
        directArtifact: directArtifact,
        onStale: (shell) => stale = shell,
      );
      return (loaded, stale);
    } catch (error) {
      // 某个条目的元数据或读取异常不应中断同批其他站源。
      log.error('读取 manifest 失败 ${file.path}：$error', scope: 'spider');
      return (null, null);
    }
  }

  /// 注册单个 manifest 文件；供测试与「手动添加」路径使用。
  Future<LocalSpider?> register(String manifestPath) async {
    final loaded = await _load(File(manifestPath));
    if (loaded == null) return null;
    final existing = _spiders[loaded.key];
    if (existing != null &&
        !p.equals(
          p.normalize(p.absolute(existing.manifestPath)),
          p.normalize(p.absolute(loaded.manifestPath)),
        )) {
      log.warning(
        '拒绝注册同 key 不同来源：key=${loaded.key} 已占用 ${existing.manifestPath}',
        scope: 'spider',
      );
      return null;
    }
    _spiders[loaded.key] = loaded;
    return loaded;
  }

  LocalSpider? byKey(String key) => _spiders[key];

  Future<LocalSpider?> _load(
    File file, {
    bool directArtifact = false,
    void Function(_StaleShell)? onStale,
  }) async {
    final String text;
    try {
      text = await file.readAsString();
    } catch (error) {
      log.error('读取 manifest 失败 ${file.path}：$error', scope: 'spider');
      return null;
    }

    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (error) {
      log.error('manifest 不是合法 JSON ${file.path}：$error', scope: 'spider');
      return null;
    }

    final manifest = SpiderManifest.fromJson(decoded);
    final problems = manifest.problems;
    if (problems.isNotEmpty) {
      // §9.7：未声明权限的能力在进程层拒绝；manifest 非法则不得加载。
      log.error(
        'manifest 校验失败 ${file.path}：${problems.join("; ")}',
        scope: 'spider',
      );
      return null;
    }
    if (manifest.missingRequired.isNotEmpty) {
      log.error(
        'manifest 缺少必需方法 key=${manifest.key}：${manifest.missingRequired.join(",")}',
        scope: 'spider',
      );
      return null;
    }

    final rootDir = p.dirname(file.path);
    final runtime = manifest.runtime.toLowerCase();
    if (directArtifact &&
        (runtime == 'python-catvod' ||
            // Historical ext.loader shells used the plain Python runtime.
            (runtime == 'python' &&
                await File(p.join(rootDir, 'loader.json')).exists()))) {
      const expected = LocalSpider.directShellGenerationVersion;
      final actual = decoded is Map
          ? decoded[LocalSpider.directShellVersionField]
          : null;
      if (actual is! int || actual != expected) {
        // 这里不写日志：[LogService] 落盘不按级别过滤，逐目录一行等于每次启动往
        // 日志里写 178 行（本机实测）。汇总与样例统一由 [_reportStaleShells] 给。
        onStale?.call(_StaleShell(file.path, actual));
        return null;
      }
    }
    final entryPath = p.isAbsolute(manifest.entry)
        ? manifest.entry
        : p.normalize(p.join(rootDir, manifest.entry));
    // §9.8：远程脚本只在工作目录内运行；本地路径也必须落在 manifest 目录内。
    if (!p.isWithin(rootDir, entryPath) && entryPath != rootDir) {
      log.error(
        'manifest entry 越出 Spider 目录 key=${manifest.key} entry=$entryPath',
        scope: 'spider',
      );
      return null;
    }

    final compatibleJvm =
        runtime.startsWith('jvm') || runtime.startsWith('java');
    return LocalSpider(
      manifest: manifest,
      manifestPath: file.path,
      rootDir: rootDir,
      entryPath: entryPath,
      accountStorePath: compatibleJvm
          ? p.normalize(p.absolute(p.join(root, 'accounts.json')))
          : null,
    );
  }
}

/// 站点与本地 Spider 的绑定（`api` 形态 `spider-local:<key>` 或 manifest 相对路径）。
///
/// 使用独立的 `spider-local:` scheme 而不是猜测 `api` 内容，避免把普通 URL 误判为
/// 本地 Spider，也避免把本地路径误当作远端接口（§8.1、§9.9）。
class SpiderLocalBinding {
  const SpiderLocalBinding({required this.registry});

  static const String scheme = 'spider-local:';

  final SpiderManifestRegistry registry;

  /// 从站点 `api` 解析本地 Spider。
  ///
  /// 返回 null 表示该站点不是本地 Spider 形态。
  LocalSpider? resolve(String api) {
    final trimmed = api.trim();
    if (!trimmed.toLowerCase().startsWith(scheme)) return null;
    final target = trimmed.substring(scheme.length).trim();
    if (target.isEmpty) return null;
    // 允许 `spider-local:<key>` 与 `spider-local:<相对路径>/manifest.json` 两种写法。
    final key = p.basename(target).replaceAll(RegExp(r'\.json$'), '');
    return registry.byKey(target) ??
        registry.byKey(key) ??
        registry.byKey(target.replaceAll('/', '-'));
  }

  /// 该站点是否声明为本地 Spider。
  static bool matches(String api) =>
      api.trim().toLowerCase().startsWith(scheme);
}

/// `csp_*` 站点到桌面 JVM 站源的绑定（§9.3 `tvbox-java-v1`）。
///
/// `csp_<类名>` 是 TVBox 生态的 Java 站源形态：`api` 是**类名**，`jar`（或顶层 `spider`）
/// 是代码包。PC 端只在满足以下两个条件时才认为可用：
///
/// 1. 存在本地缓存的 jar/目录，且**不含 `classes.dex`**——含 dex 的是 Android 站源，
///    JVM 无法加载（ADR-0002 §1.1），必须如实报「不支持」而不是启动后崩溃；
/// 2. 本机有 Java 运行时且 `spider-host-jvm/host.jar` 存在。
///
/// 缓存位置：`<configDir>/spiders/csp/<key>/`，由用户在设置页导入桌面 jar。
class CspJvmBinding {
  const CspJvmBinding({required this.root}) : sources = const {};

  const CspJvmBinding._scoped({required this.root, required this.sources});

  /// 站点 key → 当前配置里该站点的 jar 来源与 api（按来源隔离缓存时用）。
  final Map<String, ({String url, String api})> sources;

  /// 自动安装按来源与入口隔离；手工导入仍是用户的显式覆盖。
  CspJvmBinding forConfig(AppConfig config) {
    final local = <String, ({String url, String api})>{};
    for (final site in config.sites) {
      if (!matches(site.api)) continue;
      final raw = site.effectiveJar(config.spider);
      if (raw == null) continue;
      final url = raw.split(';').first.trim();
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          !uri.hasAuthority) {
        continue;
      }
      local[site.key] = (url: url, api: site.api.trim());
    }
    return CspJvmBinding._scoped(root: root, sources: Map.unmodifiable(local));
  }

  /// `<configDir>/spiders/csp`。
  final String root;

  /// `api` 是否为 `csp_*` 形态。
  static bool matches(String api) =>
      api.trim().toLowerCase().startsWith('csp_');

  /// 从 `api` 提取类名（去掉 `csp_` 前缀）。
  static String classNameOf(String api) {
    final trimmed = api.trim();
    if (!matches(trimmed)) return trimmed;
    return trimmed.substring(4);
  }

  /// 缓存身份保留原始 key；哈希命名空间与旧净化规则的字符集不相交。
  /// 仅小写、安全且有界的 ASCII key 可直接作为新目录名，避免 Windows 大小写别名。
  String directoryFor(String siteKey) {
    final source = sources[siteKey];
    if (source != null) {
      final legacyBinding = CspJvmBinding(root: root);
      final legacy = legacyBinding.directoryFor(siteKey);
      final record = JarIntake.probeRecord(legacy);
      final recordedUrl = record?['sourceUrl'];
      if (_entryInDirectory(legacy) != null &&
          (JarIntake.intakeRecord(legacy)?['manualOverride'] == true ||
              recordedUrl == null ||
              recordedUrl == '')) {
        return legacy;
      }
      if (recordedUrl == source.url &&
          (record?['sourceApi'] == null ||
              record?['sourceApi'] == source.api)) {
        return legacy;
      }
      final identity = '$siteKey\n${source.api}\n${source.url}';
      return p.join(root, 'src~${sha256.convert(utf8.encode(identity))}');
    }
    final hashed = p.join(root, 'csp~${sha256.convert(utf8.encode(siteKey))}');
    if (Directory(hashed).existsSync()) return hashed;

    final legacySegment = sanitizePathSegment(siteKey);
    if (!_safeCacheSegment(legacySegment)) return hashed;
    final legacy = p.join(root, legacySegment);
    try {
      final candidate = Directory(legacy);
      if (candidate.existsSync()) {
        final resolved = candidate.resolveSymbolicLinksSync();
        if (p.basename(resolved) == legacySegment &&
            p.equals(
              p.dirname(resolved),
              Directory(root).resolveSymbolicLinksSync(),
            ) &&
            _legacyOwnerMatches(
              legacy,
              siteKey,
              allowMissing: siteKey == legacySegment,
            )) {
          return legacy;
        }
        return hashed;
      }
      if (FileSystemEntity.typeSync(legacy, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return hashed;
      }
    } on FileSystemException {
      return hashed;
    }
    if (siteKey == legacySegment && siteKey == siteKey.toLowerCase()) {
      return legacy;
    }
    return hashed;
  }

  static bool _safeCacheSegment(String value) =>
      value.isNotEmpty &&
      value.length <= 120 &&
      value != '.' &&
      value != '..' &&
      !value.endsWith('.') &&
      RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(value) &&
      !RegExp(
        r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?$',
        caseSensitive: false,
      ).hasMatch(value);

  static bool _legacyOwnerMatches(
    String directory,
    String siteKey, {
    required bool allowMissing,
  }) {
    var found = false;
    try {
      for (final entry in const {
        'manifest.json': 'key',
        'intake.json': 'siteKey',
        'probe.json': 'siteKey',
      }.entries) {
        final file = File(p.join(directory, entry.key));
        if (!file.existsSync()) continue;
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is! Map) return false;
        if (!decoded.containsKey(entry.value)) continue;
        if (decoded[entry.value] != siteKey) return false;
        found = true;
      }
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
    return found || allowMissing;
  }

  /// 在缓存目录内定位入口：优先 `index.jar`，其次唯一的一个 jar，最后类目录。
  /// File discovery for asynchronous callers; synchronous access stays available to workers.
  Future<({String directory, String? entry})> lookupInBackground(
    String siteKey,
  ) => Isolate.run(
    () => (directory: directoryFor(siteKey), entry: entryFor(siteKey)),
  );

  Future<Set<String>> existingSiteKeysInBackground(List<String> siteKeys) =>
      Isolate.run(
        () => {
          for (final key in siteKeys)
            if (entryFor(key) != null) key,
        },
      );

  String? entryFor(String siteKey) => _entryInDirectory(directoryFor(siteKey));

  static String? _entryInDirectory(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) return null;

    final index = File(p.join(directory.path, 'index.jar'));
    if (index.existsSync()) return index.path;

    final jars =
        directory
            .listSync()
            .whereType<File>()
            .where((file) => file.path.toLowerCase().endsWith('.jar'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    if (jars.isNotEmpty) return jars.first.path;

    // 类目录：包含 `.class` 的目录。
    for (final entity in directory.listSync()) {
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
    } catch (_) {
      // 无法读取时按「不含 class」处理。
    }
    return false;
  }

  /// 入口（jar **或类目录**）是否为 Android 站源（内含 `classes.dex`）。
  ///
  /// 判定委托给 [JarIntake.hasAndroidDex]，原因：
  ///
  /// - 旧实现是裸字节子串搜索，普通桌面 jar 里**恰好出现** `classes.dex` 字样就会
  ///   假阳（§12.6.2 缺陷①）；现在按 zip **条目名**精确判定；
  /// - 旧实现在非 `.jar` 入口上直接 `return false`，而 [entryFor] 允许类目录入口，
  ///   于是「含 dex 的类目录」被漏判（§12.6.2 缺陷②）；
  /// - 站点页文案与设置页检测共用同一判定，避免两处结论不一致（缺陷③）。
  ///
  /// 只做**静态**检查（zip 目录项 / 文件树），不加载任何类、不解压条目内容，
  /// 因此对不可信 jar 也安全（§9.8）。
  static bool isAndroidJar(String path) => JarIntake.hasAndroidDex(path);
}

/// Java 运行时探测结果（§9.3 `tvbox-java-v1`）。
///
/// [command] 为空时必须带 [issue]：UI 要能告诉用户「缺什么、为什么不能用」，
/// 而不是笼统的「Java 未安装」——实测本机 PATH 上的 Java 8 与 JDK 21 共存，
/// 只按 PATH 顺序取第一个会得到「Java 已安装但启动即崩」的假象。
class JavaRuntimeProbe {
  const JavaRuntimeProbe({
    required this.command,
    this.issue,
    this.major,
    this.hasCompiler = false,
  });

  /// 可直接启动 `host.jar` 的命令；不可用时为 null。
  final SidecarCommand? command;

  /// 不可用原因（已包含候选路径与版本信息）。
  final String? issue;

  /// 探测到的 Java 主版本。
  final int? major;

  /// 同目录是否存在 `javac`（即 JDK 而非 JRE）。`.java` 源码入口需要编译器。
  final bool hasCompiler;

  bool get available => command != null;
}

/// 可发送到后台判定 isolate 的运行时探测快照，不包含进程或服务句柄。
class RuntimeCommandSnapshot {
  const RuntimeCommandSnapshot({
    required this.preferredPython,
    required this.pythonProbed,
    required this.python,
    required this.catVodProbed,
    required this.catVod,
    required this.java,
  });

  final SidecarCommand? preferredPython;
  final bool pythonProbed;
  final SidecarCommand? python;
  final bool catVodProbed;
  final SidecarCommand? catVod;
  final Map<String, JavaRuntimeProbe> java;
}

/// 本地 Spider 的运行命令解析（§9.7 `runtime` 字段）。
class LocalSpiderCommand {
  const LocalSpiderCommand({required this.executable, required this.arguments});

  final String executable;
  final List<String> arguments;

  static SidecarCommand? _preferredPythonCommand;
  // Python/CatVod discovery generation; Java and Node are unaffected.
  static int runtimeRevision = 0;

  static RuntimeCommandSnapshot snapshot() => RuntimeCommandSnapshot(
    preferredPython: _preferredPythonCommand,
    pythonProbed: _pythonProbed,
    python: _pythonResolved,
    catVodProbed: _pythonCatVodProbed,
    catVod: _pythonCatVodResolved,
    java: Map.of(_javaProbeCache),
  );

  static void restoreSnapshot(RuntimeCommandSnapshot snapshot) {
    final preferred = snapshot.preferredPython;
    SidecarRuntimeResolver.preferPythonExecutable(
      preferred?.executable,
      arguments: preferred?.arguments ?? const [],
    );
    _preferredPythonCommand = preferred;
    _pythonProbed = snapshot.pythonProbed;
    _pythonResolved = snapshot.python;
    _pythonCatVodProbed = snapshot.catVodProbed;
    _pythonCatVodResolved = snapshot.catVod;
    _javaProbeCache.addAll(snapshot.java);
  }

  static void mergeSnapshot(
    RuntimeCommandSnapshot snapshot, {
    bool includePython = true,
  }) {
    if (includePython && !_pythonProbed && snapshot.pythonProbed) {
      _pythonProbed = true;
      _pythonResolved = snapshot.python;
    }
    if (includePython && !_pythonCatVodProbed && snapshot.catVodProbed) {
      _pythonCatVodProbed = true;
      _pythonCatVodResolved = snapshot.catVod;
    }
    for (final entry in snapshot.java.entries) {
      _javaProbeCache.putIfAbsent(entry.key, () => entry.value);
    }
  }

  static const String _hostRelative = 'host.py';

  /// 解析成可执行命令（§9.7 `runtime` 字段）。
  ///
  /// - `python*` 用本机 Python 启动 `sidecars/spider-host-python/host.py`；
  /// - `node*` 用本机 Node 启动 `sidecars/spider-host-js/host.js`（§9.1
  ///   `tvbox-js-v1` 沙箱，与 Python 宿主同一份 `webhtv-ipc-v1` 帧契约）。
  ///
  /// [hostPath] 是 Python 宿主路径（`defaultSidecarHostPath()` 或测试覆盖）；
  /// [jsHostPath] 是 JS 宿主路径；[jvmHostPath] 是 JVM 宿主路径（`host.jar`）。
  /// 未显式给出时按发行包布局从 [hostPath] 推导（`sidecars/` 下两个兄弟运行时目录），
  /// 使单一路径参数在仓库与发行包两种布局下都成立。
  ///
  /// 运行时未安装/不受支持时返回 null，调用方必须显示「运行时未安装」
  /// 而不是静默失败。
  static LocalSpiderCommand? resolve({
    required LocalSpider spider,
    required String hostPath,
    String? jsHostPath,
    String? jvmHostPath,
    LogService? log,
  }) {
    final runtime = spider.manifest.runtime.toLowerCase();

    if (runtime.startsWith('python')) {
      if (!File(hostPath).existsSync()) {
        log?.error('sidecar 宿主不存在：$hostPath', scope: 'spider');
        return null;
      }
      // Python 命令统一由 host.py 决定具体解释器，避免宿主与 sidecar 猜测不一致；
      // 这里用宿主自身的解释器探测逻辑（`py -3` 优先，其次 `python3`/`python`），
      // 且每个候选都要 `--version` 验证通过才采用。
      //
      // CatVod 壳站点（自动注册时写了 loader.json，见 direct_spider_registrar.dart）
      // 在**模块顶层**就 import requests / Crypto / lxml：只验 `--version` 会挑中一个
      // 没有这些包的解释器，于是内层毁在 import 阶段、host.py 记一行 stderr 后 return 3，
      // 用户现在会看到「站源初始化失败：<缺的模块>」（确定性失败、不重试）。按目录标记改走依赖
      // 感知的探测；普通 js/py 站点仍走原来的快路径。
      final isCatVodShell = File(p.join(spider.rootDir, 'loader.json'))
          .existsSync();
      final python = isCatVodShell
          ? _pythonCommandForCatVod(log: log)
          : _pythonCommand(log: log);
      if (python == null) {
        log?.warning(
          isCatVodShell
              ? '未找到带 CatVod 依赖（requests/Crypto/lxml/cryptography/pywasm/numpy）的 Python 运行时，无法启动 sidecar'
              : '未找到 Python 运行时，无法启动 sidecar',
          scope: 'spider',
        );
        return null;
      }
      return LocalSpiderCommand(
        executable: python.executable,
        arguments: [
          ...python.arguments,
          hostPath,
          '--entry',
          spider.entryPath,
          '--manifest',
          spider.manifestPath,
        ],
      );
    }

    // JVM 运行时（`tvbox-java-v1`，§9.3）：桌面 Java 站源。
    //
    // 注意：这条路径**不**加载 Android jar——Android 站源是 `classes.dex` 且依赖
    // `android.content.Context`，JVM 无法加载（ADR-0002 §1.1）。此处只接受无
    // Android Context 的桌面 jar / 类目录 / 源码（§9.9）。
    if (runtime.startsWith('jvm') || runtime.startsWith('java')) {
      final resolvedJvmHost = (jvmHostPath != null && jvmHostPath.isNotEmpty)
          ? jvmHostPath
          : (hostPath.isNotEmpty ? jvmHostPathFor(hostPath) : '');
      if (resolvedJvmHost.isEmpty || !File(resolvedJvmHost).existsSync()) {
        log?.error('JVM sidecar 宿主不存在：$resolvedJvmHost', scope: 'spider');
        return null;
      }
      final java = _javaCommand();
      if (java == null) {
        final probe = probeJavaRuntime(log: log);
        log?.warning(
          '未找到可用 Java 运行时，无法启动 JVM sidecar：${probe.issue ?? "原因未知"}',
          scope: 'spider',
        );
        return null;
      }
      return LocalSpiderCommand(
        executable: java.executable,
        arguments: [
          ...java.arguments,
          // JVM 必须显式限堆：Windows 作业对象的内存上限是**硬限制**，而 JVM
          // 默认按物理内存的 1/4 预留堆（本机实测 640 MiB），在 256 MiB 作业内
          // 会直接 `os::commit_memory failed (DOS error 1455)` 退出，表现为
          // 「sidecar 启动即崩」而不是可诊断的错误（§18.2.1 资源限制）。
          // 堆上限也按同一个下限兜底：manifest 里的 256 可能是旧值（缓存的扫描结果），
          // 用它推导出来的 -Xmx 会让首译直接 Java OOM——那至少还看得见栈，但依然是坏体验。
          ...jvmHeapFlags(
            spider.manifest.limits.memoryMiB < minimumSidecarMemoryMiB
                ? minimumSidecarMemoryMiB
                : spider.manifest.limits.memoryMiB,
          ),
          // 只传文件路径，绝不把 Cookie 值放进命令行/环境变量。
          if (spider.accountStorePath != null &&
              spider.accountStorePath!.isNotEmpty)
            '-Dwebhtv.accountStore='
                '${p.normalize(p.absolute(spider.accountStorePath!))}',
          '-jar',
          resolvedJvmHost,
          '--entry',
          spider.entryPath,
          '--manifest',
          spider.manifestPath,
        ],
      );
    }

    if (runtime.startsWith('node')) {
      // 显式给出的 JS 宿主优先；否则由 Python 宿主路径推导（兄弟目录）。
      final resolvedJsHost = (jsHostPath != null && jsHostPath.isNotEmpty)
          ? jsHostPath
          : (hostPath.isNotEmpty ? jsHostPathFor(hostPath) : '');
      if (resolvedJsHost.isEmpty || !File(resolvedJsHost).existsSync()) {
        log?.error('JS sidecar 宿主不存在：$resolvedJsHost', scope: 'spider');
        return null;
      }
      final node = _nodeCommand();
      if (node == null) {
        log?.warning('未找到 Node 运行时，无法启动 JS sidecar', scope: 'spider');
        return null;
      }
      return LocalSpiderCommand(
        executable: node.executable,
        arguments: [
          ...node.arguments,
          resolvedJsHost,
          '--entry',
          spider.entryPath,
          '--manifest',
          spider.manifestPath,
        ],
      );
    }

    log?.warning(
      'runtime=${spider.manifest.runtime} 不受支持（已实现 python*/node*/jvm*）',
      scope: 'spider',
    );
    return null;
  }

  /// JVM 堆参数：必须让 JVM 在作业对象的内存硬限制内完成启动。
  ///
  /// 实测（JDK 21 + Windows 作业对象 256 MiB）：不加参数时 JVM 会尝试预留
  /// 640 MiB 堆并直接失败退出。因此按 manifest 的 `limits.memoryMiB` 推导：
  /// 堆上限取约一半（留给 Metaspace、代码缓存、线程栈与直接内存），
  /// 并固定初始堆避免按物理内存自动推导。
  ///
  /// [memoryMiB] 过小时不返回任何参数——此时 JVM 无论如何都跑不起来，
  /// 让宿主按原有路径报错，而不是给出一组必然失败的参数。
  static List<String> jvmHeapFlags(int memoryMiB) {
    if (memoryMiB < 128) return const [];
    final heapMiB = (memoryMiB ~/ 2).clamp(64, 2048);
    final initialMiB = (heapMiB ~/ 8).clamp(16, 256);
    return [
      // 关闭字节码校验。dex→class 转译产物在混淆代码上可能不满足 JVM 的类型检查：
      // 实测加固壳 payload 的 `AiNewHuaJuan.detailContent` 抛 `VerifyError: Bad type
      // on operand stack`，而同一份方法在 Android（ART 不做 JVM 校验）上能跑。
      // 代价是**这个进程内**的校验网失效，因此隔离只能靠进程级手段（独立 sidecar +
      // Windows 作业对象），不能指望 JVM 校验器兜底；上游 MisaTV 的 JVM 宿主同样用
      // `-noverify`。JDK 13+ 会在 stderr 打一条弃用警告，属预期噪声。
      '-noverify',
      '-Xmx${heapMiB}m',
      '-Xms${initialMiB}m',
      // Metaspace 默认无上限（受作业对象总内存限制）；显式给出上限让失败
      // 发生在类加载阶段并带明确信息，而不是随机位置的 OOM。
      '-XX:MaxMetaspaceSize=${(memoryMiB ~/ 4).clamp(32, 256)}m',
      // 关闭 JVM 自己的容器/物理内存探测，避免它按宿主机内存推导堆。
      '-XX:MaxDirectMemorySize=${(memoryMiB ~/ 8).clamp(16, 256)}m',
    ];
  }

  /// 由 Python 宿主路径推导 JS 宿主路径：`sidecars/` 下两个兄弟运行时目录。
  ///
  /// `.../sidecars/spider-host-python/host.py` →
  /// `.../sidecars/spider-host-js/host.js`
  static String jsHostPathFor(String pythonHostPath) {
    final sidecarsDir = p.dirname(p.dirname(pythonHostPath));
    return p.join(sidecarsDir, 'spider-host-js', 'host.js');
  }

  /// 由 Python 宿主路径推导 JVM 宿主路径：`sidecars/spider-host-jvm/host.jar`。
  static String jvmHostPathFor(String pythonHostPath) {
    final sidecarsDir = p.dirname(p.dirname(pythonHostPath));
    return p.join(sidecarsDir, 'spider-host-jvm', 'host.jar');
  }

  /// 查找本机 Java。返回 null 表示未安装或不满足版本要求。
  ///
  /// 注意：**不能只按 PATH 顺序取第一个 `java.exe`**。实测本机 PATH 上
  /// `C:\Program Files\Java\jre1.8.0_501\bin\java.exe` 排在 JDK 21 之前，
  /// 而 `host.jar` 用 `--release 17` 构建，Java 8 会直接以
  /// `UnsupportedClassVersionError` 退出（表现为 sidecar 启动即崩）。
  /// 因此这里逐个探测候选并校验版本，详见 [probeJavaRuntime]。
  static SidecarCommand? _javaCommand() => probeJavaRuntime().command;

  /// 探测可用的 Java 运行时，并返回不可用时的**可定位原因**。
  ///
  /// 规则：
  /// 1. 候选顺序为 `JAVA_HOME/bin` → PATH 目录（去重）；
  /// 2. 每个候选执行 `java -version`，主版本必须 >= [minJavaMajor]（`host.jar`
  ///    以 `--release 17` 构建，见 `sidecars/spider-host-jvm/build.ps1`）；
  /// 3. **JDK 优先于 JRE**：`.java` 源码入口需要 `javax.tools` 编译器，
  ///    同目录有 `javac` 的候选排在前面；
  /// 4. 结果按可执行文件路径缓存，避免每次建站都起一次 `java -version`。
  static JavaRuntimeProbe probeJavaRuntime({LogService? log}) {
    final candidates = _javaCandidates();
    if (candidates.isEmpty) {
      return const JavaRuntimeProbe(
        command: null,
        issue: '未找到 java（已查 JAVA_HOME 与 PATH）；PC Java Spider 需要 JDK 17+',
      );
    }

    final rejected = <String>[];
    final accepted = <JavaRuntimeProbe>[];
    for (final candidate in candidates) {
      final probe = _probeJavaCandidate(candidate);
      if (probe.command != null) {
        accepted.add(probe);
      } else if (probe.issue != null) {
        rejected.add(probe.issue!);
      }
    }

    if (accepted.isEmpty) {
      return JavaRuntimeProbe(
        command: null,
        issue:
            '未找到可用的 Java 运行时（需要 $minJavaMajor+）：'
            '${rejected.isEmpty ? candidates.join(", ") : rejected.join("; ")}',
      );
    }
    // 有 javac 的（JDK）优先，否则保持原候选顺序。
    accepted.sort((a, b) => (b.hasCompiler ? 1 : 0) - (a.hasCompiler ? 1 : 0));
    final chosen = accepted.first;
    if (rejected.isNotEmpty) {
      log?.info(
        'Java 候选：选用 ${chosen.command!.executable}；跳过 ${rejected.join("; ")}',
        scope: 'spider',
      );
    }
    return chosen;
  }

  /// `host.jar` 以 `--release 17` 构建；运行时主版本必须不低于此值。
  static const int minJavaMajor = 17;

  static final Map<String, JavaRuntimeProbe> _javaProbeCache = {};

  static List<String> _javaCandidates() {
    final names = Platform.isWindows ? ['java.exe', 'java'] : ['java'];
    final found = <String>[];
    final seen = <String>{};
    void add(String path) {
      final key = path.toLowerCase();
      if (seen.add(key)) found.add(path);
    }

    final javaHome = Platform.environment['JAVA_HOME'];
    if (javaHome != null && javaHome.trim().isNotEmpty) {
      for (final name in names) {
        add(p.join(javaHome.trim(), 'bin', name));
      }
    }
    for (final dir in platformSearchDirs()) {
      for (final name in names) {
        add(p.join(dir, name));
      }
    }
    return found.where((path) => File(path).existsSync()).toList();
  }

  /// 探测单个候选：校验版本，并记录同目录是否有 `javac`（源码入口需要）。
  static JavaRuntimeProbe _probeJavaCandidate(String executable) {
    final cached = _javaProbeCache[executable.toLowerCase()];
    if (cached != null) return cached;

    final result = _runJavaProbe(executable);
    _javaProbeCache[executable.toLowerCase()] = result;
    return result;
  }

  static JavaRuntimeProbe _runJavaProbe(String executable) {
    String output;
    try {
      // `java -version` 把版本写到 stderr（历史行为，`-version` 与 `--version` 都如此）。
      final probe = Process.runSync(executable, const ['-version']);
      output = '${probe.stdout}${probe.stderr}'.trim();
      if (probe.exitCode != 0 && output.isEmpty) {
        return JavaRuntimeProbe(
          command: null,
          issue: '$executable 执行失败（exit=${probe.exitCode}）',
        );
      }
    } catch (error) {
      return JavaRuntimeProbe(command: null, issue: '$executable 无法执行：$error');
    }

    final major = parseJavaMajor(output);
    if (major == null) {
      return JavaRuntimeProbe(
        command: null,
        issue: '$executable 版本无法识别（${output.split("\n").first.trim()}）',
      );
    }
    if (major < minJavaMajor) {
      return JavaRuntimeProbe(
        command: null,
        issue: '$executable 为 Java $major，低于所需的 $minJavaMajor',
      );
    }

    final binDir = p.dirname(executable);
    final hasCompiler =
        (Platform.isWindows ? ['javac.exe', 'javac'] : ['javac']).any(
          (name) => File(p.join(binDir, name)).existsSync(),
        );
    return JavaRuntimeProbe(
      command: SidecarCommand(executable: executable, arguments: const []),
      major: major,
      hasCompiler: hasCompiler,
    );
  }

  /// 从 `java -version` 输出解析主版本号；无法解析时返回 null。
  ///
  /// 兼容三种形态：`1.8.0_501`（Java 8）、`17.0.2`、`21.0.12+7-LTS`。
  /// 公开以便单测直接验证解析逻辑（本机 Java 8 / JDK 21 共存是真实场景）。
  static int? parseJavaMajor(String output) {
    final match = RegExp(r'version\s+"([^"]+)"').firstMatch(output);
    final raw = match?.group(1) ?? output.trim().split(RegExp(r'\s+')).first;
    if (raw.isEmpty) return null;
    final parts = raw.split('.');
    if (parts.isEmpty) return null;
    final first = int.tryParse(RegExp(r'^\d+').stringMatch(parts.first) ?? '');
    if (first == null) return null;
    // `1.x` 是 Java 8 及更早的旧编号，主版本在第二段。
    if (first == 1 && parts.length > 1) {
      return int.tryParse(RegExp(r'^\d+').stringMatch(parts[1]) ?? '');
    }
    return first;
  }

  /// 查找 Node 运行时（内置优先、PATH 兜底）。
  ///
  /// 候选顺序由 [NodeRuntimeResolver] 独占：发行包随包内置 `runtime/node/node.exe`，
  /// 这里若再写一份 PATH 查找，内置运行时就会被绕过。返回 null 表示确实找不到，
  /// UI 必须提示而不是静默跳过。
  static SidecarCommand? _nodeCommand() => NodeRuntimeResolver.resolve();

  /// 查找本机 Python。返回 null 表示未安装（或候选全部启动失败），
  /// UI 必须提示而不是静默跳过。
  ///
  /// 候选由 [SidecarRuntimeResolver.pythonCandidates] 统一给出，并逐个用
  /// `--version` 验证：只看文件存在会把「launcher 指向已删除的解释器」
  /// 当成可用，结果是 sidecar 一启动就 101 退出，日志里只剩「sidecar 崩溃」。
  static bool _pythonProbed = false;
  static SidecarCommand? _pythonResolved;

  /// 清空 Python 解析缓存（测试与托管运行时准备完成后需要重解析）。
  ///
  /// 生产路径上只有「托管运行时刚建好、解释器集合变了」才需要调用；其余情况
  /// 缓存与进程同生命周期。
  static void invalidatePythonCache() {
    runtimeRevision++;
    _pythonProbed = false;
    _pythonResolved = null;
    _pythonCatVodProbed = false;
    _pythonCatVodResolved = null;
  }

  static SidecarCommand? _pythonCommand({LogService? log}) {
    // 缺陷（2026-10-24 实测）：分类站点列表会为每个站点调用本方法，而探测要真的
    // 拉起子进程（每候选 60–120 ms）+ 扫 PATH。163 个站点里 83 个是 Python 站点，
    // 一次 build 就要串行 spawn 83 次 ≈ 10 s，UI 每次重建都冻结。
    // 解释器集合在一次进程生命周期内不会变，因此按进程缓存结果。
    if (_pythonProbed) return _pythonResolved;
    _pythonProbed = true;
    final resolved = _pythonCommandUncached(log: log);
    _pythonResolved = resolved;
    return resolved;
  }

  /// 声明「优先使用的 Python 解释器」（托管运行时准备完成后调用）。
  ///
  /// 传 null 恢复默认候选链。只影响解析顺序，不做正确性判断：候选仍要
  /// `--version` 验证通过才会被采用。
  static void preferPythonExecutable(
    String? path, {
    List<String> arguments = const [],
    bool verified = false,
    bool catVodReady = false,
  }) {
    _preferredPythonCommand = path == null
        ? null
        : SidecarCommand(
            executable: path,
            arguments: List.unmodifiable(arguments),
          );
    SidecarRuntimeResolver.preferPythonExecutable(
      path,
      arguments: arguments,
      verified: verified,
    );
    invalidatePythonCache();
    if (verified) {
      final command = path == null
          ? null
          : SidecarCommand(
              executable: path,
              arguments: List.unmodifiable(arguments),
            );
      _pythonProbed = true;
      _pythonResolved = command;
      _pythonCatVodProbed = true;
      _pythonCatVodResolved = catVodReady ? command : null;
    }
  }

  static bool _pythonCatVodProbed = false;
  static SidecarCommand? _pythonCatVodResolved;

  /// 与 [_pythonCommand] 相同，但要求解释器**带齐 CatVod 依赖**。
  ///
  /// 缺陷（2026-10-25 实测）：只验 `--version` 会挑中一个没有 requests 的 3.14，
  /// 于是 82 个 CatVod 壳站点全部在 `import requests` 阶段失败 → host.py return 3 →
  /// 用户现在会看到「站源初始化失败：<缺的模块>」。这里让真实可达的
  /// 解释器优先（本机 3.13 自带三依赖），并在托管运行时建好后再走 [_pythonCommand]。
  ///
  /// 缓存独立于 [_pythonCommand]：普通 js/py 站点不该为一个用不到的依赖清单
  /// 付探测成本，两条路径的结论也不同。
  static SidecarCommand? _pythonCommandForCatVod({LogService? log}) {
    if (_pythonCatVodProbed) return _pythonCatVodResolved;
    _pythonCatVodProbed = true;
    final candidates = SidecarRuntimeResolver.pythonCandidates();
    if (candidates.isEmpty) {
      _pythonCatVodResolved = null;
      return null;
    }
    final usable = SidecarRuntimeResolver.firstUsablePython(
      candidates,
      probe: (command) => SidecarRuntimeResolver.pythonWorksForCatVod(command),
    );
    _pythonCatVodResolved = usable;
    return usable;
  }

  static SidecarCommand? _pythonCommandUncached({LogService? log}) {
    final candidates = SidecarRuntimeResolver.pythonCandidates();
    if (candidates.isEmpty) {
      log?.warning('未找到 Python 运行时，无法启动 sidecar', scope: 'spider');
      return null;
    }
    final failures = <String>[];
    final usable = SidecarRuntimeResolver.firstUsablePython(
      candidates,
      probe: (command) {
        final ok = SidecarRuntimeResolver.pythonWorks(command);
        if (!ok) {
          failures.add(
            '${command.executable} ${command.arguments.join(' ')}'.trim(),
          );
        }
        return ok;
      },
    );
    if (usable == null) {
      log?.warning(
        'Python 候选全部不可用（${failures.join('；')}），无法启动 sidecar',
        scope: 'spider',
      );
    }
    return usable;
  }

  static List<String> platformSearchDirs() {
    // sidecar 的 PATH 被裁剪为系统目录（§9.8），但宿主解析运行时时仍需要用户 PATH。
    final source = Platform.environment;
    final path = source['PATH'] ?? source['Path'] ?? '';
    final dirs = path
        .split(Platform.isWindows ? ';' : ':')
        .where((item) => item.trim().isNotEmpty)
        .map((item) => item.trim())
        .toList();
    return dirs;
  }

  static String get hostRelative => _hostRelative;
}

/// 定位仓库/发行包内的 Python sidecar 宿主脚本。
///
/// 查找顺序（§20.5「不依赖开发机上的 PATH、HOME 或预装 libmpv 才能启动」）：
/// 1. `WEBHTV_SIDECAR_HOST` 显式覆盖（测试与调试）；
/// 2. 与可执行文件同级的 `sidecars/`（发行包布局）；
/// 3. 从当前目录向上查找的仓库布局。
///
/// 找不到时返回空串；调用方必须显示「sidecar 宿主缺失」而不是静默跳过站点。
String defaultSidecarHostPath({
  String? executableDirectory,
  String? workingDirectory,
}) {
  return _locateSidecarHost(
    const ['sidecars', 'spider-host-python', 'host.py'],
    'WEBHTV_SIDECAR_HOST',
    executableDirectory: executableDirectory,
    workingDirectory: workingDirectory,
  );
}

/// 定位仓库/发行包内的 JS（Node）sidecar 宿主脚本（§9.1 `tvbox-js-v1`）。
///
/// 与 [defaultSidecarHostPath] 同语义：`node*` 运行时需要 `spider-host-js/host.js`。
/// 发行包可能只带其中一种运行时，因此三个入口各自独立解析。
String defaultJsSidecarHostPath() {
  return _locateSidecarHost(const [
    'sidecars',
    'spider-host-js',
    'host.js',
  ], 'WEBHTV_SIDECAR_JS_HOST');
}

/// 定位仓库/发行包内的 JVM（Java）sidecar 宿主（§9.3 `tvbox-java-v1`）。
///
/// 与 [defaultSidecarHostPath] 同语义：`jvm*`/`java*` 运行时需要
/// `sidecars/spider-host-jvm/host.jar`。该 jar 由
/// `sidecars/spider-host-jvm/build.ps1` 用 JDK 自带 javac/jar 产出（无第三方依赖）。
String defaultJvmSidecarHostPath() {
  return _locateSidecarHost(const [
    'sidecars',
    'spider-host-jvm',
    'host.jar',
  ], 'WEBHTV_SIDECAR_JVM_HOST');
}

/// 共享的宿主脚本定位逻辑（环境变量覆盖 → 可执行文件同级 → 向上查找仓库）。
String _locateSidecarHost(
  List<String> relative,
  String envVar, {
  String? executableDirectory,
  String? workingDirectory,
}) {
  final override = Platform.environment[envVar];
  if (override != null && override.trim().isNotEmpty) {
    final candidate = p.normalize(override.trim());
    if (File(candidate).existsSync()) return candidate;
  }

  final roots = <String>[];
  try {
    roots.add(executableDirectory ?? p.dirname(Platform.resolvedExecutable));
  } catch (_) {
    // Platform.resolvedExecutable 在极端环境下可能不可用。
  }
  roots.add(workingDirectory ?? Directory.current.path);
  for (final root in roots) {
    var current = Directory(root);
    for (var hop = 0; hop < 10; hop++) {
      final candidate = p.joinAll([current.path, ...relative]);
      if (File(candidate).existsSync()) return candidate;
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
  }
  return '';
}
